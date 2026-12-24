/// 启动器设置持久化（独立于汉化器的 config.json）。
///
/// 单独放 `launcher.json`，避免动到既有配置结构，
/// 也保证「装/卸启动器功能」不会影响词库与翻译设置。
library;

import 'dart:convert';
import 'dart:io';

import 'game_scanner.dart';
import 'instance.dart' show kIsolationAuto;
import 'java_installer.dart' show JavaFlavor;
import 'java_runtime.dart' show JavaScope;
import 'launch_plan.dart';
import 'msa_auth.dart' show MsaSession;
import 'version_meta.dart';

/// 资源索引更新策略（对齐 PCL AssetsIndexExistsBehaviour）。
const int kAssetIndexNever = 0;
const int kAssetIndexDaily = 1;
const int kAssetIndexAlways = 2;

/// 离线用户名清洗：trim → 去非法字符 → 截断到 16 字符 → 空则回退 Steve。
///
/// 输入格式化器只作用于设置页输入框，配置文件导入（launcher.json、
/// config_backup）会绕过它。在存储层统一再洗一遍，保证皮肤服务与游戏
/// 命令行用的是同一个名字，也避免非法字符进入存档路径。
String sanitizeOfflineUsername(String raw) {
  var s = raw.trim().replaceAll(RegExp(r'[\\/:*?"<>|\x00-\x1F\x7F]'), '');
  if (s.length > 16) s = s.substring(0, 16);
  return s.isEmpty ? 'Steve' : s;
}

/// 本地日期键（yyyy-MM-dd）：同一天只后台检查一次。
String assetIndexDayKey(DateTime now) =>
    '${now.year.toString().padLeft(4, '0')}-'
    '${now.month.toString().padLeft(2, '0')}-'
    '${now.day.toString().padLeft(2, '0')}';

/// 纯判断：本次是否应后台检查资源索引更新。
/// [lastChecked] 是上次检查的日期键，null / 空串表示从未检查。
bool shouldCheckAssetIndex(int policy, String? lastChecked, DateTime now) {
  if (policy == kAssetIndexNever) return false;
  if (policy == kAssetIndexAlways) return true;
  return lastChecked == null ||
      lastChecked.isEmpty ||
      lastChecked != assetIndexDayKey(now);
}

/// 单个实例的覆盖设置（不同 MC 版本对 Java / 内存要求不同）。
///
/// 字符串字段留空 = 继承全局，数值字段为 null = 继承全局；这样老配置不用迁移。
class InstanceOverride {
  String javaPath;

  /// Java 指定作用域，null = 继承全局；非 null 用 JavaScope.index 存。
  int? javaScope;
  int? maxMemoryMb;
  int? width;
  int? height;
  String jvmArgsHead;
  String jvmArgsTail;
  String gameArgs;
  String preLaunchCommand;
  bool? preLaunchWait;

  /// null = 继承全局；-1..4 为 PCL 五档隔离 + 自动态。
  int? versionIsolation;

  /// 该版本允许的 Java 大版本范围（PCL「自动选择指定版本的 Java」）。
  /// 空 = 不限制，由 MC 版本自动推荐。
  String javaVersionRange = '';

  InstanceOverride({
    this.javaPath = '',
    this.javaScope,
    this.javaVersionRange = '',
    this.maxMemoryMb,
    this.width,
    this.height,
    this.jvmArgsHead = '',
    this.jvmArgsTail = '',
    this.gameArgs = '',
    this.preLaunchCommand = '',
    this.preLaunchWait,
    this.versionIsolation,
  });

  Map<String, dynamic> toJson() => {
    'javaPath': javaPath,
    if (javaScope != null) 'javaScope': javaScope,
    if (javaVersionRange.isNotEmpty) 'javaVersionRange': javaVersionRange,
    if (maxMemoryMb != null) 'maxMemoryMb': maxMemoryMb,
    if (width != null) 'width': width,
    if (height != null) 'height': height,
    if (jvmArgsHead.isNotEmpty) 'jvmArgsHead': jvmArgsHead,
    if (jvmArgsTail.isNotEmpty) 'jvmArgsTail': jvmArgsTail,
    if (gameArgs.isNotEmpty) 'gameArgs': gameArgs,
    if (preLaunchCommand.isNotEmpty) 'preLaunchCommand': preLaunchCommand,
    if (preLaunchWait != null) 'preLaunchWait': preLaunchWait,
    if (versionIsolation != null) 'versionIsolation': versionIsolation,
  };

