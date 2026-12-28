/// 「一键联机」面板：基于 EasyTier 把异地玩家放进同一个虚拟局域网。
///
/// 设计要点：
/// - 只做「建房间 / 加房间 / 看状态 / 加入游戏」，不替代原有的服务器列表。
/// - 房间码携带联机配置指纹，好友加入时自动比对 Mod / 版本是否一致。
/// - EasyTier 二进制随安装包内置；缺失时才联网补下。
/// - 所有异步操作有明确的 busy 状态与失败提示，不静默吞错。
library;

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'core/easytier_port_forward.dart';
import 'core/easytier_service.dart';
import 'core/lan_announcer.dart' show parseHostPort, sniffLocalLanPort;
import 'core/lan_direct_access.dart';
import 'core/lan_session_notice.dart';
import 'core/scaffolding.dart';
import 'launcher/multiplayer.dart' show MpFingerprint, fingerprintMatches;
import 'launcher_panels.dart' show smallBtn;
import 'ui/theme.dart';
import 'ui/widgets.dart';

class EasyTierPanel extends StatefulWidget {
  const EasyTierPanel({
    super.key,
    required this.c,
    required this.dataDir,
    required this.fingerprint,
    required this.onJoin,
    this.onJoinLan,
    required this.onLog,
    required this.onWarn,
    this.lanAddressMode = 'auto',
    this.onLanAddressModeChanged,
    this.modsDir = '',
  });

  final McColors c;
  final String dataDir;
  final MpFingerprint? fingerprint;
  final void Function(String address) onJoin;
  /// LAN 发现模式加入（启动到主菜单，用户在多人列表点 LAN 世界）。
  /// 未提供时回退到 onJoin。
  /// [forwardPort] 非空表示已由 EasyTier port-forward 提供本机转发层。
  final void Function(String address, {int? forwardPort})? onJoinLan;
  final void Function(String) onLog;
  final void Function(String) onWarn;

  /// 地址方案：auto / proxy / easytier / lan（来自 AppConfig）。
  final String lanAddressMode;
  final ValueChanged<String>? onLanAddressModeChanged;

  /// 当前实例的 mods 目录，用于检测 FancyMenu 是否接管多人界面。
  final String modsDir;

  @override
  State<EasyTierPanel> createState() => _EasyTierPanelState();
}

class _EasyTierPanelState extends State<EasyTierPanel> {
  late final EasyTierBinaryRepo _repo;
  late final EasyTierController _controller;
  final TextEditingController _portCtl = TextEditingController(text: '25565');
  final TextEditingController _codeCtl = TextEditingController();
  final TextEditingController _relayPortCtl =
      TextEditingController(text: '11010');
  final TextEditingController _relayEndpointCtl = TextEditingController();

  EasyTierInstallState? _install;
  /// 进入联机页时只提示一次安装：面板由 lazyBuildPages 保活，正常只会走到
  /// 一次；这个标记防的是 initState 之外的重复触发（例如刷新安装状态）。
  bool _installPromptScheduled = false;
  bool _relayEnabled = false;
  bool _relayExpanded = false;
  /// EasyTier 2.6.4 UDP 广播中继开关（默认关闭）。开启后 core 会把本机物理
  /// 网卡的 UDP 广播转发给对等节点，作为工坊伪造广播之外的另一条跨机路径。
  /// 需管理员权限（core 本就提权启动）；与伪造广播二选一，两者都开由
  /// LanWorldAnnouncer 探测真实广播后自动让位。
  bool _broadcastRelay = false;
  late String _lanAddressMode;
  RoomCode? _room;

  /// 连续拿不到 node 的次数。core 起不来时 nodeInfo 恒为 null，UI 本来只会
  /// 一直显示「获取中…」，靠它触发一次带日志尾的明确告警。
  int _pollMisses = 0;

  /// 本机是房主还是房客。房主要起联机中心，房客要连联机中心。
  bool _isHost = false;

  /// 开房时生成的通用房间码（与 ET1. 指向同一网络）。
  ScaffoldingRoom? _sharedRoom;

  /// 房主的联机中心 TCP 服务端（仅房主持有）。
  ScaffoldingServer? _server;

  /// 联机中心监听端口（房主侧）。
  int? _centerPort;

  /// 加入陶瓦兼容房时为 true：游戏端口来自联机中心，不是房间码内置。
  bool _isScaffolding = false;

  /// Scaffolding 联机中心（从 peers 发现后缓存，供「加入游戏」拼地址）。
  ScaffoldingCenter? _scaffoldingCenter;

  /// 玩家心跳（规范每 5 秒一次），退出房间时取消。
  Timer? _heartbeat;

  EasyTierNodeInfo? _node;
  List<EasyTierPeerInfo> _peers = const [];
  String? _fingerprintWarning;
  String? _scaffoldingStatus;

  /// 进页面时探测到的遗留 core PID。升级 / 崩溃重启后旧进程仍占着 RPC
  /// 端口，但 _rpcPortal 只存在旧进程内存里，新工坊看不见它。
  int? _orphanPid;

  /// 当前实例是否会被 Mod 改掉多人列表（命中时建议走直连）。
  late final LanDirectHint _lanHint;

  /// 供「直接连接」用的房主虚拟 IP + 游戏端口。与房间码里的端口一致，
  /// 不依赖联机中心查询——那一步失效时直连仍然可用。
  String? get _directAddress {
    final room = _room;
    if (room == null) return null;
    return resolveJoinAddress(
      isHost: _isHost,
      selfIp: _node?.ipv4,
      centerIp: _scaffoldingCenter?.ipv4,
      peers: _peers,
      gamePort: room.gamePort,
    );
  }
  bool _busy = false;
  bool _downloading = false;
  bool _installingBundled = false;
  double? _downloadRatio;
  Timer? _poll;

  /// 房主侧的游戏端口嗅探器：MC「对局域网开放」的端口每次随机，抄错就会让
  /// 房客连接失败。建房后周期嗅本机广播，把真实端口同步给联机中心。
  Timer? _portSniff;

  /// 使用流程卡的展开态。首次使用（没写过标记）默认展开——新用户最先需要
  /// 的是「我现在该点哪个」；看过一次后收起，把位置让给房间操作。
  bool _flowOpen = true;

  /// 提权 core 不再弹独立控制台；它的 info 文件日志在这里按需展开。
  bool _logExpanded = false;

  bool get _preparing => _downloading || _installingBundled;

  /// 「已看过流程」标记。放 dataDir 而不是配置文件：纯 UI 偏好，
  /// 不需要进备份/同步，也避免为它改 AppConfig 的序列化。
  String get _flowFlagPath =>
      '${widget.dataDir}${Platform.pathSeparator}mp_flow_seen';

  @override
  void initState() {
    super.initState();
    // 二进制走纯 ASCII 运行目录：提权启动在中文路径下不稳定，会拉不起 TUN。
    _repo = EasyTierBinaryRepo(
      widget.dataDir,
      runRoot: easyTierRunRoot(dataDir: widget.dataDir),
    );
    _controller = EasyTierController(_repo);
    _lanAddressMode = widget.lanAddressMode;
    _lanHint = detectLanDirectHint(widget.modsDir);
    _flowOpen = !File(_flowFlagPath).existsSync();
    // 一进联机页就查组件：装好的人无感，没装的人立刻看到安装引导，而不是
    // 先看到一排灰按钮再自己猜为什么点不动。
    _refreshInstall(promptIfMissing: true);
    // 不等建房失败才发现孤儿 core：一进页面就查，让用户在点任何按钮前
    // 就知道「上次遗留的联机进程」会破坏这次组网。
    unawaited(_checkOrphanOnOpen());
  }

