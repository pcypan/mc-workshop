/// EasyTier 联机服务（核心层）。
///
/// 职责边界：
/// - 二进制安装 / 校验 / 解压 / 版本管理（优先用安装包内置组件，缺失才联网补下）
/// - 房间码编解码
/// - easytier-core 进程启停、状态轮询
///
/// 不做任何 UI。EasyTier 是 LGPL-3.0 开源异地组网工具，本模块只通过 CLI
/// 驱动外部进程，不修改、不静态链接其代码。内置组件放在安装目录
/// `easytier/<version>/`，随安装包与便携版一起分发，首次联机无需联网。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:archive/archive_io.dart';

import '../launcher/net_engine.dart'
    show FileChecker, NetFile, NetProgress, NetTask;
import 'easytier_nodes.dart'
    show kEasyTierDefaultNodes, sortEasyTierNodesByHealth;
export 'easytier_nodes.dart'
    show EasyTierNode, EasyTierNodeTier, kEasyTierDefaultNodes, kEasyTierNodePool;
import 'update_checker.dart' show sha256File;

/// 官方发布版本。升级时改这里 + [officialZipSha256] + 文件名。
const String kEasyTierVersion = '2.6.4';

/// 官方 Windows x86_64 zip 的 SHA256（v2.6.4，从 GitHub Release 实测）。
const String kEasyTierZipSha256 =
    '27af91e270e554709b048bd32327fefd2dfce5062ae1e8701af7550c6f525f84';

/// 官方发布直链 + 备用（gh-proxy）。
const List<String> kEasyTierDownloadUrls = [
  'https://gh-proxy.com/https://github.com/EasyTier/EasyTier/releases/download/'
      'v$kEasyTierVersion/easytier-windows-x86_64-v$kEasyTierVersion.zip',
  'https://github.com/EasyTier/EasyTier/releases/download/'
      'v$kEasyTierVersion/easytier-windows-x86_64-v$kEasyTierVersion.zip',
];

/// 使用需要的二进制文件名。
///
/// 保留 `easytier-core.exe` / `easytier-cli.exe`、TUN 所需的 `wintun.dll`，
/// 以及 `Packet.dll`——**它是 core 的硬依赖，不能省**：
/// 从 2.6.4 的 easytier-core.exe PE 导入表可直接读到 `packet.dll`，Windows
/// 加载器在进程创建时就要解析它。此前误以为 EasyTier 只用纯 Rust 的
/// pnet_packet、不加载 Npcap，把它当多余文件删掉，结果只有开发机这种
/// 装了 Npcap（System32 有 packet.dll）的环境能跑；没装 Npcap 的用户机器
/// 启动 core 直接弹「由于找不到 packet.dll，无法继续执行代码」，联机全废。
/// 官方 zip 自带 Packet.dll（SHA256 c7c03a87…eacac），随组件分发即可，
/// 它只依赖系统 DLL，不引入额外文件。
///
/// 官方 zip 里的 WinDivert64.sys 故意不打进来，它不是 EasyTier 的主路径依赖：
/// 从 2.6.4 的二进制字符串可以确认它只服务三条可选路径：
/// `tunnel/fake_tcp/netfilter/windivert.rs`（FakeTCP 传输的包过滤）、
/// `--proxy-forward-by-system`（系统内核转发子网代理、禁用内置 NAT）、
/// `instance/windows_udp_broadcast.rs`（UDP 广播中继的抓包）。
/// 本项目三条都不用：隧道走默认的 tcp/udp，转发走 `port-forward`，
/// LAN 发现走工坊自己伪造广播。而 WinDivert 被 LOLDrivers 收录、
/// 卡巴斯基直接报 `not-a-virus:RiskTool.Multi.WinDivert`，随包带它
/// 等于主动申请杀软误报。缺 WinDivert 时广播中继开关会禁用并说明原因
/// （见 easytier_panel），而不是让 core 带着 relay 参数起不来。
const List<String> kEasyTierRequiredFiles = [
  'easytier-core.exe',
  'easytier-cli.exe',
  'wintun.dll',
  'Packet.dll',
];

/// 旧版本随包分发过、现在不再需要的文件。升级后要主动删掉：Inno 覆盖安装
/// 只替换同名文件，不会清理这些残留，留着同样会被杀软扫描到。
const List<String> kEasyTierObsoleteFiles = [
  'WinDivert64.sys',
];

/// EasyTier 二进制的运行根目录，必须是**纯 ASCII 路径**。
///
/// 为什么必须换目录（2026-12-04 实测）：
/// 二进制放在含中文的 `D:\MC 汉化启动器\userdata\easytier\2.6.4\` 时，用
/// `Start-Process -Verb RunAs` 提权启动 core 会随机失败——进程根本不出现，
/// 或起来 1~5 秒后消失，且不写日志；`--no-tun` 下却稳定存活。同一份二进制
/// 复制到纯 ASCII 路径后，提权启动稳定、TUN 网卡创建成功、虚拟 IP 正常下发。
///
/// 因为 TUN 网卡必须提权创建，而提权（ShellExecute）对非 ANSI 路径不稳定，
/// 所以运行目录固定放到 `%LOCALAPPDATA%\MCWorkshop`。中文用户名时
/// `LOCALAPPDATA` 本身含中文，退到 `%ProgramData%\MCWorkshop`（几乎一定是
/// ASCII，且默认允许普通用户创建子目录）。都不可用时返回空串，调用方回退
/// 到原数据目录——宁可保持旧行为，也不要在没有把握时换路径。
String easyTierRunRoot({String dataDir = '', Map<String, String>? env}) {
  if (!Platform.isWindows) return '';
  // 原数据目录本身是纯 ASCII 时不必换：数据都留在安装目录下更好管理，
  // 也只有「中文安装路径」才会踩到提权不稳的问题。
  if (dataDir.isNotEmpty && _isAsciiPath(dataDir)) return '';
  final e = env ?? Platform.environment;
  final localAppData = e['LOCALAPPDATA'] ?? '';
  if (localAppData.isNotEmpty) {
    final c = '$localAppData${Platform.pathSeparator}MCWorkshop';
    if (_isAsciiPath(c)) return c;
  }
  final programData = e['ProgramData'] ?? e['PROGRAMDATA'] ?? '';
  if (programData.isNotEmpty) {
    final c = '$programData${Platform.pathSeparator}MCWorkshop';
    if (_isAsciiPath(c)) return c;
  }
  return '';
}

bool _isAsciiPath(String path) {
  for (final unit in path.codeUnits) {
    if (unit > 127) return false;
  }
  return true;
}

/// 二进制安装状态。
class EasyTierInstallState {
  final bool ready;
  final String directory;
  final String version;
  final String detail;

  /// true 表示当前组件来自安装包内置文件（尚未走网络）。
  final bool bundled;

  const EasyTierInstallState({
    required this.ready,
    required this.directory,
    required this.version,
    required this.detail,
    this.bundled = false,
  });
}