  factory InstanceOverride.fromJson(Map<String, dynamic> j) => InstanceOverride(
    javaPath: (j['javaPath'] as String?) ?? '',
    javaScope: (j['javaScope'] as num?)?.toInt(),
    javaVersionRange: (j['javaVersionRange'] as String?) ?? '',
    maxMemoryMb: (j['maxMemoryMb'] as num?)?.toInt(),
    width: (j['width'] as num?)?.toInt(),
    height: (j['height'] as num?)?.toInt(),
    jvmArgsHead: (j['jvmArgsHead'] as String?) ?? '',
    jvmArgsTail: (j['jvmArgsTail'] as String?) ?? '',
    gameArgs: (j['gameArgs'] as String?) ?? '',
    preLaunchCommand: (j['preLaunchCommand'] as String?) ?? '',
    preLaunchWait: j['preLaunchWait'] as bool?,
    versionIsolation: (j['versionIsolation'] as num?)?.toInt(),
  );

  bool get isEmpty =>
      javaPath.isEmpty &&
      javaScope == null &&
      javaVersionRange.isEmpty &&
      maxMemoryMb == null &&
      width == null &&
      height == null &&
      jvmArgsHead.isEmpty &&
      jvmArgsTail.isEmpty &&
      gameArgs.isEmpty &&
      preLaunchCommand.isEmpty &&
      preLaunchWait == null &&
      versionIsolation == null;
}

/// 实例覆盖设置的键：`<游戏根>|<版本 id>`（路径分隔符统一成 `/`）。
///
/// 1.7.38 及以前用纯 `versionId` 作键，于是两个不同游戏根下的同名版本
/// （几乎每个整合包都有 `1.20.1-forge`）会共享同一份内存 / Java / 启动前
/// 命令设置——改 A 包的内存，B 包跟着变。1.7.39 起按根隔离。
///
/// `root` 为空时退回纯 id：兼容拿不到根的老调用点，也兼容旧配置里的
/// 历史键。Windows 路径不允许 `|`，所以用它分隔不会与真实路径冲突。
String overrideKey(String root, String versionId) {
  final r = root.trim().replaceAll('\\', '/');
  if (r.isEmpty) return versionId;
  return '$r|$versionId';
}

/// 老配置里「纯 versionId」的 override 键按游戏库记录迁到 `root|id`。
///
/// 找不到归属记录的先原样留着，等 `pruneDanglingOverrides` 判定，不在这里
/// 凭猜测丢用户的内存 / Java 设置；同一个新键已存在时也不覆盖它。
void _migrateLegacyOverrides(LauncherStore store) {
  if (store.overrides.isEmpty) return;
  final migrated = <String, InstanceOverride>{};
  for (final e in store.overrides.entries) {
    final k = e.key;
    if (k.contains('|')) {
      migrated[k] = e.value;
      continue;
    }
    GameScanEntry? owner;
    for (final g in store.gameLibrary) {
      if (g.id == k) {
        owner = g;
        break;
      }
    }
    if (owner == null) {
      migrated[k] = e.value;
      continue;
    }
    migrated.putIfAbsent(overrideKey(owner.root, owner.id), () => e.value);
  }
  store.overrides = migrated;
}

class LauncherStore {
  final String path;
  String minecraftDir = '';

  /// 是否已把游戏根切到 PCL 式 `<安装目录>/.minecraft`（一次性迁移标记）。
  /// 老配置没有该键 → 首次启动切过去；之后玩家自己改的目录不再被覆盖。
  bool mcRootMigrated = false;

