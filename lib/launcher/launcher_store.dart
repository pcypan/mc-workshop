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
import 'version_meta.dart';
import 'yggdrasil_auth.dart' show YggdrasilSession;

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
bool shouldCheckAssetIndex(
  int policy,
  String? lastChecked,
  DateTime now,
) {
  if (policy == kAssetIndexNever) return false;
  if (policy == kAssetIndexAlways) return true;
  return lastChecked == null || lastChecked.isEmpty || lastChecked != assetIndexDayKey(now);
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
  String username = 'Steve';
  /// 账号类型：offline（离线用户名）/ yggdrasil（外置登录）。
  String accountType = kAccountOffline;
  /// 外置登录认证源 apiRoot（如 https://littleskin.cn/api/yggdrasil）。
  /// 非敏感信息，可落盘；accessToken 存系统凭据库，不写进 launcher.json。
  String authServer = '';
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
        store.username = sanitizeOfflineUsername((j['username'] as String?) ?? 'Steve');
        final savedType = (j['accountType'] as String?) ?? kAccountOffline;
        store.accountType =
            savedType == kAccountYggdrasil ? kAccountYggdrasil : kAccountOffline;
        store.authServer = (j['authServer'] as String?) ?? '';
        store.characterGender =
            (j['characterGender'] as String?) ?? 'male';
        store.javaPath = (j['javaPath'] as String?) ?? '';
        store.javaScope =
            (j['javaScope'] as num?)?.toInt() ?? JavaScope.auto.index;
        final jp = j['javaPriority'];
        if (jp is List) {
          store.javaPriority = jp.map((e) => '$e').where((e) => e.isNotEmpty).toList();
        }
        final jf = j['javaFlavor'];
        if (jf is Map) store.javaFlavor = JavaFlavor.fromJson(Map<String, dynamic>.from(jf));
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
          'username': username,
          'accountType': accountType,
          'authServer': authServer,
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

  InstanceOverride overrideFor(String versionId) =>
      overrides.putIfAbsent(versionId, InstanceOverride.new);

  InstanceOverride? peekOverride(String versionId) => overrides[versionId];

  /// 合并全局设置与实例覆盖，产出真正用于启动的参数。
  LaunchSettings toSettings(
    String versionId,
    String resolvedJava, {
    String gameDirectory = '',
    int javaMajor = 0,
    String nativesTag = '',
    String skinJarPath = '',
    String skinApiRoot = '',
    String launcherVersion = '',
    YggdrasilSession? externalSession,
  }) {
    final o = overrides[versionId];
    // 外置登录：agent 必须指向第三方认证源，而不是本机临时服务。
    final useExternal = accountType == kAccountYggdrasil &&
        externalSession != null &&
        externalSession.isValid;
    return LaunchSettings(
      minecraftDir: minecraftDir,
      versionId: versionId,
      javaMajor: javaMajor,
      nativesTag: nativesTag,
      launcherVersion: launcherVersion,
      skinJarPath: skinJarPath,
      skinApiRoot: useExternal ? externalSession.apiRoot : skinApiRoot,
      username: sanitizeOfflineUsername(username),
      accountType: useExternal ? kAccountYggdrasil : kAccountOffline,
      authUuid: useExternal ? externalSession.uuid : '',
      authAccessToken: useExternal ? externalSession.accessToken : '',
      authPlayerName: useExternal ? externalSession.name : '',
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
    );
  }

  static List<String> _inherit(String? override, String global) {
    final v = (override != null && override.trim().isNotEmpty) ? override : global;
    return v.trim().isEmpty ? const [] : [v];
  }

  String preLaunchCommandFor(String versionId) {
    final v = overrides[versionId]?.preLaunchCommand ?? '';
    return v.trim().isNotEmpty ? v : preLaunchCommand;
  }

  bool preLaunchWaitFor(String versionId) =>
      overrides[versionId]?.preLaunchWait ?? preLaunchWait;

  /// 当前实例最终生效的隔离模式（版本级覆盖全局）。
  int isolationFor(String versionId) =>
      overrides[versionId]?.versionIsolation ?? versionIsolation;

  /// 当前实例最终生效的 Java 作用域（版本级覆盖全局）。
  JavaScope javaScopeFor(String versionId) =>
      JavaScope.fromIndex(overrides[versionId]?.javaScope ?? javaScope);

  /// 当前实例最终生效的 Java 路径（版本级覆盖全局，空 = 自动）。
  String javaPathFor(String versionId) {
    final o = overrides[versionId];
    if (o != null && o.javaPath.trim().isNotEmpty) return o.javaPath;
    return javaPath;
  }
}