  /// 进页面时只探测、不清理：清理需要提权弹 UAC，不该在用户刚打开页面时
  /// 突然弹窗。把决定权交给提示条上的「清理」按钮。
  Future<void> _checkOrphanOnOpen() async {
    final pid = await _controller.findCorePid('127.0.0.1:15888');
    if (!mounted || pid == null) return;
    setState(() => _orphanPid = pid);
    widget.onLog('检测到上次遗留的联机进程（PID $pid），'
        '点联机页顶部的「清理」后再建房/入房');
  }

  Future<void> _cleanOrphan() async {
    final pid = _orphanPid;
    if (pid == null || _busy) return;
    setState(() => _busy = true);
    try {
      await _controller.killOrphanCore('127.0.0.1:15888');
      if (!mounted) return;
      setState(() => _orphanPid = null);
      _flushCleanupNotice();
      widget.onLog('遗留联机进程已清理（PID $pid），现在可以正常建房/入房');
    } catch (e) {
      widget.onWarn('清理遗留联机进程失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _poll?.cancel();
    _heartbeat?.cancel();
    _portSniff?.cancel();
    _portCtl.dispose();
    _codeCtl.dispose();
    _relayPortCtl.dispose();
    _relayEndpointCtl.dispose();
    super.dispose();
  }

  Future<void> _refreshInstall({bool promptIfMissing = false}) async {
    final state = _repo.inspect();
    if (!mounted) return;
    setState(() => _install = state);
    if (promptIfMissing && !state.ready) _scheduleInstallPrompt();
  }

  /// 组件缺失时主动弹安装引导。
  ///
  /// 必须等一帧：initState 阶段拿不到可用的 [showDialog] 宿主（此时面板
  /// 还没挂到 Overlay 上），直接调会在调试模式下抛 context 相关断言。
  void _scheduleInstallPrompt() {
    if (_installPromptScheduled) return;
    _installPromptScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // 一帧之内可能已被自动安装（例如内置组件复制很快）或被别处刷新，
      // 再次确认，避免对已就绪的组件弹窗。
      if (_install?.ready ?? false) return;
      _showInstallPrompt();
    });
  }