  /// 是否已把旧布局的 `<安装目录>/versions` 搬进 `.minecraft/versions`。
  /// 与 [mcRootMigrated] 独立：上一版可能已切过游戏根、但版本还留在原地。
  bool legacyVersionsMerged = false;

  /// 是否已把旧布局的 `<安装目录>/installed` 搬进统一游戏根。
  /// 与 [legacyVersionsMerged] 分开：装过只搬 versions 那版的用户再来升级时
  /// 前者已是 true，不能再靠它决定整合包要不要搬。
  bool legacyInstalledMerged = false;

  /// 是否已把 1.7.3～1.7.6 的 `<.minecraft>/installed` 并进 `<.minecraft>/versions`。
  /// 1.7.7 起整合包与版本共用一个游戏根；这一步搬运必须在装新版包之前完成，
  /// 用独立标记避免和上面那个标记互相顶掉。
  bool legacyInstalledToVersionsMerged = false;

  /// 原版游戏下载/安装目标（游戏根）：空 = 软件安装目录，版本落在
  /// `<安装目录>/versions`。与 [minecraftDir] 分开——游戏中心可能指向
  /// PCL 的某个整合包实例，原版下载仍按自己的便携目录走，不被带偏。
  String vanillaInstallDir = '';
  String selectedVersion = '';

  /// 当前选中实例所属的游戏根（自包含整合包的条目是包根，不是外层
  /// `.minecraft`）。只靠 [selectedVersion] 认不出「同名版本分属不同包根」，
  /// 版本管理的高亮与右键「当前版本」也会和外层根算出的 key 对不上。
  /// 空 = 老配置，首次刷新时按扫描结果回填。
  String selectedRoot = '';
  String username = 'Steve';

  /// 账号类型：offline（离线用户名）/ msa（微软正版）。
  String accountType = kAccountOffline;

  /// 旧版「外置登录」认证源。外置登录已下线，此字段只用于读取旧配置时
  /// 判断并降级为离线账号，不再写入也不再被启动流程使用。
  String authServer = '';

  /// 用户自填的微软应用 ID（Azure 应用注册的客户端 ID）。
  ///
  /// 优先级高于构建期 `--dart-define=MSA_CLIENT_ID`：发布版没内置 ID 时，
  /// 用户自己填一次即可用正版登录，换 ID 也不用等新版本。非敏感信息，可落盘。
  String msaClientId = '';

  /// 离线角色性别：male = Steve/classic 皮肤，female = Alex/slim 皮肤。
  /// 默认男，与老配置兼容（老 launcher.json 没有此键）。
  String characterGender = 'male';
  String javaPath = ''; // 全局 Java（留空 = 自动挑选）
  /// Java 指定作用域（三态 + 自动），默认自动。
  int javaScope = JavaScope.auto.index;

  /// 全局 Java 优先级列表（java.exe 路径按偏好排序）。
  /// 自动选择时按此顺序挑第一个兼容的 Java；空 = 用默认策略。
  List<String> javaPriority = <String>[];

  /// 自动下载 Java 时的发行版偏好（老配置默认 Temurin JDK）。
  JavaFlavor javaFlavor = const JavaFlavor();
  int maxMemoryMb = 4096;
  int minMemoryMb = 512;

  /// JVM 参数头：插在版本 json 自带 JVM 参数之前（PCL 同款语义）。
  String jvmArgsHead = '';

  /// JVM 参数尾：插在版本 json 自带 JVM 参数之后。
  /// 老配置只有 `jvmArgs`，加载时迁移到这里；保存时两个键都写，保持兼容。
  String jvmArgsTail = '';

  /// 兼容旧代码读取的别名：始终等于 [jvmArgsTail]。
  String get jvmArgs => jvmArgsTail;
  set jvmArgs(String v) => jvmArgsTail = v;

  String gameArgs = '';

  /// 启动游戏前执行的命令（Windows cmd /c），留空不执行。
  String preLaunchCommand = '';
  bool preLaunchWait = false;
  int width = 1280;
  int height = 720;
  bool fullscreen = false;