/// 二进制仓库：内置组件优先 → 校验 → 安装；缺失时下载 → 校验 → 解压。
///
/// 安装到 [runRoot]/easytier/[version]/，多版本并存；旧版本不删（和安装包
/// 版本保留规则一致），但默认只用 [kEasyTierVersion]。
/// 内置组件位于 exe 同级 `easytier/<version>/`（[bundledRoot] 可覆盖，便于测试）。
///
/// [runRoot] 是**运行**二进制的位置，与用户数据目录 [dataDir] 分开：提权启动
/// 对非 ASCII 路径不稳定（见 [easyTierRunRoot]），所以生产环境把二进制放到
/// 纯 ASCII 目录，数据/日志仍留在 [dataDir]。测试与旧调用不传 [runRoot] 时
/// 退化为 [dataDir]，行为与之前完全一致。
class EasyTierBinaryRepo {
  EasyTierBinaryRepo(this.dataDir, {String? bundledRoot, String? runRoot})
      : bundledRoot = bundledRoot ?? _defaultBundledRoot(),
        runRoot = runRoot ?? '';

  final String dataDir;
  final String bundledRoot;

  /// 二进制与 core 日志的根目录；空串表示沿用 [dataDir]。
  final String runRoot;

  /// 实际使用的根目录。
  String get root => runRoot.isEmpty ? dataDir : runRoot;

  /// 旧版本（换目录之前）的安装位置，用于一次性迁移，避免重下 24 MB。
  String get legacyVersionDir =>
      '$dataDir${Platform.pathSeparator}easytier${Platform.pathSeparator}$kEasyTierVersion';

  static String _defaultBundledRoot() {
    final parts = Platform.resolvedExecutable.split(Platform.pathSeparator);
    parts.removeLast();
    return parts.join(Platform.pathSeparator);
  }

  String get versionDir =>
      '$root${Platform.pathSeparator}easytier${Platform.pathSeparator}$kEasyTierVersion';
  String get bundledVersionDir =>
      '$bundledRoot${Platform.pathSeparator}easytier${Platform.pathSeparator}$kEasyTierVersion';
  String get corePath =>
      '$versionDir${Platform.pathSeparator}easytier-core.exe';
  String get cliPath => '$versionDir${Platform.pathSeparator}easytier-cli.exe';
  String get zipPath =>
      '$root${Platform.pathSeparator}easytier${Platform.pathSeparator}'
      'easytier-windows-x86_64-v$kEasyTierVersion.zip';

  /// core 的文件日志目录。放 [root] 而非 [dataDir]：core 是提权进程，
  /// 中文路径下连日志都写不出来（实测日志目录一直为空），换到 ASCII 路径后
  /// 才能拿到崩溃原因。
  String get logDir =>
      '$root${Platform.pathSeparator}easytier${Platform.pathSeparator}logs';

  bool _migrateTried = false;

  /// 把旧位置（[dataDir] 下）已装好的组件复制到新 [root]，只做一次。
  ///
  /// 只复制 [kEasyTierRequiredFiles]：`WinDivert64.sys` 这类历史残留不搬，
  /// 正好顺手清掉。复制失败静默——后面还有内置组件/联网兜底，不能因为
  /// 迁移失败就把联机卡死。
  void _migrateLegacyIfNeeded() {
    if (_migrateTried) return;
    _migrateTried = true;
    if (root == dataDir) return;
    if (_allPresent(versionDir)) return;
    if (!_allPresent(legacyVersionDir)) return;
    try {
      final dst = Directory(versionDir);
      if (!dst.existsSync()) dst.createSync(recursive: true);
      for (final name in kEasyTierRequiredFiles) {
        File('$legacyVersionDir${Platform.pathSeparator}$name')
            .copySync('$versionDir${Platform.pathSeparator}$name');
      }
    } catch (_) {
      // 迁移失败就走正常安装流程（内置组件或联网补下）。
    }
  }

  /// 安装包是否自带该版本的完整组件。
  bool get hasBundled => _allPresent(bundledVersionDir);

  static bool _allPresent(String dir) {
    for (final name in kEasyTierRequiredFiles) {
      if (!File('$dir${Platform.pathSeparator}$name').existsSync()) return false;
    }
    return true;
  }

  /// 已安装且文件齐全时返回 ready。
  EasyTierInstallState inspect() {
    _migrateLegacyIfNeeded();
    if (_allPresent(versionDir)) {
      _pruneObsoleteFiles();
      return EasyTierInstallState(
        ready: true,
        directory: versionDir,
        version: kEasyTierVersion,
        detail: 'EasyTier $kEasyTierVersion 已就绪',
        bundled: hasBundled,
      );
    }
    return EasyTierInstallState(
      ready: false,
      directory: versionDir,
      version: '',
      detail: '缺少文件：${_missing(versionDir).join('、')}',
    );
  }

  static List<String> _missing(String dir) => kEasyTierRequiredFiles
      .where((name) => !File('$dir${Platform.pathSeparator}$name').existsSync())
      .toList();

  /// 清掉历史版本随包带过的内核驱动/抓包库（见 [kEasyTierObsoleteFiles]）。
  /// 用户数据目录与安装目录都要清：前者是复制过来的，后者是升级安装没覆盖掉的。
  /// 失败静默——文件删不掉不影响联机，只是杀软可能仍会报。
  void _pruneObsoleteFiles() {
    for (final dir in <String>{versionDir, bundledVersionDir}) {
      for (final name in kEasyTierObsoleteFiles) {
        try {
          final f = File('$dir${Platform.pathSeparator}$name');
          if (f.existsSync()) f.deleteSync();
        } catch (_) {}
      }
    }
  }

  /// 从安装包内置目录复制到用户数据目录；manifest.json 存在时逐个校验 SHA256。
  Future<void> _copyBundled() async {
    final src = bundledVersionDir;
    final dst = Directory(versionDir);
    if (!dst.existsSync()) dst.createSync(recursive: true);

    Map<String, String>? expected;
    final manifest = File('$src${Platform.pathSeparator}manifest.json');
    if (manifest.existsSync()) {
      try {
        final m = jsonDecode(manifest.readAsStringSync());
        if (m is Map && m['version'] == kEasyTierVersion && m['files'] is Map) {
          expected = (m['files'] as Map).map(
            (k, v) => MapEntry<String, String>(k.toString(), v.toString()),
          );
        }
      } catch (_) {
        // 清单损坏不当成安装失败：下面仍会检查文件齐全，联网下载路径有 SHA256 兜底。
      }
    }

    for (final name in kEasyTierRequiredFiles) {
      final target = File('$versionDir${Platform.pathSeparator}$name');
      await File('$src${Platform.pathSeparator}$name').copy(target.path);
      final hash = expected?[name];
      if (hash != null) {
        final actual = await sha256File(target.path);
        if (actual.toLowerCase() != hash.toLowerCase()) {
          try {
            target.deleteSync();
          } catch (_) {}
          throw EasyTierInstallException(
            '内置组件 $name 校验失败，请重新安装本软件',
          );
        }
      }
    }
  }