  Future<void> _showInstallPrompt() async {
    final c = McColors.of(context);
    final bundled = _repo.hasBundled;
    final detail = _install?.detail.trim() ?? '';
    final accepted = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: c.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        titlePadding: const EdgeInsets.fromLTRB(18, 16, 18, 0),
        contentPadding: const EdgeInsets.fromLTRB(18, 10, 18, 0),
        actionsPadding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
        title: Row(
          children: [
            Icon(Icons.extension_outlined, size: 18, color: c.grass),
            const SizedBox(width: 8),
            Text(
              '安装联机组件',
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w600,
                color: c.text,
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '联机功能依赖 EasyTier 组网组件（组网核心、控制端、虚拟网卡驱动），'
                '当前未检测到可用的组件。',
                style: TextStyle(fontSize: 12.5, color: c.text2, height: 1.55),
              ),
              const SizedBox(height: 8),
              Text(
                bundled
                    ? '组件已随安装包提供，约 34 MB，安装不需要联网。'
                    : '需要联网下载，约 34 MB。',
                style: TextStyle(fontSize: 12.5, color: c.text2, height: 1.55),
              ),
              if (detail.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  '检测结果：$detail',
                  style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            style: TextButton.styleFrom(foregroundColor: c.text2),
            child: const Text('稍后'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: TextButton.styleFrom(
              backgroundColor: c.grass,
              foregroundColor: c.onGrass,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(6),
              ),
            ),
            child: const Text('立即安装'),
          ),
        ],
      ),
    );
    if (!mounted || accepted != true) return;
    await _installNow();
  }

  /// 安装组件并给出明确的首尾反馈。中途进度沿用页面内的进度卡。
  Future<void> _installNow() async {
    widget.onLog('正在安装 EasyTier 联机组件…');
    final ok = await _ensureBinary();
    if (!mounted) return;
    widget.onLog(
      ok ? '联机组件已就绪，现在可以创建或加入房间了' : '联机组件安装未完成，可稍后重试',
    );
  }

  Future<bool> _ensureBinary() async {
    if (_repo.inspect().ready) return true;
    if (!mounted) return false;
    final bundled = _repo.hasBundled;
    setState(() {
      _installingBundled = bundled;
      _downloading = !bundled;
      _downloadRatio = bundled ? null : 0;
    });
    try {
      await _repo.ensureInstalled(
        onProgress: (p) {
          if (!mounted) return;
          final ratio = p.total > 0 ? p.done / p.total : null;
          setState(() => _downloadRatio = ratio);
        },
      );
      if (mounted) {
        widget.onLog(bundled
            ? 'EasyTier 内置组件已就绪（$kEasyTierVersion）'
            : 'EasyTier 已下载并就绪（$kEasyTierVersion）');
      }
      await _refreshInstall();
      return true;
    } on EasyTierCancelled {
      return false;
    } catch (e) {
      widget.onWarn('EasyTier 安装失败：$e');
      return false;
    } finally {
      if (mounted) {
        setState(() {
          _downloading = false;
          _installingBundled = false;
        });
      }
    }
  }

  /// 显示 core 启动时顺手清掉的遗留进程（升级 / 崩溃重启场景）。
  /// start() 内部清理，UI 这里读一次并清空，避免同一条日志反复出现。
  void _flushCleanupNotice() {
    final notice = _controller.lastCleanupNotice;
    if (notice == null) return;
    _controller.lastCleanupNotice = null;
    // start() 已清掉孤儿 core：顶部探测提示随之作废，别让同一件事提示两次。
    if (_orphanPid != null && mounted) setState(() => _orphanPid = null);
    widget.onLog(notice);
  }

  /// 遗留 core 提示条。只在未建房、且探测到 PID 时出现。
  Widget _orphanNotice(McColors c) {
    final pid = _orphanPid;
    if (pid == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Container(
        padding: const EdgeInsets.fromLTRB(9, 7, 7, 7),
        decoration: BoxDecoration(
          color: c.card2,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: c.red.withValues(alpha: 0.5)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.warning_amber_outlined, size: 14, color: c.red),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                '检测到上次遗留的联机进程（PID $pid）：它占着联机端口，'
                '新建的房间会「假启动」，房客拿新码也进不来。建议先清理。',
                style: TextStyle(fontSize: 11, color: c.red, height: 1.45),
              ),
            ),
            const SizedBox(width: 8),
            smallBtn(
              context,
              label: '清理',
              icon: Icons.delete_outline,
              primary: true,
              onTap: _busy ? null : _cleanOrphan,
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _createRoom() async {
    final port = int.tryParse(_portCtl.text.trim());
    if (port == null || port <= 0 || port > 65535) {
      widget.onWarn('游戏端口无效：请填 1–65535 之间的数字');
      return;
    }
    final relay = _relayConfig();
    if (relay.enabled && !relay.isValid) {
      widget.onWarn('中继监听端口无效：请填 1–65535 之间的数字');
      return;
    }
    if (!await _ensureBinary()) return;
    setState(() => _busy = true);
    try {
      // 生成通用房间码：ET1. 自家码与 U/ 通用码共用同一 EasyTier 网络，
      // 好友用任意一种都能加入。网络名/密钥由 U/ 码决定。
      final shared = ScaffoldingRoom.generate();
      final room = RoomCode(
        networkName: shared.networkName,
        networkSecret: shared.networkSecret,
        gamePort: port,
        modFingerprint: widget.fingerprint?.hash ?? '',
        relayEndpoint: relay.enabled ? relay.normalizedEndpoint : '',
      );
      _sharedRoom = shared;

      // 重复建房：旧联机中心的 TCP 端口必须先释放。直接 new 一个 server
      // 会覆盖字段，旧 socket 没人 close —— 端口一直占着，且上一轮写进
      // EasyTier hostname 的端口号会和新 server 随机到的端口对不上。
      await _server?.stop();
      _server = null;
      // 先起联机中心拿到端口，再把它写进 EasyTier hostname 让房客发现。
      _server = ScaffoldingServer(
        hostName: _playerName(),
        vendor: 'mc-workshop',
      );
      final centerPort = await _server!.start();
      _server!.setGamePort(port);
      final hostname = '$kScaffoldingHostPrefix$centerPort';

      await _controller.start(
        room: room,
        relay: relay,
        hostname: hostname,
        enableBroadcastRelay: _broadcastRelay,
      );
      _flushCleanupNotice();
      if (!mounted) return;
      setState(() {
        _room = room;
        _isHost = true;
        _centerPort = centerPort;
      });
      widget.onLog('已创建联机房间，通用联机中心端口 $centerPort');
      _collapseFlowAfterAction();
      _startPolling();
      _startPortSniffing();
      await _copy(room.encode(), '房间码');
    } catch (e) {
      // 启动失败时回收已起的 TCP 服务端，避免端口残留。
      await _server?.stop();
      _server = null;
      _sharedRoom = null;
      widget.onWarn('创建房间失败：$e（若弹出 UAC 请点「是」）');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 房主显示名（联机中心玩家列表用）。
  String _playerName() {
    final user = Platform.environment['USERNAME'];
    return (user == null || user.isEmpty) ? 'MC玩家' : user;
  }

  /// 读取当前中继贡献配置。对外端点留空时依旧开启监听（可被同网段/UPnP 发现）。
  EasyTierRelayConfig _relayConfig() {
    return EasyTierRelayConfig(
      enabled: _relayEnabled,
      listenPort: int.tryParse(_relayPortCtl.text.trim()) ?? 0,
      publicEndpoint: _relayEndpointCtl.text,
    );
  }

  Future<void> _joinRoom() async {
    final text = _codeCtl.text;

    // 两种房间码分流：U/ 是陶瓦等启动器通用的 Scaffolding 码，
    // ET1. 是工坊自家码。后者才带 Mod 指纹与中继端点。
    RoomCode? code;
    ScaffoldingRoom? shared;
    if (ScaffoldingRoom.looksLike(text)) {
      shared = ScaffoldingRoom.decode(text);
      if (shared == null) {
        widget.onWarn('通用房间码无效：应为 U/XXXX-XXXX-XXXX-XXXX 且校验通过');
        return;
      }
      // 游戏端口要等联机中心发现后查询，先用合法占位值建 RoomCode。
      code = RoomCode(
        networkName: shared.networkName,
        networkSecret: shared.networkSecret,
        gamePort: 25565,
      );
    } else {
      code = RoomCode.decode(text);
      if (code == null) {
        widget.onWarn('房间码无效：支持 ET1. 工坊码或 U/ 通用房间码');
        return;
      }
    }

    // Mod 一致性只对自家码有效：Scaffolding 码不带指纹字段。
    _fingerprintWarning = null;
    final mine = widget.fingerprint?.hash ?? '';
    if (code.modFingerprint.isNotEmpty &&
        mine.isNotEmpty &&
        !fingerprintMatches(mine, code.modFingerprint)) {
      const warn = '双方 Mod / 版本配置不一致，可能进不去世界';
      _fingerprintWarning = warn;
      widget.onWarn(warn);
    }

    if (!await _ensureBinary()) return;
    // 房主开了中继贡献时，房间码会带上对外端点；优先直连它，
    // 公共节点仍保留作为兜底（房主可能只做了 UPnP、端点临时不可达）。
    List<String>? joinNodes;
    if (code.relayEndpoint.isNotEmpty) {
      joinNodes = [code.relayEndpoint, ...code.nodes];
    }
    setState(() => _busy = true);
    try {
      await _controller.start(
        room: code,
        extraNodes: joinNodes,
        enableBroadcastRelay: _broadcastRelay,
      );
      _flushCleanupNotice();
      if (!mounted) return;
      setState(() {
        _room = code;
        _isScaffolding = shared != null;
        _scaffoldingCenter = null;
        _scaffoldingStatus = shared != null ? '正在寻找联机中心…' : null;
      });
      widget.onLog(shared != null
          ? '已加入通用房间，正在寻找联机中心…'
          : code.relayEndpoint.isEmpty
              ? '已加入房间，正在连接房主…'
              : '已加入房间，正在通过房主中继节点连接…');
      _collapseFlowAfterAction();
      _startPolling();
      if (shared != null) _startScaffoldingDiscovery();
    } catch (e) {
      widget.onWarn('加入房间失败：$e（若弹出 UAC 请点「是」）');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 陶瓦兼容房：等 peers 里出现联机中心，查游戏端口并启动心跳。
  void _startScaffoldingDiscovery() {
    _heartbeat?.cancel();
    var attempts = 0;
    _heartbeat = Timer.periodic(const Duration(seconds: 2), (timer) async {
      attempts++;
      if (!mounted || !_isScaffolding) {
        timer.cancel();
        return;
      }
      final peers = await _controller.peers();
      if (!mounted) return;
      final center = ScaffoldingCenter.fromPeers(peers);
      if (center == null) {
        // 备用公共节点从冷启动到建立 peer 可能要 20~30 秒，
        // 原 10 次（20 秒）超时会把「正在连中继」误判成「房主没开世界」。
        setState(() => _scaffoldingStatus = '等待联机中心上线…（$attempts/30）');
        if (attempts >= 30) {
          timer.cancel();
          setState(() => _scaffoldingStatus = '未找到联机中心，请确认房主已建世界');
          widget.onWarn('联机中心发现失败：房主可能还没在游戏里「对局域网开放」');
        }
        return;
      }

      // 找到中心后先查端口，成功后转为 5 秒心跳。
      final client = ScaffoldingClient(center.ipv4, center.port);
      try {
        final gamePort = await client.serverPort();
        if (!mounted) return;
        setState(() {
          _scaffoldingCenter = center;
          _scaffoldingStatus = '联机中心就绪 · 游戏端口 $gamePort';
          _room = RoomCode(
            networkName: _room!.networkName,
            networkSecret: _room!.networkSecret,
            gamePort: gamePort,
          );
        });
        widget.onLog('联机中心已发现：${center.ipv4}:${center.port}，游戏端口 $gamePort');
        timer.cancel();
        _startHeartbeat(center);
      } on ScaffoldingException catch (e) {
        // 服务器未启动（状态 32）时继续等，不算失败。
        if (attempts <= 5 || e.status != 32) {
          setState(() => _scaffoldingStatus = e.status == 32
              ? '房主世界还没开放局域网，等待中…'
              : '联机中心查询失败：${e.message}');
        }
        if (e.status != 32 && attempts >= 5) timer.cancel();
      }
    });
  }

  /// 规范要求的 5 秒玩家心跳。
  void _startHeartbeat(ScaffoldingCenter center) {
    _heartbeat?.cancel();
    final client = ScaffoldingClient(center.ipv4, center.port);
    Future<void> beat() async {
      try {
        await client.playerPing(
          name: 'MC玩家',
          machineId: _machineId(),
          vendor: 'mc-workshop',
        );
      } catch (_) {
        // 心跳失败不打断联机（可能只是中心瞬时抖动），下一轮重试。
      }
    }

    beat();
    _heartbeat = Timer.periodic(const Duration(seconds: 5), (_) => beat());
  }

  /// 稳定的设备标识：取机器名+用户名，避免多机碰撞。
  String _machineId() {
    final name = Platform.environment['COMPUTERNAME'] ?? 'unknown';
    final user = Platform.environment['USERNAME'] ?? '';
    return '$name-$user';
  }

  /// 房主侧：周期嗅本机 LAN 广播，把 MC 的真实端口同步给联机中心。
  ///
  /// 原版「对局域网开放」的端口每次随机（常见 5xxxx），房主手抄到联机页很容易
  /// 抄错，抄错的表现就是房客在多人列表点进去「连接失败」。房客改从联机中心
  /// 取端口后，就不再依赖房间码里那个可能过期的值。
  ///
  /// 监听 0.0.0.0（默认组播接口）而不是物理网卡：EasyTier 虚拟网卡启用后
  /// MC 的广播可能从虚拟网卡发出，钉物理网卡会漏掉真实端口。来源仍由
  /// sniffLocalLanPort 内部按「本机 IPv4」过滤，不会混入其他机器的世界。
  void _startPortSniffing() {
    _portSniff?.cancel();
    Future<void> tick() async {
      if (!mounted || !_isHost || _server == null) return;
      final port = await sniffLocalLanPort(
        timeout: const Duration(seconds: 2),
      );
      if (!mounted || port == null) return;
      final current = _server?.gamePort;
      if (current == port) return;
      setState(() {
        _server?.setGamePort(port);
        final r = _room;
        if (r != null) {
          _room = RoomCode(
            networkName: r.networkName,
            networkSecret: r.networkSecret,
            gamePort: port,
            modFingerprint: r.modFingerprint,
            relayEndpoint: r.relayEndpoint,
          );
        }
      });
      widget.onLog(
        '已自动识别游戏端口 $port'
        '${current != null && current != port ? '（联机页原填 $current）' : ''}，'
        '房客会按这个端口连接',
      );
    }

    unawaited(tick());
    _portSniff = Timer.periodic(const Duration(seconds: 5), (_) => tick());
  }

  void _startPolling() {    _poll?.cancel();
    // easytier-core 首次启动要初始化虚拟网卡与 STUN，实测 6 秒以上才有 RPC。
    // 首次延迟 6 秒再查，避免开局连续超时刷警告；之后每 3 秒刷新。
    _poll = Timer(const Duration(seconds: 6), () {
      _pollStatus();
      _poll?.cancel();
      _poll = Timer.periodic(const Duration(seconds: 3), (_) => _pollStatus());
    });
  }

  Future<void> _pollStatus() async {
    final node = await _controller.nodeInfo();
    final peers = await _controller.peers();
    if (!mounted) return;
    setState(() {
      _node = node;
      _peers = peers;
      // 房客侧：无论用哪种码加入，只要网络里有联机中心，
      // 「加入游戏」就应连它的虚拟 IP，而不是本机 IP。
      if (!_isHost) {
        final center = ScaffoldingCenter.fromPeers(peers);
        if (center != null && center.ipv4 != node?.ipv4) {
          _scaffoldingCenter = center;
        }
      }
    });
    // core 起不来（TUN 被杀软拦、端口冲突、缺 DLL）时 RPC 永远不响应，
    // UI 只会停在「获取中…」。连续 3 次（约 15 秒）无应答就把 core 日志
    // 尾部说出来，用户才知道该加白名单还是换节点。
    if (node == null) {
      _pollMisses++;
      if (_pollMisses == 3) {
        final tail = _controller.logTail();
        widget.onWarn(tail.isEmpty
            ? 'EasyTier 启动后一直没有响应：可能被杀毒软件拦住了虚拟网卡，'
                '或公共节点都不可达。可退出房间重试，并允许本程序通过防火墙。'
            : 'EasyTier 启动后一直没有响应，core 日志：$tail');
      }
    } else {
      _pollMisses = 0;
    }
  }

  Future<void> _stopRoom() async {
    _poll?.cancel();
    _poll = null;
    _heartbeat?.cancel();
    _heartbeat = null;
    _portSniff?.cancel();
    _portSniff = null;
    await _server?.stop();
    _server = null;
    setState(() => _busy = true);
    try {
      await _controller.stop();
      if (mounted) {
        setState(() {
          _room = null;
          _node = null;
          _peers = const [];
          _pollMisses = 0;
          _fingerprintWarning = null;
          _isHost = false;
          _sharedRoom = null;
          _centerPort = null;
          _isScaffolding = false;
          _scaffoldingCenter = null;
          _scaffoldingStatus = null;
        });
      }
      widget.onLog('已退出联机房间');
    } catch (e) {
      widget.onWarn('退出房间失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _joinGame() async {
    final room = _room;
    if (room == null || _busy) return;
    // 新一次尝试开始：清掉上一轮留在顶部的启动失败/崩溃提示。
    LanSessionNotice.instance.clear();
    // 端口映射是异步的，期间必须锁住按钮，否则连点会添加多条映射规则。
    setState(() => _busy = true);
    try {
      // 房主自己连本机 IP；房客必须连房主（联机中心或房主节点）的 IP。
      // 绝不能回退到本机 IP —— 那等于连自己的机器，必然连不上，而且表面上
      // 没有任何报错，用户只会看到「进不去」。
      // 房主的真实端口以联机中心上报的为准：MC「对局域网开放」每次端口都
      // 随机，房间码里可能是房主手抄的旧值。查不到再退回房间码里的端口。
      var gamePort = room.gamePort;
      final center = _scaffoldingCenter;
      if (!_isHost && center != null) {
        try {
          final reported =
              await ScaffoldingClient(center.ipv4, center.port).serverPort();
          if (reported > 0) gamePort = reported;
        } on ScaffoldingException catch (e) {
          widget.onLog('联机中心未报告游戏端口（${e.message}），'
              '改用房间码端口 $gamePort');
        } catch (_) {
          // 中心协议异常不阻断：房间码端口仍是合法兜底。
        }
      }

      final address = resolveJoinAddress(
        isHost: _isHost,
        selfIp: _node?.ipv4,
        centerIp: center?.ipv4,
        peers: _peers,
        gamePort: gamePort,
      );
      if (address == null) {
        widget.onWarn(_isHost
            ? '还没有拿到虚拟 IP，请先等几秒再试'
            : '还没发现房主节点：加入房间后通常需要 10 秒左右同步，'
                '请稍等一下再点「加入房主世界」。');
        return;
      }
      widget.onLog(_isHost
          ? '房主本机地址：$address'
          : _scaffoldingCenter != null
              ? '通过联机中心加入房主世界：$address'
              : '通过房主虚拟 IP 加入：$address');

      // LAN 发现模式：启动到主菜单，让用户在多人列表点 LAN 世界加入。
      // quickPlay 直连写死 ServerData.Type.OTHER，离线账号会被断连。
      final joinLan = widget.onJoinLan;
      if (joinLan == null) {
        widget.onJoin(address);
        return;
      }

      // 启动前先 TCP 摸一下房主端口：不通时先问一句再决定启动。
      //
      // 不能直接拦死：游戏「对局域网开放」后服务端有几秒空窗，房主刚点完
      // 就试的用户会被误判。所以给一个显式的「仍然加入」出口 —— LAN 广播
      // 会持续发，房主开放后回本页再点一次即可。
      final probe = parseHostPort(address);
      if (probe != null && !await _probeTcp(probe.host, probe.port)) {
        final go = await _confirmHostNotOpen(address);
        if (!go) {
          widget.onLog('已暂停加入：$address 暂未开放，'
              '等房主在游戏里「对局域网开放」后再点');
          return;
        }
        LanSessionNotice.instance.report(
          '房主端口 $address 暂未开放，已按你的选择继续启动；'
          '进游戏后多人列表里没有世界，等房主开放再回本页点一次。',
          isError: false,
        );
      }

      // auto / easytier 模式先尝试 EasyTier 运行时端口映射（陶瓦同款）。
      // 失败不阻断：不传 forwardPort，启动层会回退到工坊内置 TCP 代理。
      int? forwardPort;
      if (_lanAddressMode == 'auto' || _lanAddressMode == 'easytier') {
        final parsed = parseHostPort(address);
        if (parsed != null) {
          final portForward = EasyTierPortForward(dataDir: widget.dataDir);
          forwardPort = await portForward.add(parsed.host, parsed.port);
          if (forwardPort == null && _lanAddressMode == 'easytier') {
            widget.onWarn('EasyTier 端口映射不可用，已回退到工坊内置代理');
          }
        }
      }
      joinLan(address, forwardPort: forwardPort);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 一键直连：拿到房主虚拟 IP:端口，直接以「直接连接」方式进游戏。
  ///
  /// 与 [_joinGame] 的区别：这里**不伪造 LAN 广播**，也不依赖多人列表 ——
  /// 地址直接注入启动参数。适用场景是「联机房间里能建/进房，但多人列表里
  /// 看不到局域网世界」；用户实测手动输入 IP:端口一定能进，这条路就是它的
  /// 一键版，省掉抄地址的步骤。
  ///
  /// 只对房客有意义：房主连自己是 127.0.0.1 之外的虚拟 IP，也能进，
  /// 但没有任何必要（列表里本来就能看到）。
  Future<void> _joinDirect() async {
    final address = _directAddress;
    if (address == null || _busy) return;
    LanSessionNotice.instance.clear();
    setState(() => _busy = true);
    try {
      // 端口以联机中心上报为准（房主每次「对局域网开放」端口都会变）。
      final center = _scaffoldingCenter;
      var target = address;
      if (center != null && !_isHost) {
        try {
          final reported =
              await ScaffoldingClient(center.ipv4, center.port).serverPort();
          final parsed = parseHostPort(address);
          if (reported > 0 && parsed != null) {
            target = '${parsed.host}:$reported';
          }
        } catch (_) {
          // 中心查不到端口就沿用当前地址，别让直连因为查询失败而不可用。
        }
      }
      widget.onLog('直连加入房主世界：$target（跳过局域网列表）');
      widget.onJoin(target);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 3 秒内能否建立到房主游戏端口的 TCP 连接。只用于给出人话原因，不阻断。
  Future<bool> _probeTcp(String host, int port) async {
    try {
      final socket = await Socket.connect(
        host,
        port,
        timeout: const Duration(seconds: 3),
      );
      socket.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 房主端口探测不通时的确认框，返回 true 表示用户选择「仍然加入」。
  ///
  /// 默认（取消 / 点遮罩关闭）不启动：让用户先去催房主开局域网，比让他在
  /// 多人列表里对着一个连不上的条目反复点入要清楚得多。
  Future<bool> _confirmHostNotOpen(String address) async {
    final c = McColors.of(context);
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: c.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        titlePadding: const EdgeInsets.fromLTRB(18, 16, 18, 0),
        contentPadding: const EdgeInsets.fromLTRB(18, 10, 18, 0),
        actionsPadding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
        title: Row(
          children: [
            Icon(Icons.wifi_tethering_off, size: 18, color: c.gold),
            const SizedBox(width: 8),
            Text(
              '房主还没有开放世界',
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w600,
                color: c.text,
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '连不上 $address。',
                style: TextStyle(fontSize: 12.5, color: c.text2, height: 1.55),
              ),
              const SizedBox(height: 8),
              Text(
                '最常见的原因是房主还没在游戏里点「对局域网开放」，'
                '其次是房主的端口与房间码里的 $address 不一致（「对局域网开放」'
                '每次的端口都是随机的），或双方的虚拟网络还没连通。',
                style: TextStyle(fontSize: 12.5, color: c.text2, height: 1.55),
              ),
              const SizedBox(height: 8),
              Text(
                '建议让房主开放好，再回来点「加入房主世界」。',
                style: TextStyle(fontSize: 12.5, color: c.grass, height: 1.55),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('等房主开放'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('仍然加入'),
          ),
        ],
      ),
    );
    return go ?? false;
  }

  /// 联机会话结果条：启动失败、崩溃原因、房主端口未开放等跨页消息。
  Widget _sessionNotice(McColors c) {
    final notice = LanSessionNotice.instance;
    return AnimatedBuilder(
      animation: notice,
      builder: (context, _) {
        final msg = notice.message;
        if (msg == null) return const SizedBox.shrink();
        final tone = notice.isError ? c.red : c.gold;
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Container(
            padding: const EdgeInsets.fromLTRB(9, 7, 5, 7),
            decoration: BoxDecoration(
              color: c.card2,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: tone.withValues(alpha: 0.5)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  notice.isError
                      ? Icons.error_outline
                      : Icons.info_outline,
                  size: 14,
                  color: tone,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    msg,
                    style: TextStyle(fontSize: 11, color: tone, height: 1.45),
                  ),
                ),
                InkWell(
                  onTap: notice.clear,
                  borderRadius: BorderRadius.circular(4),
                  child: Padding(
                    padding: const EdgeInsets.all(3),
                    child: Icon(Icons.close, size: 13, color: c.muted),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// 记下「流程已看过」。失败不影响功能，纯 UI 偏好。
  Future<void> _markFlowSeen() async {
    try {
      final f = File(_flowFlagPath);
      if (!f.existsSync()) await f.writeAsString('1');
    } catch (_) {}
  }

  Future<void> _toggleFlow() async {
    final next = !_flowOpen;
    setState(() => _flowOpen = next);
    if (!next) await _markFlowSeen();
  }

  /// 房间建好后自动收起流程卡：此时用户需要的是房间码和下一步，
  /// 而不是再看一遍「怎么建房」。
  void _collapseFlowAfterAction() {
    if (!_flowOpen) return;
    setState(() => _flowOpen = false);
    unawaited(_markFlowSeen());
  }

  Future<void> _copy(String text, String what) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) widget.onLog('已复制$what到剪贴板');
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    final install = _install;
    final room = _room;
    return McPanel(
      title: '一键联机（虚拟局域网）',
      note: room == null
          ? '无需公网 IP 或自建服务器'
          : '房间进行中 · ${roomMembers(_peers, selfIp: _node?.ipv4).length} 个成员',
      icon: Icons.vpn_key_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '房主在游戏里「对局域网开放」拿到端口，生成房间码发给好友；'
            '好友输入房间码即可在同一虚拟局域网里加入。'
            '基于开源 EasyTier，联机组件已内置安装包，首次使用无需联网下载。',
            style: TextStyle(fontSize: 11.5, color: c.muted, height: 1.45),
          ),
          const SizedBox(height: 8),
          _usageFlow(c),
          const SizedBox(height: 10),
          _sessionNotice(c),
          _orphanNotice(c),
          if (_lanHint.shouldSuggestDirect)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Container(
                padding: const EdgeInsets.fromLTRB(9, 7, 7, 7),
                decoration: BoxDecoration(
                  color: c.card2,
                  borderRadius: BorderRadius.circular(6),
                  border: Border.all(color: c.gold.withValues(alpha: 0.5)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.playlist_remove_outlined, size: 14, color: c.gold),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        '当前实例带 FancyMenu 且接管了多人游戏界面：局域网世界'
                        '可能收得到广播却不显示。列表里看不到时，用下面'
                        '「复制直连地址」在游戏里点「直接连接」粘贴即可。',
                        style: TextStyle(fontSize: 11, color: c.gold, height: 1.45),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          // 联机走 LAN 发现 + 纯离线，注入离线皮肤 agent 会被原版 LAN 服务端
          // 以 Invalid signature for profile public key 拒绝。常驻告知用户，
          // 加入/创建时静默用默认皮肤（不弹窗打断）。
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
            decoration: BoxDecoration(
              color: c.card2,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: c.gold.withValues(alpha: 0.45)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.info_outline, size: 14, color: c.gold),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    '联机时无法使用离线皮肤和披风，将自动使用游戏默认皮肤进入'
                    '（注入皮肤会被 LAN 服务端拒绝连接）。',
                    style: TextStyle(fontSize: 11, color: c.gold, height: 1.45),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          if (_preparing) _downloadProgress(c),
          if (install != null && !install.ready && !_preparing)
            Container(
              padding: const EdgeInsets.fromLTRB(9, 7, 7, 7),
              decoration: BoxDecoration(
                color: c.card2,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: c.gold.withValues(alpha: 0.5)),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      '组件未就绪：${install.detail}。'
                      '${_repo.hasBundled ? '点「立即安装」从安装包复制，无需联网；' : '点「立即安装」联网下载；'}'
                      '也可以直接建房，届时会先自动安装。',
                      style: TextStyle(fontSize: 11, color: c.gold, height: 1.45),
                    ),
                  ),
                  const SizedBox(width: 8),
                  smallBtn(
                    context,
                    label: '安装',
                    icon: Icons.download,
                    primary: true,
                    onTap: _busy ? null : _installNow,
                  ),
                ],
              ),
            ),
          if (room == null) ...[
            const SizedBox(height: 4),
            Row(
              children: [
                SizedBox(
                  width: 92,
                  child: TextField(
                    controller: _portCtl,
                    decoration: const InputDecoration(
                      hintText: '游戏端口',
                      isDense: true,
                    ),
                    keyboardType: TextInputType.number,
                  ),
                ),
                const SizedBox(width: 8),
                smallBtn(
                  context,
                  label: '创建房间',
                  icon: Icons.add,
                  primary: true,
                  onTap: _busy || _preparing ? null : _createRoom,
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _codeCtl,
                    decoration: const InputDecoration(
                      hintText: '粘贴 ET1. 工坊码或 U/ 通用房间码',
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                smallBtn(
                  context,
                  label: '加入房间',
                  icon: Icons.login,
                  onTap: _busy || _preparing ? null : _joinRoom,
                ),
              ],
            ),
            const SizedBox(height: 8),
            _addressModeSection(c),
            const SizedBox(height: 8),
            _broadcastRelaySection(c),
            const SizedBox(height: 8),
            _relaySection(c),
          ] else ...[
            const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: c.card2,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: c.line2),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      McPill('房间进行中', tone: McTone.ok),
                      const SizedBox(width: 6),
                      McPill('端口 ${room.gamePort}', tone: McTone.run),
                      const SizedBox(width: 6),
                      if (_isHost || _isScaffolding)
                        McPill('通用联机', tone: McTone.run),
                      if (_relayEnabled)
                        McPill('共享中继中', tone: McTone.warn),
                      const Spacer(),
                      smallBtn(
                        context,
                        label: '复制工坊码',
                        icon: Icons.copy,
                        onTap: () => _copy(room.encode(), '工坊房间码'),
                      ),
                    ],
                  ),
                  if (_isHost && _sharedRoom != null) ...[
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '通用码（陶瓦 / HMCL / PCL CE 可用）：${_sharedRoom!.code}',
                            style: TextStyle(fontSize: 10.5, color: c.muted),
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        const SizedBox(width: 6),
                        smallBtn(
                          context,
                          label: '复制通用码',
                          icon: Icons.copy,
                          onTap: () =>
                              _copy(_sharedRoom!.code, '通用房间码'),
                        ),
                      ],
                    ),
                  ],
                  _nextStepBar(c),
                  const SizedBox(height: 8),
                  Text(
                    '本机虚拟 IP：${_node?.ipv4 ?? '获取中…'}'
                    '${_isHost && _centerPort != null ? ' · 联机中心端口 $_centerPort' : ''}',
                    style: TextStyle(fontSize: 11.5, color: c.text),
                  ),
                  if (_directAddress != null) ...[
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            '直连地址：$_directAddress',
                            style: TextStyle(fontSize: 11, color: c.text2),
                          ),
                        ),
                        const SizedBox(width: 6),
                        smallBtn(
                          context,
                          label: '复制直连地址',
                          icon: Icons.content_copy,
                          onTap: () => _copy(_directAddress!, '直连地址'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 5),
                    // 局域网世界收不到时的出口。跨机联机里「广播没到」是常态
                    // （FancyMenu 接管列表、虚拟网卡抢了组播出口等），而直连
                    // 走的是同一条虚拟网络、不受发现协议影响 —— 用户实测手动
                    // 填 IP:端口一定能进。所以这里给一个一键直连，别让人抄地址。
                    Row(
                      children: [
                        smallBtn(
                          context,
                          label: '直连加入（不走列表）',
                          icon: Icons.login,
                          primary: true,
                          onTap: _busy ? null : _joinDirect,
                        ),
                        const SizedBox(width: 6),
                        Expanded(
                          child: Text(
                            '多人列表看不到世界时用这个',
                            style: TextStyle(fontSize: 10.5, color: c.muted),
                          ),
                        ),
                      ],
                    ),
                  ],
                  if (_isScaffolding && _scaffoldingStatus != null) ...[
                    const SizedBox(height: 6),
                    Text(
                      _scaffoldingStatus!,
                      style: TextStyle(
                        fontSize: 11,
                        color: _scaffoldingCenter != null ? c.grass : c.gold,
                      ),
                    ),
                  ],
                  const SizedBox(height: 6),
                  if (roomMembers(_peers, selfIp: _node?.ipv4).isEmpty)
                    Text(
                      '暂无其他成员。把房间码发给好友，等待加入…',
                      style: TextStyle(fontSize: 11, color: c.muted),
                    )
                  else
                    for (final p in roomMembers(_peers, selfIp: _node?.ipv4))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Row(
                          children: [
                            Icon(
                              p.isDirect ? Icons.bolt : Icons.hub_outlined,
                              size: 13,
                              color: p.isDirect ? c.grass : c.gold,
                            ),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                '${p.hostname.isEmpty ? p.ipv4 : p.hostname}  '
                                '${p.isDirect ? '直连' : '中继'}'
                                '${p.protocol.isEmpty ? '' : '·${p.protocol.toUpperCase()}'}  '
                                '${p.latMs.toStringAsFixed(1)} ms  '
                                '丢包 ${p.lossRate.toStringAsFixed(1)}%',
                                style: TextStyle(fontSize: 11, color: c.text2),
                              ),
                            ),
                          ],
                        ),
                      ),
                  if (_fingerprintWarning != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      _fingerprintWarning!,
                      style: TextStyle(fontSize: 11, color: c.red),
                    ),
                  ],
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      smallBtn(
                        context,
                        label: '加入房主世界',
                        icon: Icons.play_arrow,
                        primary: true,
                        onTap: _busy ? null : () => unawaited(_joinGame()),
                      ),
                      const SizedBox(width: 8),
                      smallBtn(
                        context,
                        label: '退出房间',
                        icon: Icons.stop,
                        onTap: _busy ? null : _stopRoom,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 10),
          _coreLogPanel(c),
        ],
      ),
    );
  }

  /// 软件内运行日志：替代原先 easytier-core 的独立黑色控制台。
  ///
  /// 提权进程无法把 stdout 直接管道回普通权限的 Dart 进程，所以 core 本身
  /// 继续写 --file-log-dir；这里只读取滚动日志尾部。收起时保留入口和最新
  /// 一行，展开后显示最近 80 行，不新增或复制任何组网状态。
  Widget _coreLogPanel(McColors c) {
    final lines = _controller.recentLogLines(maxLines: 80);
    final latest = lines.isEmpty ? '' : lines.last;
    return Container(
      key: const Key('easytier_embedded_log'),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: const Key('easytier_embedded_log_toggle'),
            borderRadius: BorderRadius.circular(7),
            onTap: () => setState(() => _logExpanded = !_logExpanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                children: [
                  Icon(Icons.terminal_rounded, size: 15, color: c.diamond),
                  const SizedBox(width: 7),
                  Text(
                    '联机组件日志',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: c.text,
                    ),
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      latest.isEmpty ? '控制台已收进软件，等待组件输出…' : latest,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 10.5, color: c.muted),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _logExpanded ? '收起' : '展开',
                    style: TextStyle(fontSize: 10.5, color: c.diamond),
                  ),
                  Icon(
                    _logExpanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 17,
                    color: c.muted,
                  ),
                ],
              ),
            ),
          ),
          if (_logExpanded)
            Container(
              constraints: const BoxConstraints(maxHeight: 190),
              margin: const EdgeInsets.fromLTRB(9, 0, 9, 9),
              padding: const EdgeInsets.all(9),
              decoration: BoxDecoration(
                color: c.page,
                borderRadius: BorderRadius.circular(5),
                border: Border.all(color: c.line2),
              ),
              child: lines.isEmpty
                  ? Text(
                      '暂无组件日志。创建或加入房间后，EasyTier 的网络、节点与网卡信息会显示在这里。',
                      style: TextStyle(fontSize: 10.5, color: c.muted),
                    )
                  : SingleChildScrollView(
                      child: SelectableText(
                        lines.join('\n'),
                        style: McColors.mono.copyWith(
                          fontSize: 10,
                          height: 1.45,
                          color: c.text2,
                        ),
                      ),
                    ),
            ),
        ],
      ),
    );
  }

  /// 使用流程卡：房主 / 房客两条线，各三步。
  ///
  /// 联机这件事的难点不在点按钮，而在「游戏里对局域网开放」和「多人列表刷新」
  /// 这两个游戏内动作——用户找不到就会以为联机坏了。所以流程必须写清游戏内
  /// 那一步，并且默认展开给第一次用的人看。
  Widget _usageFlow(McColors c) {
    return Container(
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: const Key('mp_flow_toggle'),
            borderRadius: BorderRadius.circular(6),
            onTap: _toggleFlow,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 8),
              child: Row(
                children: [
                  Icon(Icons.route_outlined, size: 14, color: c.grass),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '使用流程',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: c.text,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text(
                    _flowOpen ? '收起流程' : '展开流程',
                    style: TextStyle(fontSize: 10.5, color: c.muted),
                  ),
                  Icon(
                    _flowOpen ? Icons.expand_less : Icons.expand_more,
                    size: 16,
                    color: c.muted,
                  ),
                ],
              ),
            ),
          ),
          if (_flowOpen)
            Padding(
              padding: const EdgeInsets.fromLTRB(9, 0, 9, 9),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _flowRoleHeader(c, '我是房主（开世界的人）', true),
                  _flowStep(c, 1, '进游戏创建世界，按 Esc →「对局域网开放」，'
                      '记下游戏给的端口号（默认 25565）。', c.grass),
                  _flowStep(c, 2, '回到这里填这个端口，点「创建房间」——'
                      '房间码会自动复制到剪贴板。', c.grass),
                  _flowStep(c, 3, '把房间码发给好友（QQ / 微信直接粘贴即可）。'
                      '好友加入后，你继续在游戏里正常玩，好友会看到你的世界。', c.grass),
                  const SizedBox(height: 6),
                  const Divider(height: 1),
                  const SizedBox(height: 6),
                  _flowRoleHeader(c, '我是房客（加入的人）', false),
                  _flowStep(c, 1, '粘贴房主给的房间码，点「加入房间」。', c.diamond),
                  _flowStep(c, 2, '等「本机虚拟 IP」出现——首次会从安装包解压联机组件，'
                      '大约十几秒（这步不用下载）；联机本身需要联网。', c.diamond),
                  _flowStep(c, 3, '房主开好局域网后，点「加入房主世界」；'
                      '若多人列表没刷出来，返回主菜单再进一次。', c.diamond),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: c.card,
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(color: c.line2),
                    ),
                    child: Text(
                      '开始前确认：① 双方的 MC 版本与 Mod 必须一致（房间码自带配置指纹，'
                      '不一致会红字提示）；② 两端的游戏昵称必须不同，都叫 Steve 会被踢'
                      '（报「此名称已被占用」），进游戏前先在设置里改成不同名字；'
                      '③ 联机时自动使用默认皮肤，离线皮肤和披风不会生效。',
                      style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.45),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _flowRoleHeader(McColors c, String text, bool host) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Icon(
            host ? Icons.wifi_tethering : Icons.login,
            size: 13,
            color: host ? c.grass : c.diamond,
          ),
          const SizedBox(width: 5),
          Text(
            text,
            style: TextStyle(
              fontSize: 11,
              color: c.text,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _flowStep(McColors c, int n, String text, Color accent) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 15,
            height: 15,
            margin: const EdgeInsets.only(top: 1),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.16),
              shape: BoxShape.circle,
            ),
            child: Text(
              '$n',
              style: TextStyle(
                fontSize: 9.5,
                color: accent,
                fontWeight: FontWeight.w700,
                height: 1.1,
              ),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 11, color: c.text2, height: 1.45),
            ),
          ),
        ],
      ),
    );
  }

  /// 房间里的「下一步该做什么」。按角色和当前进度给一句明确指令，
  /// 用户不用回头翻流程——这是建房后最容易卡住的地方。
  String? _nextStepText() {
    if (_room == null) return null;
    if (_isHost) {
      if (roomMembers(_peers, selfIp: _node?.ipv4).isEmpty) {
        return '下一步：把房间码发给好友。好友加入后，你再去游戏里「对局域网开放」。';
      }
      return '成员已进房间：现在去游戏里「对局域网开放」，让好友点「加入房主世界」。';
    }
    if (_isScaffolding && _scaffoldingCenter == null) {
      return '正在等房主的联机中心上线，通常 10~30 秒，先别退房间。';
    }
    return '下一步：房主开好局域网后点「加入房主世界」；列表没刷出来就返回主菜单重进一次。';
  }

  Widget _nextStepBar(McColors c) {
    final text = _nextStepText();
    if (text == null) return const SizedBox.shrink();
    return Container(
      key: const Key('mp_next_step'),
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
      decoration: BoxDecoration(
        color: c.grass.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.grass.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.arrow_forward, size: 13, color: c.grass),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 11, color: c.text2, height: 1.45),
            ),
          ),
        ],
      ),
    );
  }

  /// LAN 地址方案选择：自动 / EasyTier 映射 / 内置代理 / 仅真实 LAN。
  /// 只在未建房时显示——core 已启动后改模式不影响已建立的转发规则。
  Widget _addressModeSection(McColors c) {
    const modes = <String, String>{
      'auto': '自动',
      'easytier': 'ET 映射',
      'proxy': '内置代理',
      'lan': '仅 LAN',
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.alt_route, size: 14, color: c.muted),
              const SizedBox(width: 6),
              Text('地址方案', style: TextStyle(fontSize: 11.5, color: c.text2)),
            ],
          ),
          const SizedBox(height: 5),
          Wrap(
            spacing: 5,
            runSpacing: 4,
            children: [
              for (final entry in modes.entries)
                smallBtn(
                  context,
                  label: entry.value,
                  primary: _lanAddressMode == entry.key,
                  onTap: _busy || _preparing
                      ? null
                      : () {
                          setState(() => _lanAddressMode = entry.key);
                          widget.onLanAddressModeChanged?.call(entry.key);
                        },
                ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            '自动：真实广播 → EasyTier 映射 → 内置代理，逐级兜底',
            style: TextStyle(fontSize: 10, color: c.muted),
          ),
        ],
      ),
    );
  }

  /// 广播中继由 `instance/windows_udp_broadcast.rs` 用 WinDivert 抓包实现
  /// （不是 Npcap 的 Packet.dll —— 那只是 libpcap 兼容层，EasyTier 用的是
  /// 纯 Rust 的 pnet_packet 解析）。组件包为降低杀软误判已不带 WinDivert，
  /// 因此默认不可开；用户自己把驱动放回组件目录仍可用。
  bool get _broadcastRelayUsable => File(
        '${_repo.versionDir}${Platform.pathSeparator}WinDivert64.sys',
      ).existsSync();

  /// UDP 广播中继开关：让 EasyTier 转发 LAN 发现广播，作为跨机发现房主世界
  /// 的第二条路径。默认关闭（工坊已内置伪造广播兜底），高级用户可按需开启。
  Widget _broadcastRelaySection(McColors c) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.line2),
      ),
      child: Row(
        children: [
          Icon(Icons.broadcast_on_personal, size: 14, color: c.muted),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              'EasyTier 广播中继${_broadcastRelay ? '（已开启）' : ''}',
              style: TextStyle(fontSize: 11.5, color: c.text2),
            ),
          ),
          smallBtn(
            context,
            label: _broadcastRelay ? '关闭' : '开启',
            onTap: _busy || _preparing
                ? null
                : () {
                    // 中继在 Windows 上由 windows_udp_broadcast.rs 调 WinDivert
                    // 抓包实现。组件包为降低杀软误判已不带这个内核驱动，缺它
                    // 时 core 会在 relay 初始化阶段失败。与其让用户开了之后
                    // 联机整体起不来，不如在这里挡住并说明默认路径已经够用。
                    if (!_broadcastRelay && !_broadcastRelayUsable) {
                      widget.onWarn(
                        'EasyTier 广播中继需要 WinDivert 内核驱动，为降低杀软误判'
                        '已从安装包移除；默认的「伪造 LAN 广播」已能跨机发现房主世界，'
                        '无需开启这一项。',
                      );
                      return;
                    }
                    setState(() => _broadcastRelay = !_broadcastRelay);
                  },
          ),
        ],
      ),
    );
  }

  /// 中继贡献配置区：默认折叠，避免干扰普通用户；开启后随房间码带给好友。
  Widget _relaySection(McColors c) {
    return Container(
      padding: const EdgeInsets.all(9),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.hub_outlined, size: 14, color: c.muted),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '共享中继节点${_relayEnabled ? '（已开启）' : ''}',
                  style: TextStyle(fontSize: 11.5, color: c.text2),
                ),
              ),
              smallBtn(
                context,
                label: _relayEnabled ? '关闭' : '开启',
                onTap: _busy || _preparing
                    ? null
                    : () {
                        setState(() => _relayEnabled = !_relayEnabled);
                      },
              ),
              if (_relayEnabled) ...[
                const SizedBox(width: 8),
                smallBtn(
                  context,
                  label: _relayExpanded ? '收起' : '设置',
                  onTap: () => setState(() => _relayExpanded = !_relayExpanded),
                ),
              ],
            ],
          ),
          if (_relayEnabled && _relayExpanded) ...[
            const SizedBox(height: 6),
            Text(
              '本机在房间内额外开放监听端口，打洞失败时可帮好友中转；'
              '有公网 IP 时填对外端点，好友会优先直连。',
              style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.4),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                SizedBox(
                  width: 92,
                  child: TextField(
                    controller: _relayPortCtl,
                    decoration: const InputDecoration(
                      hintText: '监听端口',
                      isDense: true,
                    ),
                    keyboardType: TextInputType.number,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _relayEndpointCtl,
                    decoration: const InputDecoration(
                      hintText: '对外端点（可选）tcp://IP:端口',
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _downloadProgress(McColors c) {
    final ratio = _downloadRatio;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(9),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _installingBundled
                ? '正在安装内置联机组件…'
                : (ratio == null
                    ? '正在下载 EasyTier…'
                    : '下载中 ${(ratio * 100).toStringAsFixed(0)}%'),
            style: TextStyle(fontSize: 11, color: c.text2),
          ),
          const SizedBox(height: 6),
          LinearProgressIndicator(
            value: ratio,
            minHeight: 4,
            color: c.grass,
            backgroundColor: c.line2,
          ),
        ],
      ),
    );
  }
}