  /// 资源索引更新策略（PCL AssetsIndexExistsBehaviour 三态）：
  /// 0 = 只在缺失时下载；1 = 后台每天最多更新一次（默认）；2 = 每次启动检查更新。
  int assetIndexPolicy = kAssetIndexDaily;

  /// 每个版本最后一次检查资源索引更新的本地日期（yyyy-MM-dd）。
  Map<String, String> assetIndexCheckedAt = {};

  /// 版本隔离（PCL 五档 + 自动态），默认自动：沿用版本目录是否已有 mods。
  int versionIsolation = kIsolationAuto;

  /// 下载源：bmclapi（国内镜像，默认）/ official（Mojang 官方）
  String downloadMirror = 'bmclapi';

  /// 全局下载限速（KB/s），0 = 不限速。启动时同步到 DownloadLimiter。
  int downloadSpeedLimitKbps = 0;

  /// 启动游戏后把汉化器最小化，省得抢焦点
  bool minimizeOnLaunch = true;

  /// 关闭游戏后自动刷新实例状态
  bool autoRefresh = true;

  /// 一次性联机地址：只在本次启动生效，不写进 launcher.json。
  /// 由「联机」页签的一键加入设置，_launch 消费后清空。
  String pendingJoinAddress = '';

  /// 一次性 LAN 发现联机标志：为 true 时不走 quickPlay 直连（写死
  /// ServerData.Type.OTHER，正版验证失败必断开），改为启动到主菜单让用户
  /// 从 LAN 发现列表点击加入（Type.LAN，验证失败只 warn 继续）。
  bool pendingJoinViaLan = false;

  /// LAN 联机目标地址，仅用于日志/提示，不参与启动参数。
  String pendingLanAddress = '';
  Map<String, InstanceOverride> overrides = {};

  /// 版本管理界面扫描到的游戏库（每个版本一行）。
  /// 「移除」只从本列表删除，不触碰磁盘文件；可重新扫描找回。
  List<GameScanEntry> gameLibrary = [];

  /// 上次扫描的目录指纹与对应结果：指纹一致时直接复用，免去重扫。
  /// key 是扫描起点路径（小写归一），value 里的 signature 来自 gameScanSignature。
  String lastScanPath = '';
  String lastScanSignature = '';
  List<GameScanEntry> lastScanEntries = [];

  LauncherStore(this.path);

