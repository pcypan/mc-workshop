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

part 'easytier_panel_install.dart';
part 'easytier_panel_room.dart';
part 'easytier_panel_join.dart';
part 'easytier_panel_flow.dart';
part 'easytier_panel_ui.dart';
part 'easytier_panel_settings.dart';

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