/// 真正的房间成员：排除自身节点与公共服务器（PublicServer_*）。
///
/// easytier-cli 的 peer 列表里必然带一行自己和至少一行公共服务器，直接用
/// `_peers.isEmpty` 判断「有没有好友加入」会把它们误算成成员，刚建好房就
/// 显示「成员已进房间」（历史 bug）。
///
/// 自身识别用两条独立判据，任一命中即排除：
/// 1. `cost=Local`（[EasyTierPeerInfo.isSelf]）；
/// 2. peer 的虚拟 IP 等于本机虚拟 IP [selfIp]。
///
/// 加第 2 条是因为开启联机中心后本机 hostname 变成
/// `scaffolding-mc-server-{port}`，不再是机器名，某些 CLI 版本这一行的 cost
/// 字段可能不是 `Local`；IP 匹配不依赖 hostname / cost 的取值，更稳。
List<EasyTierPeerInfo> roomMembers(
  List<EasyTierPeerInfo> peers, {
  String? selfIp,
}) {
  // 兼容带 /24 后缀的写法（正常路径下 node/peer IP 已 normalize，这里是兜底）：
  // 两侧都要剥，否则 peer 带后缀而 self 不带时会漏判自身，误报「成员已进房间」。
  final self = normalizeEasyTierIpv4((selfIp ?? '').trim());
  return peers
      .where(
        (p) =>
            !p.isSelf &&
            !p.isPublicNode &&
            (self.isEmpty || normalizeEasyTierIpv4(p.ipv4) != self),
      )
      .toList();
}