  factory LauncherStore.load(String dataDir) {
    final sep = Platform.pathSeparator;
    final store = LauncherStore('$dataDir${sep}launcher.json');
    try {
      final f = File(store.path);
      if (f.existsSync()) {
        final j = Map<String, dynamic>.from(
          jsonDecode(f.readAsStringSync()) as Map,
        );
        store.minecraftDir = (j['minecraftDir'] as String?) ?? '';
        store.mcRootMigrated = (j['mcRootMigrated'] as bool?) ?? false;
        store.legacyVersionsMerged =
            (j['legacyVersionsMerged'] as bool?) ?? false;
        store.legacyInstalledMerged =
            (j['legacyInstalledMerged'] as bool?) ?? false;
        store.legacyInstalledToVersionsMerged =
            (j['legacyInstalledToVersionsMerged'] as bool?) ?? false;
        store.vanillaInstallDir = (j['vanillaInstallDir'] as String?) ?? '';
        store.selectedVersion = (j['selectedVersion'] as String?) ?? '';
        store.selectedRoot = (j['selectedRoot'] as String?) ?? '';
        store.username = sanitizeOfflineUsername(
          (j['username'] as String?) ?? 'Steve',
        );
        final savedType = (j['accountType'] as String?) ?? kAccountOffline;
        // 旧配置里的 yggdrasil 已随外置登录下线：降级为离线，避免把
        // 失效的第三方 token 带进启动参数。
        store.accountType = savedType == kAccountMicrosoft
            ? kAccountMicrosoft
            : kAccountOffline;
        store.authServer = (j['authServer'] as String?) ?? '';
        store.msaClientId = (j['msaClientId'] as String?) ?? '';
        store.characterGender = (j['characterGender'] as String?) ?? 'male';
        store.javaPath = (j['javaPath'] as String?) ?? '';
        store.javaScope =
            (j['javaScope'] as num?)?.toInt() ?? JavaScope.auto.index;
        final jp = j['javaPriority'];
        if (jp is List) {
          store.javaPriority = jp
              .map((e) => '$e')
              .where((e) => e.isNotEmpty)
              .toList();
        }
        final jf = j['javaFlavor'];
        if (jf is Map) {
          store.javaFlavor = JavaFlavor.fromJson(Map<String, dynamic>.from(jf));
        }
        // 损坏或被手改过的配置不能生成 -Xmx0M / -Xmx-1M 这种非法参数。
        store.maxMemoryMb = ((j['maxMemoryMb'] as num?)?.toInt() ?? 4096).clamp(
          512,
          65536,
        );
        store.minMemoryMb = ((j['minMemoryMb'] as num?)?.toInt() ?? 512).clamp(
          256,
          65536,
        );
        store.jvmArgsHead = (j['jvmArgsHead'] as String?) ?? '';
        store.jvmArgsTail =
            (j['jvmArgsTail'] as String?) ?? (j['jvmArgs'] as String?) ?? '';
        store.gameArgs = (j['gameArgs'] as String?) ?? '';
        store.preLaunchCommand = (j['preLaunchCommand'] as String?) ?? '';
        store.preLaunchWait = (j['preLaunchWait'] as bool?) ?? false;
        store.width = (j['width'] as num?)?.toInt() ?? 1280;
        store.height = (j['height'] as num?)?.toInt() ?? 720;
        store.fullscreen = (j['fullscreen'] as bool?) ?? false;
        store.versionIsolation =
            (j['versionIsolation'] as num?)?.toInt() ?? kIsolationAuto;
        store.assetIndexPolicy =
            (j['assetIndexPolicy'] as num?)?.toInt() ?? kAssetIndexDaily;
        final checked = j['assetIndexCheckedAt'];
        if (checked is Map) {
          for (final e in checked.entries) {
            store.assetIndexCheckedAt['${e.key}'] = '${e.value}';
          }
        }
        store.downloadMirror = (j['downloadMirror'] as String?) ?? 'bmclapi';
        store.downloadSpeedLimitKbps =
            (j['downloadSpeedLimitKbps'] as num?)?.toInt() ?? 0;
        store.minimizeOnLaunch = (j['minimizeOnLaunch'] as bool?) ?? true;
        store.autoRefresh = (j['autoRefresh'] as bool?) ?? true;
        final o = j['overrides'];
        if (o is Map) {
          for (final e in o.entries) {
            if (e.value is Map) {
              store.overrides['${e.key}'] = InstanceOverride.fromJson(
                Map<String, dynamic>.from(e.value as Map),
              );
            }
          }
        }
        // 游戏库（新字段）：老 launcher.json 没有此键时保持为空。
        final lib = j['gameLibrary'];
        if (lib is List) {
          for (final e in lib) {
            if (e is Map) {
              store.gameLibrary.add(
                GameScanEntry.fromJson(Map<String, dynamic>.from(e)),
              );
            }
          }
        }
        // 1.7.39：把历史「纯 versionId」的 override 键迁到 `root|id`。
        // 找不到归属记录的先原样留着，等 pruneDanglingOverrides 判定，
        // 不在这里凭猜测丢用户的内存 / Java 设置。
        _migrateLegacyOverrides(store);
        // 扫描缓存（新字段）：老配置缺键时留空，退化为全量重扫。
        store.lastScanPath = (j['lastScanPath'] as String?) ?? '';
        store.lastScanSignature = (j['lastScanSignature'] as String?) ?? '';
        final cached = j['lastScanEntries'];
        if (cached is List) {
          for (final e in cached) {
            if (e is Map) {
              store.lastScanEntries.add(
                GameScanEntry.fromJson(Map<String, dynamic>.from(e)),
              );
            }
          }
        }
      }
    } catch (_) {}
    return store;
  }