  /// 优先使用安装包内置组件；没有内置时才走下载兜底。
  /// 重复调用时若已就绪直接返回。
  ///
  /// [onProgress] 报下载进度；[cancel] 返回 true 时中止。
  /// 校验失败会删除损坏文件并抛异常，绝不把不可信二进制交给进程层。
  Future<EasyTierInstallState> ensureInstalled({
    void Function(NetProgress)? onProgress,
    bool Function()? cancel,
  }) async {
    final current = inspect();
    if (current.ready) return current;

    if (hasBundled) {
      await _copyBundled();
      final after = inspect();
      if (!after.ready) {
        throw EasyTierInstallException('内置组件安装失败：${after.detail}');
      }
      return after;
    }

    final zip = File(zipPath);
    if (zip.parent.existsSync() == false) {
      zip.parent.createSync(recursive: true);
    }

    // 已存在的 zip 先校验，坏的删掉重下，避免接着用半截文件。
    if (zip.existsSync()) {
      final actual = await sha256File(zipPath);
      if (actual.toLowerCase() != kEasyTierZipSha256.toLowerCase()) {
        try {
          zip.deleteSync();
        } catch (_) {}
      }
    }

    if (!zip.existsSync()) {
      final task = NetTask([
        // FileChecker 只支持 SHA1/MD5；SHA256 由下面的 sha256File 独立校验。
        NetFile(
          kEasyTierDownloadUrls,
          zipPath,
          checker: const FileChecker(minSize: 1024 * 1024),
        ),
      ]);
      await task.run(onProgress: onProgress, cancel: cancel);
      if (task.isCancelled) throw const EasyTierCancelled();
      if (task.failed > 0) {
        throw EasyTierInstallException(
          'EasyTier 下载失败（${task.failed} 个源均失败），请检查网络后重试',
        );
      }
    }

    // 下载引擎已按 FileChecker 校验过 SHA256，这里再独立校验一次：
    // 解压前有一道完整哈希确认，是分发外部二进制的最低要求。
    final actual = await sha256File(zipPath);
    if (actual.toLowerCase() != kEasyTierZipSha256.toLowerCase()) {
      try {
        zip.deleteSync();
      } catch (_) {}
      throw EasyTierInstallException(
        'EasyTier 校验失败：SHA256 与官方不符，已删除损坏文件',
      );
    }

    await _extract(zipPath, versionDir);
    final after = inspect();
    if (!after.ready) {
      throw EasyTierInstallException('解压后仍不完整：${after.detail}');
    }
    return after;
  }

  /// 流式解压，只保留 [kEasyTierRequiredFiles]；路径穿越直接拒绝。
  Future<void> _extract(String zipPath, String outDir) async {
    final dir = Directory(outDir);
    if (!dir.existsSync()) dir.createSync(recursive: true);

    final input = InputFileStream(zipPath);
    Archive archive;
    try {
      archive = ZipDecoder(filenameEncoding: utf8).decodeStream(input);
    } finally {
      input.close();
    }

    final names = kEasyTierRequiredFiles.toSet();
    for (final entry in archive.files) {
      final base = entry.name.split(RegExp(r'[\\/]')).last;
      if (!names.contains(base) || entry.isDirectory) continue;
      // 只取白名单文件名，天然杜绝 zip slip（../ 这类路径不会匹配白名单）。
      final out = File('$outDir${Platform.pathSeparator}$base');
      final sink = out.openWrite();
      try {
        await sink.addStream(Stream<List<int>>.fromIterable([entry.content]));
      } finally {
        await sink.close();
      }
      // Windows 上解压出来的 exe 可能被标记 Zone.Identifier 导致 SmartScreen
      // 拦截；这里不做去标记（需要 Zone API），交给系统正常首次运行提示。
    }
  }
}

class EasyTierInstallException implements Exception {
  final String message;
  const EasyTierInstallException(this.message);
  @override
  String toString() => message;
}

class EasyTierCancelled implements Exception {
  const EasyTierCancelled();
  @override
  String toString() => '已取消下载 EasyTier';
}

/// 中继贡献配置：让本机在房间内同时对外提供中继服务。
///
/// 对应 easytier-core 的 `-l`（监听协议/端口）与 `--mapped-listeners`
/// （有公网 IP 时的对外端点）。EasyTier 官方 core 没有"容量/区域"参数，
/// 那属于 XPCL 自有中继池服务，这里不虚构字段。
/// 本机仍是房间成员（保留虚拟 IP），只是多开一个监听端口供他人接入。
class EasyTierRelayConfig {
  final bool enabled;

  /// 对外监听端口；1~65535。默认 11010（EasyTier 官方默认）。
  final int listenPort;

  /// 对外端点，形如 `tcp://1.2.3.4:11010`。有公网 IP 时填写，
  /// 其他节点可直接用它接入；为空时靠 UPnP/公共节点发现。
  final String publicEndpoint;

  const EasyTierRelayConfig({
    this.enabled = false,
    this.listenPort = 11010,
    this.publicEndpoint = '',
  });

  bool get isValid =>
      !enabled || (listenPort > 0 && listenPort <= 65535);

  /// 规范化对外端点：去掉首尾空白与末尾 `/`，避免拼进命令行后失效。
  String get normalizedEndpoint => publicEndpoint.trim().replaceAll(RegExp(r'/+$'), '');

  /// 生成 core 需要的额外参数。未开启时为空。
  List<String> get args {
    if (!enabled || !isValid) return const [];
    final out = <String>[
      '-l', 'tcp://:$listenPort',
      '-l', 'udp://:$listenPort',
    ];
    final ep = normalizedEndpoint;
    if (ep.isNotEmpty) out.addAll(['--mapped-listeners', ep]);
    return out;
  }
}

/// 房间码：把组网所需参数打包成一段可复制的短文本。
///
/// 格式：`ET1.<base64url(json)>`。json 含：
/// - n: network name（随机 12 字节 hex）
/// - s: network secret（随机 24 字节 hex）
/// - p: 游戏 LAN 世界端口
/// - d: 可选的 Mod 清单指纹（前 12 位 sha256）
/// - r: 可选的房主对外中继端点（好友可直连，绕开公共节点）
/// - v: 房间码版本
class RoomCode {
  final String networkName;
  final String networkSecret;
  final int gamePort;
  final String modFingerprint;
  final List<String> nodes;

  /// 房主对外开放的中继端点（`tcp://host:port`），随房间码传给好友。
  final String relayEndpoint;

  const RoomCode({
    required this.networkName,
    required this.networkSecret,
    required this.gamePort,
    this.modFingerprint = '',
    this.nodes = kEasyTierDefaultNodes,
    this.relayEndpoint = '',
  });

  /// 生成随机房间。房间码本身就是入网凭据，用安全随机数避免被猜出。
  factory RoomCode.create({
    required int gamePort,
    String modFingerprint = '',
    List<String>? nodes,
    String relayEndpoint = '',
  }) {
    final rnd = Random.secure();
    return RoomCode(
      networkName: 'mc-${_randomHex(rnd, 16)}',
      networkSecret: _randomHex(rnd, 48),
      gamePort: gamePort,
      modFingerprint: modFingerprint,
      nodes: nodes ?? kEasyTierDefaultNodes,
      relayEndpoint: relayEndpoint.trim().replaceAll(RegExp(r'/+$'), ''),
    );
  }

  static String _randomHex(Random rnd, int chars) {
    const digits = '0123456789abcdef';
    final buffer = StringBuffer();
    for (var i = 0; i < chars; i++) {
      buffer.write(digits[rnd.nextInt(16)]);
    }
    return buffer.toString();
  }