/// 决定「加入房主世界」要连哪个地址。
///
/// - 房主连本机虚拟 IP；
/// - 房客优先连联机中心，其次按 hostname 前缀找房主节点；
/// - **找不到房主时返回 null，绝不回退到本机 IP** —— 那等于连自己的机器，
///   现象是点击后一直连不上、也没有任何报错（历史 bug）。
///
/// 房主统一用 `scaffolding-mc-server-<端口>` 当 hostname（自家房也走这条
/// 路径，为的是让房客能发现联机中心），所以按前缀匹配即可。
String? resolveJoinAddress({
  required bool isHost,
  required String? selfIp,
  required String? centerIp,
  required List<EasyTierPeerInfo> peers,
  required int gamePort,
}) {
  // 源头已 normalize，这里仍兜底剥 /24：CIDR 后缀进 host:port 会直接
  // 导致 Socket.connect 失败，且曾造成「能看到房间但点进去连不上」。
  final self = normalizeEasyTierIpv4((selfIp ?? '').trim());
  if (isHost) {
    return self.isEmpty ? null : '$self:$gamePort';
  }
  final center = normalizeEasyTierIpv4((centerIp ?? '').trim());
  if (center.isNotEmpty && center != self) return '$center:$gamePort';
  for (final p in peers) {
    if (!p.hostname.startsWith(kScaffoldingHostPrefix)) continue;
    final ip = normalizeEasyTierIpv4(p.ipv4);
    if (ip.isEmpty || ip == self) continue;
    return '$ip:$gamePort';
  }
  return null;
}