  /// 从本实例对应的 launcher.json 重新读取，返回一个全新的 Store。
  ///
  /// 跨页面/跨流程写入后用它同步，避免调用方误把 [path]（完整文件路径）
  /// 当成数据目录传给 [LauncherStore.load]，那样会读到 `<path>/launcher.json`
  /// 这个不存在的路径，得到一个空 Store，表现为「版本管理列表突然清空」。
  LauncherStore reload() => LauncherStore.load(File(path).parent.path);

  void save() {
    try {
      File(path).parent.createSync(recursive: true);
      File(path).writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert({
          'minecraftDir': minecraftDir,
          'mcRootMigrated': mcRootMigrated,
          'legacyVersionsMerged': legacyVersionsMerged,
          'legacyInstalledMerged': legacyInstalledMerged,
          'legacyInstalledToVersionsMerged': legacyInstalledToVersionsMerged,
          'vanillaInstallDir': vanillaInstallDir,
          'selectedVersion': selectedVersion,
          'selectedRoot': selectedRoot,
          'username': username,
          'accountType': accountType,
          'msaClientId': msaClientId,
          'characterGender': characterGender,
          'javaPath': javaPath,
          'javaScope': javaScope,
          'javaPriority': javaPriority,
          'javaFlavor': javaFlavor.toJson(),
          'maxMemoryMb': maxMemoryMb,
          'minMemoryMb': minMemoryMb,
          'jvmArgs': jvmArgsTail,
          'jvmArgsHead': jvmArgsHead,
          'jvmArgsTail': jvmArgsTail,
          'gameArgs': gameArgs,
          'preLaunchCommand': preLaunchCommand,
          'preLaunchWait': preLaunchWait,
          'width': width,
          'height': height,
          'fullscreen': fullscreen,
          'versionIsolation': versionIsolation,
          'assetIndexPolicy': assetIndexPolicy,
          'assetIndexCheckedAt': assetIndexCheckedAt,
          'downloadMirror': downloadMirror,
          'downloadSpeedLimitKbps': downloadSpeedLimitKbps,
          'minimizeOnLaunch': minimizeOnLaunch,
          'autoRefresh': autoRefresh,
          'overrides': {
            for (final e in overrides.entries) e.key: e.value.toJson(),
          },
          'gameLibrary': [for (final e in gameLibrary) e.toJson()],
          'lastScanPath': lastScanPath,
          'lastScanSignature': lastScanSignature,
          'lastScanEntries': [for (final e in lastScanEntries) e.toJson()],
        }),
      );
    } catch (_) {}
  }

  InstanceOverride? _lookupOverride(String root, String versionId) {
    final exact = overrides[overrideKey(root, versionId)];
    if (exact != null) return exact;
    if (root.trim().isNotEmpty) return null;
    // 老调用点没带根：同 id 的设置只有一份时才用它；多个根各有一份时
    // 宁可回退全局，也不能猜错、把 A 包的内存设置套到 B 包上。
    final matches = overrides.entries
        .where((e) => e.key.endsWith('|$versionId'))
        .toList();
    return matches.length == 1 ? matches.single.value : null;
  }

  InstanceOverride _ensureOverride(String root, String versionId) {
    final k = overrideKey(root, versionId);
    if (root.trim().isNotEmpty) {
      // 老配置里的纯 id 键：第一次写入时迁到带根的键，避免留两份。
      final legacy = overrides.remove(versionId);
      if (legacy != null) return overrides.putIfAbsent(k, () => legacy);
      // 带根时绝不模糊匹配别的根——那正是「改 A 包内存、B 包跟着变」的成因。
      return overrides.putIfAbsent(k, InstanceOverride.new);
    }
    // 没带根的老调用点：精确键即历史纯 id 键；不存在时，同 id 的设置
    // 只有一份才改它，多份时新建纯 id 键（由上层显式传根来区分）。
    final legacy = overrides[k];
    if (legacy != null) return legacy;
    final matches = overrides.keys
        .where((x) => x.endsWith('|$versionId'))
        .toList();
    if (matches.length == 1) return overrides[matches.single]!;
    return overrides.putIfAbsent(k, InstanceOverride.new);
  }

  InstanceOverride overrideFor(String versionId, {String root = ''}) =>
      _ensureOverride(root, versionId);

  InstanceOverride? peekOverride(String versionId, {String root = ''}) =>
      _lookupOverride(root, versionId);

  /// 版本库里是否还有别的记录在用同一个覆盖键。
  ///
  /// 传了 [root] 时按 `root|id` 精确判断；不传（老调用点 / 单测）退回按
  /// versionId 的旧口径。历史 bug：不同游戏根下有同名版本，删 A 的记录却
  /// 把 override 也清掉，会顺手删掉 B 的设置。
  bool versionIdInUse(
    String versionId, {
    String root = '',
    String? excludingKey,
  }) {
    final id = versionId.trim();
    if (id.isEmpty) return false;
    final scoped = root.trim().isNotEmpty;
    final k = overrideKey(root, id);
    return gameLibrary.any(
      (e) =>
          e.key != excludingKey &&
          (scoped ? overrideKey(e.root, e.id) == k : e.id == id),
    );
  }

  /// 删掉一条版本库记录后，连带清理它的实例覆盖设置，返回是否真的删了。
  ///
  /// 只清「已经没有别的记录再用」的键；同名 id 仍有别的根在用时一律保留——
  /// 宁可留一条脏数据，也不能动别人的设置。
  bool dropOverrideIfUnused(
    String versionId, {
    String root = '',
    String? excludingKey,
  }) {
    if (versionIdInUse(versionId, root: root, excludingKey: excludingKey)) {
      return false;
    }
    var dropped = overrides.remove(overrideKey(root, versionId)) != null;
    // 老配置的纯 id 键也一起清，但只在旧口径下确实没人再用时才动。
    if (root.trim().isNotEmpty &&
        !versionIdInUse(versionId, excludingKey: excludingKey)) {
      dropped = overrides.remove(versionId) != null || dropped;
    }
    return dropped;
  }

  /// 清理「谁都不认领」的实例覆盖（历史脏数据），返回被删的键列表。
  ///
  /// 以前删记录不清 override，配置里会攒下一批对应版本早已不存在的条目。
  /// 只删同时满足两条的：版本库里没有这条记录，且它声明的游戏根下也没有
  /// `versions/<id>/<id>.json`。
  ///
  /// 当前游戏根不存在（U 盘没插、网络盘掉线）时只跳过「回落到当前根」的
  /// 那些键，带明确根且该根可达的仍可判定——不会把整盘设置清空。
  List<String> pruneDanglingOverrides() {
    if (overrides.isEmpty) return const [];
    final globalRoot = minecraftDir.trim();
    final globalRootAlive =
        globalRoot.isNotEmpty && Directory(globalRoot).existsSync();
    final sep = Platform.pathSeparator;
    final dropped = <String>[];
    overrides.removeWhere((key, _) {
      // 库里还有记录认领它（新键或历史纯 id 键都算），一律保留。
      if (gameLibrary.any(
        (e) => overrideKey(e.root, e.id) == key || e.id == key,
      )) {
        return false;
      }
      final i = key.lastIndexOf('|');
      final root = i > 0 ? key.substring(0, i) : '';
      final id = i > 0 ? key.substring(i + 1) : key;
      // 没有明确根的老键：当前根不可达时无法判定，跳过以免误删。
      if (root.isEmpty && !globalRootAlive) return false;
      final probeRoot = root.isNotEmpty ? root : globalRoot;
      if (!Directory(probeRoot).existsSync()) return false;
      if (File('$probeRoot${sep}versions$sep$id$sep$id.json').existsSync()) {
        return false;
      }
      dropped.add(key);
      return true;
    });
    return dropped;
  }

  /// 合并全局设置与实例覆盖，产出真正用于启动的参数。
  LaunchSettings toSettings(
    String versionId,
    String resolvedJava, {
    String gameDirectory = '',

    /// 该实例真正所属的游戏根（`libraries`/`assets`/`versions` 的父目录）。
    ///
    /// 标准实例 = 全局 [minecraftDir]；自包含整合包的实例在包根，
    /// 传空则回落到全局设置。
    String rootDir = '',
    int javaMajor = 0,
    String nativesTag = '',
    String skinJarPath = '',
    String skinApiRoot = '',
    String launcherVersion = '',
    MsaSession? msaSession,
  }) {
    final o = _lookupOverride(rootDir, versionId);
    // 正版账号：只在会话完整时把它带进启动参数，否则按离线启动（不静默
    // 用半截 token 去登录，那样游戏只会报 Invalid session）。
    final useMsa =
        accountType == kAccountMicrosoft &&
        msaSession != null &&
        msaSession.isValid;
    return LaunchSettings(
      minecraftDir: rootDir.trim().isNotEmpty ? rootDir.trim() : minecraftDir,
      versionId: versionId,
      javaMajor: javaMajor,
      nativesTag: nativesTag,
      launcherVersion: launcherVersion,
      // 正版账号的皮肤由 Mojang 官方下发，不需要任何 agent；这里只在离线
      // 分支才可能拿到 jar 路径。
      skinJarPath: useMsa ? '' : skinJarPath,
      skinApiRoot: useMsa ? '' : skinApiRoot,
      username: sanitizeOfflineUsername(username),
      accountType: useMsa ? kAccountMicrosoft : kAccountOffline,
      authUuid: useMsa ? msaSession.uuid : '',
      authAccessToken: useMsa ? msaSession.accessToken : '',
      authPlayerName: useMsa ? msaSession.name : '',
      authXuid: useMsa ? msaSession.xuid : '',
      // Java 覆盖在 LauncherTab._resolveJava 里已校验过文件存在，这里直接用解析结果。
      javaPath: resolvedJava,
      maxMemoryMb: o?.maxMemoryMb ?? maxMemoryMb,
      minMemoryMb: minMemoryMb,
      jvmArgsHead: _inherit(o?.jvmArgsHead, jvmArgsHead),
      jvmArgs: _inherit(o?.jvmArgsTail, jvmArgsTail),
      gameArgs: _inherit(o?.gameArgs, gameArgs),
      width: o?.width ?? width,
      height: o?.height ?? height,
      fullscreen: fullscreen,
      gameDirectory: gameDirectory,
      os: OsContext.windows,
      joinAddress: pendingJoinAddress,
      // LAN 发现模式必须让启动计划知道：它是「联机」，不能在房客端注入
      // authlib-injector，否则假签名会被原版 LAN 服务端拒绝。
      joinViaLan: pendingJoinViaLan,
    );
  }

  static List<String> _inherit(String? override, String global) {
    final v = (override != null && override.trim().isNotEmpty)
        ? override
        : global;
    return v.trim().isEmpty ? const [] : [v];
  }

  String preLaunchCommandFor(String versionId, {String root = ''}) {
    final v = _lookupOverride(root, versionId)?.preLaunchCommand ?? '';
    return v.trim().isNotEmpty ? v : preLaunchCommand;
  }

  bool preLaunchWaitFor(String versionId, {String root = ''}) =>
      _lookupOverride(root, versionId)?.preLaunchWait ?? preLaunchWait;

  /// 当前实例最终生效的隔离模式（版本级覆盖全局）。
  int isolationFor(String versionId, {String root = ''}) =>
      _lookupOverride(root, versionId)?.versionIsolation ?? versionIsolation;

  /// 当前实例最终生效的 Java 作用域（版本级覆盖全局）。
  JavaScope javaScopeFor(String versionId, {String root = ''}) =>
      JavaScope.fromIndex(
        _lookupOverride(root, versionId)?.javaScope ?? javaScope,
      );

  /// 当前实例最终生效的 Java 路径（版本级覆盖全局，空 = 自动）。
  String javaPathFor(String versionId, {String root = ''}) {
    final o = _lookupOverride(root, versionId);
    if (o != null && o.javaPath.trim().isNotEmpty) return o.javaPath;
    return javaPath;
  }
}