  Map<String, dynamic> toJson() => {
        'v': 1,
        'n': networkName,
        's': networkSecret,
        'p': gamePort,
        if (modFingerprint.isNotEmpty) 'd': modFingerprint,
        if (relayEndpoint.isNotEmpty) 'r': relayEndpoint,
        // 始终把节点列表写进房间码：即使本机用的是默认池，房客也可能还是
        // 旧版本、不知道后来新增的中转节点；按房主给的列表入网才能保证
        // 双方连到同一个可中转的公共节点，而不是各连各的。
        if (nodes.isNotEmpty) 'e': nodes,
      };

  /// 编码为可复制文本。base64url 去掉 `=` 便于聊天软件传输。
  String encode() {
    final body = jsonEncode(toJson());
    return 'ET1.${base64Url.encode(utf8.encode(body)).replaceAll('=', '')}';
  }

  /// 从文本解析；格式不对返回 null，不抛异常（UI 直接提示无效房间码）。
  static RoomCode? decode(String text) {
    final raw = text.trim();
    if (!raw.startsWith('ET1.')) return null;
    try {
      var payload = raw.substring(4).replaceAll(RegExp(r'\s'), '');
      // 补齐 base64url padding。
      while (payload.length % 4 != 0) {
        payload += '=';
      }
      final decoded = utf8.decode(base64Url.decode(payload));
      final m = jsonDecode(decoded);
      if (m is! Map<String, dynamic>) return null;
      final n = m['n']?.toString() ?? '';
      final s = m['s']?.toString() ?? '';
      final p = (m['p'] as num?)?.toInt() ?? 0;
      if (n.isEmpty || s.isEmpty || p <= 0 || p > 65535) return null;
      final extra = m['e'];
      List<String> nodes = kEasyTierDefaultNodes;
      if (extra is List && extra.isNotEmpty) {
        final parsed = extra.whereType<String>().toList();
        if (parsed.isNotEmpty) nodes = parsed;
      }
      return RoomCode(
        networkName: n,
        networkSecret: s,
        gamePort: p,
        modFingerprint: m['d']?.toString() ?? '',
        nodes: nodes,
        relayEndpoint: (m['r']?.toString() ?? '')
            .trim()
            .replaceAll(RegExp(r'/+$'), ''),
      );
    } catch (_) {
      return null;
    }
  }
}

/// 剥掉 EasyTier CLI 输出的 CIDR 后缀，只留裸 IP。
///
/// easytier-cli 2.6.4 的 `ipv4` / `ipv4_addr` 是 `10.126.126.2/24` 这种
/// 带掩码的格式。它只能用于显示，不能当连接目标：拼进 `host:port` 后
/// `parseHostPort` 会把 `10.126.126.2/24` 当 host，`Socket.connect` 与
/// `ScaffoldingClient` 都会因非法 IP 失败——表现就是「能看到 LAN 房间，
/// 点进去却连不上房主」。在解析源头统一剥离，避免每个下游各自处理。
String normalizeEasyTierIpv4(String raw) {
  final s = raw.trim();
  final slash = s.indexOf('/');
  return slash > 0 ? s.substring(0, slash) : s;
}

/// 节点状态（来自 easytier-cli -o json node）。
class EasyTierNodeInfo {
  final String ipv4;
  final String hostname;
  final String version;
  final int? natType;

  const EasyTierNodeInfo({
    this.ipv4 = '',
    this.hostname = '',
    this.version = '',
    this.natType,
  });

  static EasyTierNodeInfo fromJson(Map<String, dynamic> m) {
    final stun = m['stun_info'];
    int? nat;
    if (stun is Map && stun['udp_nat_type'] is num) {
      nat = (stun['udp_nat_type'] as num).toInt();
    }
    return EasyTierNodeInfo(
      ipv4: normalizeEasyTierIpv4(m['ipv4_addr']?.toString() ?? ''),
      hostname: m['hostname']?.toString() ?? '',
      version: m['version']?.toString() ?? '',
      natType: nat,
    );
  }
}

/// 对等节点状态（来自 easytier-cli -o json peer）。
class EasyTierPeerInfo {
  final String ipv4;
  final String hostname;
  final String path;
  final double latMs;
  final double lossRate;
  final String protocol;

  const EasyTierPeerInfo({
    this.ipv4 = '',
    this.hostname = '',
    this.path = '',
    this.latMs = 0,
    this.lossRate = 0,
    this.protocol = '',
  });

  /// 是否 P2P 直连：cost 字段是 p2p / Local 时算直连，relay 走中继。
  bool get isDirect => path.toLowerCase() == 'p2p' || path.toLowerCase() == 'local';

  /// 是否为自身节点。easytier-cli 的 peer 列表里会带一行 `cost=Local`
  /// 的自己（hostname 是机器名、延迟 0ms），它不是房间成员。
  bool get isSelf => path.toLowerCase() == 'local';

  /// 是否为公共服务器节点（PublicServer_* / 官方中继）。
  /// 这类节点是组网基础设施，不是加入房间的玩家。
  bool get isPublicNode =>
      hostname.startsWith('PublicServer') ||
      hostname.toLowerCase().startsWith('publicserver');

  static List<EasyTierPeerInfo> parse(String raw) {
    Object? data;
    try {
      data = jsonDecode(raw);
    } catch (_) {
      return const [];
    }
    final list = data is List
        ? data
        : (data is Map ? (data['peers'] ?? data['data']) : null);
    if (list is! List) return const [];
    // 2.6.4 CLI 把 lat_ms / loss_rate 输出成字符串（如 "0.39" / "0.0%"），
    // 老版本用数字；两种都要能吃，否则解析整个 peer 列表会抛类型错误。
    double metric(Object? value) {
      if (value is num) return value.toDouble();
      if (value is String) {
        return double.tryParse(value.replaceAll('%', '').trim()) ?? 0;
      }
      return 0;
    }

    final out = <EasyTierPeerInfo>[];
    for (final item in list) {
      if (item is! Map<String, dynamic>) continue;
      // easytier-cli 2.6.4 的 peer JSON 用 `ipv4`；旧版/部分封装用 `ipv4_addr`。
      // 只认后者会让 Scaffolding 联机中心永远发现不了。
      final ipv4 = normalizeEasyTierIpv4(
        (item['ipv4'] ?? item['ipv4_addr'])?.toString() ?? '',
      );
      out.add(EasyTierPeerInfo(
        ipv4: ipv4,
        hostname: item['hostname']?.toString() ?? '',
        path: item['cost']?.toString() ?? '',
        latMs: metric(item['lat_ms']),
        lossRate: metric(item['loss_rate']),
        protocol: item['tunnel_proto']?.toString() ?? '',
      ));
    }
    return out;
  }
}

class EasyTierProcessException implements Exception {
  final String message;
  const EasyTierProcessException(this.message);
  @override
  String toString() => message;
}

/// 驱动 easytier-core + easytier-cli 的进程控制器。
///
/// 用完必须 [stop]，否则虚拟网卡会残留。Windows 上 easytier-core 需要
/// 管理员权限创建 TUN 设备，调用方应通过 -Verb RunAs 提权启动（见
/// buildEasyTierLaunchCommand），本类只负责启动已提权的进程与读取状态。
class EasyTierController {
  /// 所有启动过 core 的控制器。应用退出时统一清理，避免提权 core 脱离父进程
  /// 残留、占用固定 RPC 端口与 TUN（下次建房连到僵尸房间、peers 全是旧数据）。
  /// 不在面板 dispose 里停：切 tab 也会 dispose 面板，那会误杀正在联机的 core。
  static final Set<EasyTierController> _active = <EasyTierController>{};

  /// 应用退出兜底：停掉所有仍在运行的 core。调用方 unawaited 即可。
  static Future<void> stopAllOnExit() async {
    for (final c in List<EasyTierController>.from(_active)) {
      try {
        await c.stop();
      } catch (_) {}
    }
  }

  EasyTierController(this.repo);

  final EasyTierBinaryRepo repo;

  /// 提权进程无法直接持有 Process 句柄，用 RPC 地址作为存活标记。
  String? _rpcPortal;

  /// 当前 core 启动时用的组网配置指纹。
  ///
  /// 只凭 [_rpcPortal] 判断「已在跑就复用」是不够的：房间码每次建房都会换
  /// networkName/secret，联机中心端口也会换 hostname。复用旧 core 的结果是
  /// 界面显示新房间，实际 core 还挂在旧网络上——房客拿新码入的是另一张网，
  /// peers 永远看不到房主，表现就是「房主建了房但谁也进不来」。启动前比对
  /// 指纹，变了先停旧 core 再按新配置起。
  String? _activeFingerprint;

  /// Start-Process -PassThru 返回的真实 PID。停止时按 PID 定点杀，
  /// 避免 `taskkill /IM easytier-core.exe` 误杀用户机器上其他 EasyTier 实例。
  int? _corePid;

  bool get isRunning => _rpcPortal != null;

  /// start() 清掉遗留 core 后写下的说明，调用方读一次后应清空。
  /// 升级 / 崩溃重启后旧进程还占着 RPC 端口，用户需要知道发生了什么。
  String? lastCleanupNotice;

  /// 命令行是否指定了给定 RPC 端口。
  ///
  /// 只认 `--rpc-portal <值>`（允许值带引号）。`-m` / instance-name 之类
  /// 都不能作为判据，否则会把用户自己装的 EasyTier 实例误认成工坊的。
  static bool commandLineUsesRpcPortal(String cmd, String rpcPortal) {
    final m = RegExp(r'--rpc-portal\s+("?)([^\s"]+)\1').firstMatch(cmd);
    if (m == null) return false;
    return m.group(2) == rpcPortal;
  }

  /// 命令行是否带工坊自己启动的 core 特征。
  ///
  /// EasyTier 默认 RPC 端口恰好也是 15888，只靠端口认进程会误杀用户自己
  /// 开的 EasyTier。工坊启动的 core 一定带以下特征之一：
  /// - network-name / hostname 用 `scaffolding-mc-` 或 `mc-workshop` 前缀；
  /// - core 可执行文件位于工坊自己的运行目录（MCWorkshop）。
  static bool isWorkshopCoreCommandLine(String cmd) {
    final lower = cmd.toLowerCase();
    return lower.contains('scaffolding-mc-') ||
        lower.contains('mc-workshop') ||
        lower.contains('mcworkshop');
  }

  /// 从 PowerShell `Get-CimInstance Win32_Process | ConvertTo-Json` 的输出里
  /// 找出占用指定 RPC 端口的 easytier-core PID。
  ///
  /// 抽成纯函数便于回归：单个进程时 ConvertTo-Json 输出对象而不是数组，
  /// 命令行里其它参数也可能含冒号数字，必须同时核对镜像名与 --rpc-portal。
  /// [requireWorkshopFeature] 为真时还要求命令行带工坊特征，防止把用户自己
  /// 开的 EasyTier（同样用 15888）当成孤儿进程杀掉。
  static int? findCorePidInProcessJson(
    String raw,
    String rpcPortal, {
    bool requireWorkshopFeature = false,
  }) {
    try {
      final decoded = jsonDecode(raw);
      final list = decoded is List ? decoded : <dynamic>[decoded];
      for (final item in list) {
        if (item is! Map) continue;
        final name = (item['Name'] as String? ?? '').toLowerCase();
        if (name != 'easytier-core.exe') continue;
        final cmd = item['CommandLine'] as String? ?? '';
        if (!commandLineUsesRpcPortal(cmd, rpcPortal)) continue;
        if (requireWorkshopFeature && !isWorkshopCoreCommandLine(cmd)) continue;
        final pid = item['ProcessId'];
        if (pid is int) return pid;
        if (pid is String) return int.tryParse(pid);
      }
    } catch (_) {}
    return null;
  }

  /// 从 `easytier-cli -o json node` 的输出判断实例是否属于工坊。
  ///
  /// 提权运行的 core 在普通权限进程里读不到 CommandLine（Win32_Process
  /// 返回空串），只能退而查 RPC 监听 PID，再用节点信息确认身份，避免误杀
  /// 用户自己开的 EasyTier。工坊 core 的 hostname 固定是 `mc-workshop` 或
  /// `scaffolding-mc-server-<port>`，网络名则以 `scaffolding-mc-` 开头。
  static bool isWorkshopNodeJson(String raw) {
    try {
      final m = jsonDecode(raw);
      if (m is! Map) return false;
      final host = (m['hostname']?.toString() ?? '').toLowerCase();
      if (host == 'mc-workshop' || host.startsWith('scaffolding-mc-server-')) {
        return true;
      }
      final config = m['config']?.toString() ?? '';
      final match = RegExp(r'network_name\s*=\s*"([^"]+)"').firstMatch(config);
      final name = (match?.group(1) ?? '').toLowerCase();
      return name.startsWith('scaffolding-mc-');
    } catch (_) {
      return false;
    }
  }

  /// 查当前机器上是否还有用同一 RPC 端口的 core 进程。
  Future<int?> findCorePid(
    String rpcPortal, {
    bool requireWorkshopFeature = true,
  }) async {
    try {
      final r = await Process.run('powershell', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        'Get-CimInstance Win32_Process -Filter "Name=\'easytier-core.exe\'" '
            '| Select-Object ProcessId,Name,CommandLine | ConvertTo-Json -Compress',
      ]);
      if (r.exitCode == 0) {
        final pid = findCorePidInProcessJson(
          r.stdout.toString(),
          rpcPortal,
          requireWorkshopFeature: requireWorkshopFeature,
        );
        if (pid != null) return pid;
      }
    } catch (_) {}
    // 兜底：core 是提权进程，普通权限下 CommandLine 可能为空，上面的命中
    // 会失败；此时按监听端口拿 PID，再用 CLI 的节点信息确认是工坊实例。
    final port = int.tryParse(rpcPortal.split(':').last);
    if (port == null) return null;
    int? owner;
    try {
      final r = await Process.run('powershell', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        'Get-NetTCPConnection -State Listen -LocalPort $port '
            '-ErrorAction SilentlyContinue '
            '| Select-Object -First 1 -ExpandProperty OwningProcess',
      ]);
      if (r.exitCode == 0) {
        owner = int.tryParse(r.stdout.toString().trim());
      }
    } catch (_) {}
    if (owner == null) return null;
    try {
      final r = await Process.run('powershell', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        "(Get-Process -Id $owner -ErrorAction SilentlyContinue).ProcessName",
      ]);
      final name = r.stdout.toString().trim().toLowerCase();
      if (name != 'easytier-core') return null;
    } catch (_) {
      return null;
    }
    if (!requireWorkshopFeature) return owner;
    try {
      final r = await Process.run(
        repo.cliPath,
        ['-p', rpcPortal, '-o', 'json', 'node'],
        runInShell: false,
      );
      if (r.exitCode == 0 && isWorkshopNodeJson(r.stdout.toString())) {
        return owner;
      }
    } catch (_) {}
    return null;
  }

  /// 定点清掉升级 / 崩溃后遗留的 core。
  ///
  /// 必须按 PID 杀：按镜像名 `taskkill /IM easytier-core.exe` 会连用户自己
  /// 装的 EasyTier 客户端一起杀掉。返回是否真的清掉了一个进程。
  Future<bool> killOrphanCore(String rpcPortal) async {
    final pid = await findCorePid(rpcPortal);
    if (pid == null) return false;
    final r = await Process.run('powershell', [
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      'Start-Process -FilePath taskkill.exe '
          "-ArgumentList @('/PID', '$pid', '/F', '/T') "
          '-Verb RunAs -Wait -WindowStyle Hidden',
    ]);
    if (r.exitCode != 0) {
      throw EasyTierProcessException(
        '清理遗留联机进程（PID $pid）失败：${r.stderr.toString().trim()}。'
        '可另开命令行执行 taskkill /F /T /PID $pid 后重试。',
      );
    }
    // taskkill 命令返回不等于端口已释放。紧接着启动新 core 仍可能撞上旧
    // 端口、被 _waitForRpc 误判成「启动成功」，所以轮询到进程真的消失为止。
    for (var i = 0; i < 10; i++) {
      if (await findCorePid(rpcPortal) == null) break;
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    if (await findCorePid(rpcPortal) != null) {
      throw EasyTierProcessException(
        '遗留联机进程（PID $pid）仍未退出，请另开命令行执行 '
        'taskkill /F /T /PID $pid 后重试。',
      );
    }
    lastCleanupNotice = '已清理上次遗留的联机进程（PID $pid），按当前房间重新组网';
    return true;
  }

  /// 生成提权启动命令。和 auto_updater 的做法一致：直接 Process.start(exe)
  /// 遇到 manifest 请求提权会报 740，必须走 PowerShell Start-Process -Verb RunAs。
  ///
  /// [room] 房间信息；[extraNodes] 用户自选节点（覆盖房间码默认节点）。
  /// [rpcPortal] 固定端口便于 cli 查询；端口被占时调用方可传入别的地址。
  /// [relay] 房主的中继贡献配置；开启后本机同时对外监听，可被其他节点接入。
  /// [hostname] EasyTier 节点名，默认 mc-workshop；开通用房时传
  /// `scaffolding-mc-server-{port}` 让 Scaffolding 客户端能发现联机中心。
  /// 注意必须用 `--hostname`：`-m` 是 `--instance-name`（同机多实例标识），
  /// 不会写进节点 hostname，房客按前缀发现联机中心会永远失败（历史 bug）。
  /// [enableBroadcastRelay] 开启 EasyTier 2.6.4 的 UDP 广播中继（仅 Windows，
  /// 需管理员权限，core 本就提权启动）——把本机物理网卡的 UDP 广播转发给
  /// 对等节点，帮助 MC 跨机发现 LAN 世界。默认关闭，与工坊的伪造广播二选一；
  /// 两者都开时工坊会探测真实广播并让位。
  static String buildEasyTierLaunchCommand({
    required String corePath,
    required RoomCode room,
    required String rpcPortal,
    List<String>? extraNodes,
    EasyTierRelayConfig? relay,
    String hostname = 'mc-workshop',
    bool enableBroadcastRelay = false,
    String? logDir,
  }) {
    final nodes = extraNodes ?? room.nodes;
    final args = <String>[
      '-d',
      '--network-name', room.networkName,
      '--network-secret', room.networkSecret,
      '--rpc-portal', rpcPortal,
      // EasyTier 2.6.4：`--hostname` 才是节点名；`-m`/`--instance-name`
      // 只是同机多实例标识，不会出现在 peer 的 hostname 字段里。
      '--hostname', hostname,
      for (final node in nodes) ...['-p', node],
      if (relay != null) ...relay.args,
      if (enableBroadcastRelay) ...['--enable-udp-broadcast-relay', 'true'],
      // core 是提权独立进程，崩溃信息拿不到 stdout/stderr。让它自己写文件
      // 日志，启动未就绪时读尾部当错误原因，而不是只显示「获取中…」。
      if (logDir != null) ...[
        '--file-log-dir', logDir,
        // 首页嵌入方案不再弹黑框，把运行日志写进文件供软件内日志面板读取。
        // info 足以覆盖组网/节点/网卡的关键过程，单文件 5 MB 自动滚动。
        '--file-log-level', 'info',
        '--file-log-size', '5',
        '--file-log-count', '1',
      ],
    ];
    final quotedExe = _psQuote(corePath);
    // 必须用数组语法 @(...)：若写成 `-ArgumentList '-d' '--network-name' ...`，
    // PowerShell 在 -Command 模式下只把第一个字符串当作 -ArgumentList 的值，
    // 其余被引号包裹的参数会被当成 Start-Process 的额外位置参数，报
    // "找不到接受实际参数 ... 的位置形式参数"，EasyTier 根本起不来。
    final quotedArgs = args.map(_psQuote).join(', ');
    // -WindowStyle Hidden 必须显式传入：easytier-core 是控制台子系统程序，
    // 提权启动时默认会弹出独立黑框。日志已通过 --file-log-dir 写入文件，
    // 由联机面板在软件内展示，不再需要外部控制台窗口。
    return "Start-Process -FilePath $quotedExe -ArgumentList @($quotedArgs) "
        "-Verb RunAs -WindowStyle Hidden -PassThru | ForEach-Object { \$_.Id }";
  }

  static String _psQuote(String s) => "'${s.replaceAll("'", "''")}'";

  /// 组网配置指纹：只有真正改变 core 启动参数的因素才纳入。
  ///
  /// 刻意**不含 gamePort**：房主每次「对局域网开放」端口都会变，嗅探到新
  /// 端口只该更新联机中心里的 gamePort，绝不能因此重启 core 把房客全踢掉。
  /// 同理不含 [RoomCode.modFingerprint]——Mod 清单一变就断线是反效果。
  ///
  /// 用 `\u0001` 而非 `|` 分隔：节点地址、中继端点里可能出现竖线，
  /// 用可见字符会让不同配置拼出同一串，指纹就失效了。
  static String easyTierConfigFingerprint({
    required RoomCode room,
    String rpcPortal = '127.0.0.1:15888',
    List<String>? extraNodes,
    EasyTierRelayConfig? relay,
    String hostname = 'mc-workshop',
    bool enableBroadcastRelay = false,
  }) {
    final nodes = (extraNodes ?? room.nodes).join('\u0001');
    final relayArgs = relay?.args.join('\u0001') ?? '';
    return [
      room.networkName,
      room.networkSecret,
      hostname,
      rpcPortal,
      nodes,
      relayArgs,
      enableBroadcastRelay ? '1' : '0',
    ].join('\u0001');
  }

  /// 是否可以复用正在跑的 core。
  ///
  /// 三个条件缺一不可：core 确实在跑、上次启动记录了指纹、指纹完全一致。
  /// 老进程或异常路径没有指纹时宁可按「不一致」处理（重启一次），
  /// 也不要赌它挂的是对的网络。
  static bool canReuseCore({
    String? runningFingerprint,
    required String nextFingerprint,
    required bool isRunning,
  }) {
    if (!isRunning) return false;
    final active = runningFingerprint;
    if (active == null || active.isEmpty) return false;
    return active == nextFingerprint;
  }

  /// 启动 core 进程。返回 RPC 端口，供状态查询使用。
  ///
  /// 提权后进程脱离当前进程树，Dart 拿不到 Process 句柄；这里返回的
  /// [rpcPortal] 是唯一的遥控入口。停止通过 [stop] 里的 taskkill 完成。
  Future<String> start({
    required RoomCode room,
    String rpcPortal = '127.0.0.1:15888',
    List<String>? extraNodes,
    EasyTierRelayConfig? relay,
    String hostname = 'mc-workshop',
    bool enableBroadcastRelay = false,
  }) async {
    final fingerprint = easyTierConfigFingerprint(
      room: room,
      rpcPortal: rpcPortal,
      extraNodes: extraNodes,
      relay: relay,
      hostname: hostname,
      enableBroadcastRelay: enableBroadcastRelay,
    );
    if (canReuseCore(
      runningFingerprint: _activeFingerprint,
      nextFingerprint: fingerprint,
      isRunning: _rpcPortal != null,
    )) {
      return _rpcPortal!;
    }
    if (_rpcPortal != null) {
      // 配置变了：旧 core 还在按旧网络名/旧 hostname 跑，必须先停。
      // stop() 失败会回滚存活标记并抛错，让界面明确报「创建房间失败」，
      // 而不是留着一个连不上的房间假装成功。
      await stop();
    }
    // _rpcPortal 只在本进程内有效：升级 / 崩溃重启后新进程看不到旧 core，
    // 但旧进程仍占着 15888。此时新起的 core 会因端口冲突立刻退出，而
    // _waitForRpc 连到旧 core 误判「启动成功」—— 界面显示新房间，hostname
    // 和网络却是旧的，房客拿新码根本进不来（实测升级后就踩了这个坑）。
    // 因此按命令行里的 --rpc-portal 定点清掉遗留进程，再起新的。
    await killOrphanCore(rpcPortal);
    // 清理后 RPC 端口必须真的空出来；否则新 core 会绑定失败退出，而下面的
    // _waitForRpc 会连到旧进程误判启动成功，界面显示新房间、实际仍挂在旧网。
    for (var i = 0; i < 5; i++) {
      if (!await _waitForRpc(
        rpcPortal,
        timeout: const Duration(milliseconds: 200),
      )) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
    if (await _waitForRpc(
      rpcPortal,
      timeout: const Duration(milliseconds: 300),
    )) {
      throw EasyTierProcessException(
        '联机端口 $rpcPortal 仍被其他程序占用，请先退出其他 EasyTier/联机实例后重试',
      );
    }
    final state = repo.inspect();
    if (!state.ready) {
      throw EasyTierProcessException('EasyTier 尚未安装：${state.detail}');
    }

    // 启动前按当前网络实测节点：可达的排前面，域名故障的降权到末尾（不删除）。
    // 房主中继端点位于 extraNodes 首位，强制保留且跳过探测——自建节点的
    // TCP 探测方式未必匹配，误降权会丢掉最优先的直连路径。
    final orderedNodes = await sortEasyTierNodesByHealth(
      extraNodes ?? room.nodes,
      pinFirst: extraNodes != null && extraNodes.isNotEmpty,
    );
    final script = buildEasyTierLaunchCommand(
      corePath: repo.corePath,
      room: room,
      rpcPortal: rpcPortal,
      extraNodes: orderedNodes,
      relay: relay,
      hostname: hostname,
      enableBroadcastRelay: enableBroadcastRelay,
      logDir: _ensureLogDir(),
    );
    final result = await Process.run('powershell', [
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      script,
    ]);
    if (result.exitCode != 0) {
      throw EasyTierProcessException(
        '启动 EasyTier 失败：${result.stderr.toString().trim()}',
      );
    }
    // Start-Process 只保证「进程创建成功」，感知不到 core 随后崩掉
    // （提权路径不稳定、杀软拦网卡、端口冲突）。不在这里确认，界面只会停在
    // 「获取中…」，15 秒后才报一句含糊的「可能被杀软拦住」。主动等 RPC，
    // 起不来就立刻带日志抛错。
    if (!await _waitForRpc(rpcPortal)) {
      _rpcPortal = rpcPortal;
      try {
        await stop();
      } catch (_) {}
      final tail = logTail();
      throw EasyTierProcessException(tail.isEmpty
          ? 'EasyTier 启动后没有响应（进程已退出）。请检查杀毒软件是否拦截'
              '虚拟网卡，或退出房间重试'
          : 'EasyTier 启动后没有响应：$tail');
    }
    // -PassThru | ForEach-Object { $_.Id } 的 stdout 就是 PID。留着供 stop()
    // 定点结束本次启动的 core，不再用 /IM 把机器上所有 EasyTier 一起杀掉。
    final stdoutLines = result.stdout.toString().trim().split('\n');
    if (stdoutLines.isNotEmpty) {
      _corePid = int.tryParse(stdoutLines.last.trim());
    }
    _rpcPortal = rpcPortal;
    _activeFingerprint = fingerprint;
    _active.add(this);
    return rpcPortal;
  }

  /// 等 core 的 RPC 端口可连。
  ///
  /// 首次启动要初始化虚拟网卡与 STUN，实测 6 秒以上才有 RPC；给 15 秒余量。
  /// 端口串解析不出来时直接放行——那是调用方传错，不该被当成启动失败。
  Future<bool> _waitForRpc(
    String portal, {
    Duration timeout = const Duration(seconds: 15),
  }) async {
    final idx = portal.lastIndexOf(':');
    if (idx <= 0) return true;
    final host = portal.substring(0, idx);
    final port = int.tryParse(portal.substring(idx + 1));
    if (port == null) return true;
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      try {
        final socket = await Socket.connect(
          host,
          port,
          timeout: const Duration(milliseconds: 500),
        );
        socket.destroy();
        return true;
      } catch (_) {
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
    }
    return false;
  }

  /// core 的日志目录。建不出来时返回 null —— 没有日志也要能联机。
  String? _ensureLogDir() {
    try {
      final dir = Directory(repo.logDir);
      if (!dir.existsSync()) dir.createSync(recursive: true);
      return dir.path;
    } catch (_) {
      return null;
    }
  }

  /// 读取 core 日志尾部，用于把「起不来的真实原因」展示给用户。
  ///
  /// core 是提权独立进程，Dart 侧拿不到 stdout/stderr；这是唯一能看到崩溃
  /// 原因（TUN 创建被拦、端口冲突、缺 DLL）的通道。
  List<String> recentLogLines({int maxLines = 80}) {
    if (maxLines <= 0) return const [];
    try {
      final dir = Directory(repo.logDir);
      if (!dir.existsSync()) return const [];
      final files = dir
          .listSync()
          .whereType<File>()
          .where((f) => f.path.toLowerCase().endsWith('.log'))
          .toList()
        ..sort((a, b) => b.statSync().modified.compareTo(a.statSync().modified));
      if (files.isEmpty) return const [];
      final f = files.first;
      final len = f.lengthSync();
      // 面板最多保留 80 行；读取末尾 32 KB 足够覆盖常规 info 日志，
      // 又不把整个滚动日志文件拉进 UI isolate。
      final windowBytes = maxLines > 24 ? 32768 : 8192;
      final from = len > windowBytes ? len - windowBytes : 0;
      final raf = f.openSync();
      try {
        raf.setPositionSync(from);
        final bytes = raf.readSync(len - from);
        var lines = const LineSplitter()
            .convert(const Utf8Decoder(allowMalformed: true).convert(bytes))
            .map((e) => e.trim())
            .where((e) => e.isNotEmpty)
            .toList();
        // 从文件中间起读时首行可能是半截，丢弃它以免显示残缺日志。
        if (from > 0 && lines.isNotEmpty) lines.removeAt(0);
        if (lines.length > maxLines) {
          lines = lines.sublist(lines.length - maxLines);
        }
        return lines;
      } finally {
        raf.closeSync();
      }
    } catch (_) {
      return const [];
    }
  }

  /// 读取 core 日志尾部，用于把「起不来的真实原因」展示给用户。
  String logTail({int maxLines = 4}) {
    final lines = recentLogLines(maxLines: maxLines);
    return lines.reversed.join(' | ');
  }

  /// 读取本机节点状态。进程没起来时返回 null。
  Future<EasyTierNodeInfo?> nodeInfo() async {    final rpc = _rpcPortal;
    if (rpc == null) return null;
    final raw = await _cli(rpc, ['node']);
    if (raw == null) return null;
    try {
      final m = jsonDecode(raw);
      if (m is! Map<String, dynamic>) return null;
      return EasyTierNodeInfo.fromJson(m);
    } catch (_) {
      return null;
    }
  }

  /// 读取对等节点列表。
  Future<List<EasyTierPeerInfo>> peers() async {
    final rpc = _rpcPortal;
    if (rpc == null) return const [];
    final raw = await _cli(rpc, ['peer']);
    if (raw == null) return const [];
    try {
      return EasyTierPeerInfo.parse(raw);
    } catch (_) {
      return const [];
    }
  }

  Future<String?> _cli(String rpc, List<String> command) async {
    final result = await Process.run(
      repo.cliPath,
      ['-p', rpc, '-o', 'json', ...command],
      runInShell: false,
    );
    if (result.exitCode != 0) return null;
    return result.stdout.toString();
  }

  /// 生成提权 taskkill 脚本：只按 PID 定点结束并带回 taskkill 退出码。
  ///
  /// 不再退回 `/IM easytier-core.exe` —— 那样会误杀用户自己打开的 EasyTier。
  static String buildKillPidScript(int pid) =>
      '\$proc = Start-Process -FilePath taskkill.exe '
      "-ArgumentList @('/PID', '$pid', '/F', '/T') "
      '-Verb RunAs -Wait -PassThru -WindowStyle Hidden; exit \$proc.ExitCode';

  Future<int> _taskkillPid(int pid) async {
    try {
      final r = await Process.run('powershell', [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        buildKillPidScript(pid),
      ]);
      return r.exitCode;
    } catch (_) {
      return -1;
    }
  }

  /// 等 RPC 端口不再接受连接（进程退出后端口释放可能有延迟）。
  Future<void> _waitPortalReleased(String portal) async {
    for (var i = 0; i < 10; i++) {
      if (!await _waitForRpc(
        portal,
        timeout: const Duration(milliseconds: 200),
      )) {
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
  }

  /// 停止组网，并把仍占着 RPC 端口的工坊遗留 core 一并清掉。
  ///
  /// 退出房间时 `_corePid` 可能丢失（老版本未记录 PID / 启动解析失败），或
  /// 记录的 PID 已被更换，只杀记录 PID 会留下提权 core 占住 15888；界面显示
  /// 已退出，下次建房却端口冲突。这里先按记录 PID 杀，再按 RPC 端口查工坊
  /// core 扫尾；仍清不掉时回滚状态并抛错，不假装退出成功。
  Future<void> stop() async {
    const fallbackPortal = '127.0.0.1:15888';
    final previousPortal = _rpcPortal;
    final portal = previousPortal ?? fallbackPortal;
    final previousPid = _corePid;
    final previousFingerprint = _activeFingerprint;
    final wasActive = previousPortal != null;
    _rpcPortal = null;
    _corePid = null;
    _activeFingerprint = null;

    var killError = '';
    final attemptedPids = <int>{};
    Future<void> killByPid(int pid) async {
      attemptedPids.add(pid);
      final code = await _taskkillPid(pid);
      if (code != 0 && code != 128) {
        killError = 'taskkill 退出码 $code';
      }
    }

    try {
      if (previousPid != null) {
        await killByPid(previousPid);
        await _waitPortalReleased(portal);
      }

      // 扫尾：本次记录的 PID 没杀掉 / 从未拿到 PID / 上次崩溃遗留的工坊 core。
      // 先按工坊特征认身份；RPC 卡死时 CLI 取不到节点信息，若本次确实处于
      // 已建房状态（启动前已确认端口空闲），退而按监听端口 + 镜像名定位。
      for (var round = 0; round < 2; round++) {
        if (!await _waitForRpc(
          portal,
          timeout: const Duration(milliseconds: 250),
        )) {
          break;
        }
        var pid = await findCorePid(portal);
        if (pid == null && wasActive) {
          pid = await findCorePid(portal, requireWorkshopFeature: false);
        }
        if (pid == null) break;
        // 已经尝试过的 PID 仍占端口（多半是取消了 UAC 授权），不再重复弹窗，
        // 直接走下面的端口占用报错让用户重试。
        if (!attemptedPids.add(pid)) break;
        await killByPid(pid);
        await _waitPortalReleased(portal);
      }

      final stillOpen = await _waitForRpc(
        portal,
        timeout: const Duration(milliseconds: 250),
      );
      if (stillOpen && wasActive) {
        throw EasyTierProcessException(
          '退出联机房间失败：联机端口 $portal 仍被 EasyTier 占用'
          '${killError.isEmpty ? '（可能取消了管理员授权）' : '（$killError）'}，'
          '请重试或手动结束占用该端口的 easytier-core.exe。',
        );
      }
      _active.remove(this);
    } catch (_) {
      // 状态回滚：清不掉就恢复存活标记，让界面明确报退出失败，而不是显示
      // 已退出、core 仍在后台占着端口。
      _rpcPortal = previousPortal;
      _corePid = previousPid;
      _activeFingerprint = previousFingerprint;
      rethrow;
    }
  }
}

