/// 启动计划构建：把 version json + 用户设置翻译成一条完整的 java 命令行。
///
/// 这是整个启动器的核心，纯 Dart、可单测（不真正启动进程）。
/// 覆盖：
/// - 库规则过滤（os / features）、classpath 组装、natives 收集
/// - 现代 `arguments` 与旧版 `minecraftArguments` 两种参数格式
/// - 离线账号占位符替换（UUID 由 `OfflinePlayer:<name>` 的 MD5 生成）
/// - 启动前体检：缺哪个 jar / 缺资源索引，逐条列出来而不是直接崩
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';

import 'java_runtime.dart' show recommendedJavaMajor;
import 'multiplayer.dart' show joinGameArgs, supportsQuickPlay;
import 'version_meta.dart';

/// 启动器品牌标识：会写进版本 json 的占位符与 `-Dminecraft.launcher.*`，
/// 最终出现在游戏内 F3 调试屏、崩溃报告和服务器插件记录里。
/// 用 ASCII 缩写做 brand（各平台日志都安全），中文全名给 launcher_name。
const String kLauncherBrand = 'MCWorkshop';
const String kLauncherDisplayName = 'MC汉化启动器';

/// 未显式传入版本时的兜底（正常路径由 [LaunchSettings.launcherVersion] 提供真实值）。
const String kLauncherVersionFallback = '1.0.0';

/// 版本 json 的库规则过滤条件。启动计划与「补全文件」必须共用这一份，
/// 否则带 feature 规则的库会出现「体检说缺、补全清单却不补」的死循环。
///
/// 这里刻意把所有 feature 都按「启用」处理：补全宁可多下一个用不到的库，
/// 也不能漏掉启动真正需要的库（漏补会让用户点完补全后仍提示缺文件）。
/// 启动侧则必须按真实设置传值——quickPlay 相关 feature 误开会往命令行
/// 塞空的 `--quickPlayPath`，游戏直接退出。
const Map<String, bool> kLaunchFeaturesForRepair = {
  'is_demo_user': true,
  'has_custom_resolution': true,
  'has_quick_plays_support': true,
  'is_quick_play_singleplayer': true,
  'is_quick_play_multiplayer': true,
  'is_quick_play_realms': true,
};

Map<String, bool> launchFeaturesForRepair() => kLaunchFeaturesForRepair;

/// 按真实启动设置生成 feature 集合（供 [buildLaunchPlan] 使用）。
Map<String, bool> launchFeaturesForStart(LaunchSettings s, String gameVersion) {
  final quickPlayOk = supportsQuickPlay(gameVersion);
  final joining = s.joinAddress.trim().isNotEmpty;
  return {
    'is_demo_user': s.demo,
    'has_custom_resolution': s.width > 0 && s.height > 0,
    // MC 26.x 的 --quickPlayPath 挂在这个 feature 上。单人启动时误开会让
    // quickPlayPath 展开成空串 → 孤儿参数 → joptsimple 报错退出。
    'has_quick_plays_support': joining && quickPlayOk,
    'is_quick_play_singleplayer': false,
    'is_quick_play_multiplayer': joining && quickPlayOk,
    'is_quick_play_realms': false,
  };
}

/// 账号类型：离线用户名。
const String kAccountOffline = 'offline';

/// 账号类型：微软正版登录（OAuth → XBL → XSTS → Minecraft Services）。
///
/// 正版账号的 session 校验、皮肤、披风全部由 Mojang 官方下发，
/// **绝不能**注入 authlib-injector —— 注入会把 session service 劫持到
/// 第三方源，正版 token 反而通不过，皮肤也会退回默认。
const String kAccountMicrosoft = 'msa';

/// 用户可调的启动设置（持久化在 launcher.json 里）。
class LaunchSettings {
  final String minecraftDir;
  final String versionId;
  final String username;
  /// 账号类型：kAccountOffline / kAccountMicrosoft。
  final String accountType;
  /// 在线账号（正版）的 profile UUID（无连字符 32 位 hex）。离线账号为空。
  final String authUuid;
  /// 在线账号（正版）的 Minecraft accessToken。离线账号为空。
  final String authAccessToken;
  /// 在线账号（正版）的角色名，与 username 无关。
  final String authPlayerName;
  /// 在线账号（正版）的 XUID（XSTS 下发，可空）。
  final String authXuid;
  final String javaPath;
  final int maxMemoryMb;
  final int minMemoryMb;
  /// 版本 json 自带 JVM 参数之前插入的用户参数（PCL 的「JVM 参数头」）。
  final List<String> jvmArgsHead;
  /// 版本 json 自带 JVM 参数之后插入的用户参数（PCL 的「JVM 参数尾」）。
  final List<String> jvmArgs;
  final List<String> gameArgs;
  final int width;
  final int height;
  final bool fullscreen;
  /// 隔离后的游戏目录（PCL 的 game_directory），留空 = 用 minecraftDir。
  final String gameDirectory;
  final bool demo;
  final OsContext os;
  /// 一键加入的服务器地址（host[:port]）。非空时追加 quickPlay / server 参数。
  final String joinAddress;
  /// 禁用 authlib-injector 的消息签名密钥对（profileKey=disabled）。
  /// 保留给联机路径的兼容开关；真正决定是否注入的是 [joinViaLan]。
  final bool disableProfileKey;
  /// 本次启动是否属于「LAN 发现」联机：启动到主菜单，由用户在多人列表点击
  /// 房主世界加入。此类启动必须保持纯离线身份（不注入 authlib-injector），
  /// 否则 agent 的 1 字节假签名会被原版 LAN 服务端拒绝并踢出。
  final bool joinViaLan;
  /// 实际使用的 Java 主版本，用于自动 GC / Log4j 参数决策。0 = 未知。
  final int javaMajor;
  /// natives 解压目录的会话后缀：多开时不同会话写不同目录，避免并发覆盖。
  final String nativesTag;
  /// 离线皮肤：authlib-injector jar 绝对路径（空 = 不启用皮肤注入）。
  /// 仅运行时传入，不落 config.json。
  final String skinJarPath;
  /// 离线皮肤：本地 Yggdrasil API root（如 http://127.0.0.1:12345）。
  final String skinApiRoot;
  /// 启动器版本号（写进 launcher_version / -Dminecraft.launcher.version）。
  /// 空 = 用 [kLauncherVersionFallback]；正常启动由 LauncherStore 传真实版本。
  final String launcherVersion;

  const LaunchSettings({
    required this.minecraftDir,
    required this.versionId,
    this.username = 'Steve',
    this.accountType = kAccountOffline,
    this.authUuid = '',
    this.authAccessToken = '',
    this.authPlayerName = '',
    this.authXuid = '',
    this.javaPath = '',
    this.javaMajor = 0,
    this.nativesTag = '',
    this.launcherVersion = '',
    this.skinJarPath = '',
    this.skinApiRoot = '',
    this.maxMemoryMb = 4096,
    this.minMemoryMb = 512,
    this.jvmArgsHead = const [],
    this.jvmArgs = const [],
    this.gameArgs = const [],
    this.width = 1280,
    this.height = 720,
    this.fullscreen = false,
    this.gameDirectory = '',
    this.demo = false,
    this.os = OsContext.windows,
    this.joinAddress = '',
    this.disableProfileKey = false,
    this.joinViaLan = false,
  });
}

class NativeExtraction {
  final String jarPath;
  final String targetDir;
  final List<String> excludes;
  const NativeExtraction(this.jarPath, this.targetDir, this.excludes);
}

class LaunchPlan {
  final String javaPath;
  final List<String> jvmArgs;
  final String mainClass;
  final List<String> gameArgs;
  final String workingDir;
  final VersionMeta meta;
  final List<String> missingFiles;
  final List<String> warnings;
  final List<NativeExtraction> nativeExtractions;

  const LaunchPlan({
    required this.javaPath,
    required this.jvmArgs,
    required this.mainClass,
    required this.gameArgs,
    required this.workingDir,
    required this.meta,
    required this.missingFiles,
    required this.warnings,
    required this.nativeExtractions,
  });

  List<String> get commandLine => [javaPath, ...jvmArgs, mainClass, ...gameArgs];

  bool get ready => missingFiles.isEmpty && javaPath.isNotEmpty;

  /// 给人看的单行摘要（日志 / 诊断用，不含超长 classpath）。
  String summary() {
    final cp = jvmArgs.where((a) => a.contains(';') && a.length > 300).length;
    return 'Java: $javaPath\n主类: $mainClass\n参数: ${jvmArgs.length + gameArgs.length} 项'
        '${cp > 0 ? '（含 classpath）' : ''}\n工作目录: $workingDir';
  }
}

/// 离线模式 UUID：等价于 Java 的
/// `UUID.nameUUIDFromBytes("OfflinePlayer:<name>".getBytes(UTF_8))`，
/// 也就是 MD5 后把版本位置为 3、变体位设为 RFC 4122。
/// 与 PCL / 官方启动器的离线 UUID 完全一致，保证存档里玩家身份稳定。
String offlineUuid(String name) {
  final bytes = md5.convert(utf8.encode('OfflinePlayer:$name')).bytes.toList();
  bytes[6] = (bytes[6] & 0x0f) | 0x30; // version 3
  bytes[8] = (bytes[8] & 0x3f) | 0x80; // IETF variant
  final h = bytes
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-'
      '${h.substring(16, 20)}-${h.substring(20)}';
}

/// 拆分用户填的额外参数，支持双引号包裹带空格的项。
List<String> splitArgs(String raw) {
  final out = <String>[];
  final buf = StringBuffer();
  var quote = false;
  for (var i = 0; i < raw.length; i++) {
    final ch = raw[i];
    if (ch == '"') {
      quote = !quote;
      continue;
    }
    if (!quote && (ch == ' ' || ch == '\t')) {
      if (buf.isNotEmpty) {
        out.add(buf.toString());
        buf.clear();
      }
      continue;
    }
    buf.write(ch);
  }
  if (buf.isNotEmpty) out.add(buf.toString());
  return out;
}

/// 需要保留重复的参数：这些参数在版本 json 与用户参数里同时出现时
/// 各自有独立含义，不能简单去重（例如 --tweakClass 可能声明多个）。
const Set<String> kKeepAllArgs = {
  '--tweakClass',
  '-cp',
  '-classpath',
  '-Djava.library.path',
  // 新式 Forge/NeoForge 的 version json 会多次声明这两个 flag，每次带不同的
  // 模块/包值（如 java.base/java.util.jar=... 与 java.base/java.lang.invoke=...）。
  // 它们是「可重复」的 JVM 选项：必须连同各自的值一起保留。若按普通参数去重，
  // 第二个 flag 会被删掉而其值残留成孤儿参数，Java 会把这个值当成主类名加载，
  // 抛出 ClassNotFoundException（等价无尽机械 1.18.2 整合包实机崩溃即此因）。
  '--add-opens',
  '--add-exports',
};

/// 参数去重：保留首次出现，去掉后续完全相同的项。
/// 对带值的参数（`-Xmx4G`、`--tweakClass x`）按整条字符串比较，
/// 不按 flag 名比较，避免误删合法的多值参数。
List<String> dedupArgs(
  List<String> args, {
  Set<String> keepAll = kKeepAllArgs,
}) {
  final seen = <String>{};
  final out = <String>[];
  // 认证参数的值常相同（离线 uuid == accessToken == 32 位 hex），但它们位于
  // 不同 flag 之后、语义完全不同。只对这些 flag 的「紧随值」跳过去重，
  // 否则 --uuid x --accessToken x 的第二个 x 会被删，造成参数错位
  // （--accessToken 后直接跟 --clientId，MC 26.x 报 Invalid session）。
  const valueFlags = {'--uuid', '--accessToken'};
  var keepNextValue = false;
  for (final a in args) {
    if (keepNextValue) {
      out.add(a);
      keepNextValue = false;
      continue;
    }
    final flag = a.trimLeft().split(RegExp(r'\s+')).first;
    if (keepAll.contains(flag)) {
      out.add(a);
      continue;
    }
    if (valueFlags.contains(flag)) {
      out.add(a);
      keepNextValue = true;
      continue;
    }
    if (seen.add(a)) out.add(a);
  }
  return out;
}

/// 把真实客户端 jar 名补进 Forge / NeoForge 的 `-DignoreList`。
///
/// 版本 json 里写的是 `-DignoreList=...,${version_name}.jar`，本意是让
/// securejarhandler 忽略客户端 jar。但这个占位符展开的是**启动版本 id**，
/// 与磁盘上真正的 jar 名不一定相同：整合包装进 `versions/<包名>` 后，
/// 实例里沿 `inheritsFrom` 找到的客户端 jar 仍叫 `1.20.1.jar`，展开出来
/// 却是 `<包名>.jar`，于是原版 jar 没被忽略，被当成自动模块 `_1._20._1`，
/// 和 Forge 从 client-extra 声明出来的 `minecraft` 模块抢同一个包
/// （`net.minecraft.util.profiling.jfr.event` 等）→ 启动即
/// `java.lang.module.ResolutionException`。按 [jarId] 补齐即可，与实例
/// 目录叫什么名字无关。
List<String> ensureClientJarIgnored(List<String> jvm, String jarId) {
  final name = '${jarId.trim()}.jar';
  if (jarId.trim().isEmpty) return jvm;
  const prefix = '-DignoreList=';
  for (var i = 0; i < jvm.length; i++) {
    final a = jvm[i];
    if (!a.startsWith(prefix)) continue;
    final entries = a.substring(prefix.length).split(',');
    if (entries.any((e) => e.trim().toLowerCase() == name.toLowerCase())) {
      return jvm;
    }
    final out = List<String>.of(jvm);
    out[i] = '$a,$name';
    return out;
  }
  // 老版本 json 没有 ignoreList：不硬造，避免给非 Forge 实例塞未知参数。
  return jvm;
}

/// 老版 BootstrapLauncher（< 0.1.17）的 `-DignoreList` 是**子串匹配 classpath
/// 全路径**，不是 0.1.17+ 的「精确匹配文件名」。这带来两个后果：
///
/// 1. `${version_name}.jar` 展开成包名、与真实 jar 不同名时忽略不掉——已由
///    [ensureClientJarIgnored] 补真实名解决；
/// 2. `asm`、`forge-`、`client-extra` 这类短 token 会连带命中路径里恰好含该
///    子串的无关库（例如游戏目录叫 `D:\asm`），把整批库一起忽略，表现为
///    `NoClassDefFoundError` / `ClassNotFoundException`，很难查。
///
/// 所以按 HMCL 的做法，把每个 token 展开成「真正命中的具体 classpath 文件」，
/// 只保留主 jar 与命中项，丢弃模糊 token 本身。与 [ensureClientJarIgnored]
/// 互斥使用：本函数已经把主 jar 放进去，不再需要追加。
List<String> rewriteSubstringIgnoreList(
  List<String> jvm, {
  required List<String> classpath,
  required String clientJar,
}) {
  const prefix = '-DignoreList=';
  final index = jvm.indexWhere((a) => a.startsWith(prefix));
  if (index < 0) return jvm;

  final tokens = jvm[index]
      .substring(prefix.length)
      .split(',')
      .map((t) => t.trim())
      .where((t) => t.isNotEmpty)
      .toList();
  final entries = <String>[];
  final seen = <String>{};
  void add(String p) {
    if (p.isNotEmpty && seen.add(p.toLowerCase())) entries.add(p);
  }

  // 主 jar 一定保留：老 BSL 拿它当子串去比全路径，绝对路径能精确命中。
  add(clientJar);
  for (final file in classpath) {
    if (file.toLowerCase() == clientJar.toLowerCase()) continue;
    final name = _baseName(file);
    if (tokens.any(name.contains)) add(file);
  }

  final out = List<String>.of(jvm);
  out[index] = '$prefix${entries.join(',')}';
  return out;
}

/// 取路径最后一段，同时兼容 `\` 与 `/`（classpath 可能混入两种分隔符）。
String _baseName(String p) {
  final i = p.lastIndexOf(RegExp(r'[\\/]'));
  return i < 0 ? p : p.substring(i + 1);
}

/// 从合并后的库列表里取 BootstrapLauncher 版本，没有则返回 null。
String? bootstrapLauncherVersion(VersionMeta meta) {
  for (final lib in meta.librariesFor(OsContext.windows, const {})) {
    final parts = lib.name.split(':');
    if (parts.length >= 3 &&
        parts[0].toLowerCase() == 'cpw.mods' &&
        parts[1].toLowerCase() == 'bootstraplauncher') {
      return parts[2];
    }
  }
  return null;
}

/// 比较 `0.1.17` 这类点分版本号；缺段按 0 处理，非数字段按 0 处理。
int compareVersionStrings(String a, String b) {
  final pa = a.split(RegExp(r'[.+-]'));
  final pb = b.split(RegExp(r'[.+-]'));
  final n = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < n; i++) {
    final x = i < pa.length ? (int.tryParse(pa[i]) ?? 0) : 0;
    final y = i < pb.length ? (int.tryParse(pb[i]) ?? 0) : 0;
    if (x != y) return x.compareTo(y);
  }
  return 0;
}

/// 构建启动计划。[checkFiles] 为 true 时校验磁盘上文件是否存在。
LaunchPlan buildLaunchPlan(
  LaunchSettings s, {
  bool checkFiles = true,
}) {
  final sep = Platform.pathSeparator;
  final mcDir = s.minecraftDir;
  final gameDir = s.gameDirectory.isNotEmpty ? s.gameDirectory : mcDir;
  final versionsDir = '$mcDir${sep}versions';
  final libraryDir = '$mcDir${sep}libraries';
  final assetsDir = '$mcDir${sep}assets';
  final instanceDir = '$versionsDir$sep${s.versionId}';
  // 多开时给 natives 目录加会话后缀，避免多个游戏进程同时解压覆盖同一批 .dll。
  final nativesDir = '$instanceDir${sep}natives'
      '${s.nativesTag.isEmpty ? '' : '_${s.nativesTag}'}';

  final warnings = <String>[];
  final missing = <String>[];
  final launcherVersion = s.launcherVersion.trim().isEmpty
      ? kLauncherVersionFallback
      : s.launcherVersion.trim();
  final meta = VersionMeta.load(versionsDir, s.versionId, warnings: warnings);

  final gameVersion =
      meta.clientVersion ?? (meta.id.isEmpty ? s.versionId : meta.id);
  final features = launchFeaturesForStart(s, gameVersion);
  // 下面的占位符替换还要用到这两个值（只抽过滤用的 features，不抽判断）。
  final quickPlayOk = supportsQuickPlay(gameVersion);
  final joining = s.joinAddress.trim().isNotEmpty;

  // ---- 1) 库：过滤规则 → classpath / natives ----
  // classpath 用 Set 保序去重：即使 json 或继承合并再出问题，
  // 也绝不会把同一个 jar 塞进命令行两次（NeoForge 会因此直接崩）。
  final classpath = <String>[];
  final classpathSeen = <String>{};
  void addClasspath(String abs) {
    if (classpathSeen.add(abs.toLowerCase())) classpath.add(abs);
  }

  final missingSeen = <String>{};
  void addMissing(String abs) {
    if (missingSeen.add(abs.toLowerCase())) missing.add(abs);
  }

  final natives = <NativeExtraction>[];
  // 先平台规则过滤，再按变体键去重保留子版本（见 VersionMeta.librariesFor）：
  // 既保住 1.12.2 规则互斥的 lwjgl 2.9.4，又让父子版本覆盖真正生效。
  for (final lib in meta.librariesFor(s.os, features)) {
    if (lib.needsNativeExtraction) {
      final cls = lib.nativeClassifier(s.os);
      if (cls == null) continue;
      final entry = lib.classifiers?[cls];
      // 清单没给 path 时按 maven 坐标兜底，而不是直接跳过这条原生库。
      final path = entry is Map ? entry['path'] : null;
      final rel = path is String && path.isNotEmpty
          ? path
          : _mavenPath(lib, cls);
      if (rel == null) continue;
      final abs = '$libraryDir$sep${rel.replaceAll('/', sep)}';
      final excludes = <String>[];
      final ex = lib.extractRules?['exclude'];
      if (ex is List) excludes.addAll(ex.map((e) => '$e'));
      natives.add(NativeExtraction(abs, nativesDir, excludes));
      // 这里只检查压缩包是否存在：natives 目录尚未解压是正常的（首次启动），
      // 真正解压由启动前 extractNatives 完成并把错误收集进 nativeErrors。
      // 不能把「目录里还没有文件」当成缺 jar，否则首次启动会误弹缺文件框。
      if (checkFiles && !File(abs).existsSync()) addMissing(abs);
      continue;
    }
    final rel = lib.relativePath;
    if (rel == null) continue;
    final abs = '$libraryDir$sep${rel.replaceAll('/', sep)}';
    addClasspath(abs);
    if (checkFiles && !File(abs).existsSync()) addMissing(abs);
  }

  // ---- 2) 客户端 jar ----
  final jarId = resolveJarId(mcDir, meta);
  final clientJar = '$versionsDir$sep$jarId$sep$jarId.jar';
  if (checkFiles && !File(clientJar).existsSync()) addMissing(clientJar);
  if (jarId != s.versionId) {
    warnings.add('使用 $jarId 的客户端 jar（加载器继承自原版）');
  }
  addClasspath(clientJar);

  // ---- 3) 资源索引 ----
  final assetIndexId = resolveAssetIndexId(meta);
  final assetIndexFile = '$assetsDir${sep}indexes$sep$assetIndexId.json';
  if (checkFiles && !File(assetIndexFile).existsSync()) {
    addMissing(assetIndexFile);
  }

  // ---- 4) 占位符 ----
  // 账号分流只有两条：正版（Mojang 官方会话）与离线（可选本地皮肤服务）。
  // 注入 authlib-injector 的唯一目的是把离线皮肤塞给客户端，因此它只可能
  // 出现在「离线 + 非联机」这一种组合里；正版账号永远不注入。
  final agentReady = s.skinJarPath.isNotEmpty && s.skinApiRoot.isNotEmpty;
  final onlineAccount = s.accountType == kAccountMicrosoft &&
      s.authAccessToken.isNotEmpty &&
      s.authUuid.isNotEmpty &&
      s.authPlayerName.isNotEmpty;
  // 联机的两条路径都要算进来：
  // - joinAddress 非空：quickPlay 直连；
  // - joinViaLan：LAN 发现模式，启动到主菜单由用户点 LAN 世界加入。
  // 历史包袱：LAN 路径为了不触发 quickPlay 会主动清空 joinAddress，只看
  // joinAddress 就会出现「注释说要降级、代码没降级」的偏差（外置账号被
  // 注入 agent 后被原版 LAN 服务端以 profile public key 签名问题踢出）。
  final lanMode = joining || s.joinViaLan || s.disableProfileKey;
  final useOfflineSkin = !onlineAccount && agentReady && !lanMode;
  final injectAgent = useOfflineSkin;
  if (!onlineAccount && agentReady && lanMode) {
    warnings.add('LAN 联机已关闭皮肤注入（agent 的假签名会被原版 LAN 服务端拒绝）');
  }
  if (onlineAccount && lanMode) {
    warnings.add('正版账号在 LAN 世界使用官方会话，皮肤与披风正常显示');
  }
  final playerName = onlineAccount ? s.authPlayerName : s.username;
  final uuid = onlineAccount ? s.authUuid : offlineUuid(playerName);
  // 联机（LAN 发现 / quickPlay 直连）必须「关闭」agent 注入，这是陶瓦 / HMCL
  // 的标准做法：
  // - burntnt 的协议分析（2025-11）指出 `Invalid signature for profile public key`
  //   需 6 个条件同时满足，其中 #1 是房客注入了 authlib-injector、#2 是拿到了
  //   authlib-injector 塞的 1 字节假签名 AA==、#3 是标准离线 UUID、#4 是经
  //   联机大厅绕过正版验证、#5 房主开 LAN。陶瓦客户端纯离线不注入 agent，
  //   条件 #1 不满足，客户端不发签名、服务端跳过校验，所以能进服。
  // - 我们联机时若注入 agent，等于自己制造条件 #1；房主开的是原版 LAN 世界
  //   （服务端没装 agent，用 jar 内硬编码 Mojang 公钥验签），1 字节签名必被判
  //   `Bad signature length: got 1 but was expecting 512` 并踢出。
  // - 实机验证：唯一成功组合是「LAN 发现 + 不注入 agent」；quickPlay 直连有无
  //   agent 都失败；LAN + agent + profileKey=disabled 仍被踢（ProfileKeyFilter
  //   的 AA== 假签名不受该开关控制）。
  // - MC 26.3 字节码佐证：QuickPlay 写死 ServerData.Type.OTHER（验证失败即断）；
  //   只有多人列表 LAN 发现构造 Type.LAN（验证失败只 warn 继续）。因此联机
  //   必须走 LAN 发现 + 用户点击，不能用 quickPlay 直连。
  // 依据：burningtnt gist + MC 26.3 jar javap -c 反编译 + 实机 harness。
  // 注入决策（injectAgent / lanMode）已在「4) 占位符」开头统一算出，
  // 这里不再重复判断，避免两处口径漂移。
  final vars = <String, String>{
    'auth_player_name': playerName,
    // MC 26.x 的 session 校验要求 --uuid / --accessToken 都是无连字符 32 位 hex。
    // 陶瓦 / HMCL / PCL CE 离线登录都用这一格式；带连字符的标准 UUID 会在
    // quickPlay 自动进服时被判 `Invalid session`。
    'auth_uuid': uuid.replaceAll('-', ''),
    // 在线账号用官方下发的真实 token；离线账号沿用离线 UUID 当占位 token。
    'auth_access_token':
        onlineAccount ? s.authAccessToken : uuid.replaceAll('-', ''),
    // 旧版模板的 --session 占位符；正版按 `token:<accessToken>` 填，离线保持 `-`。
    'auth_session': onlineAccount ? 'token:${s.authAccessToken}' : '-',
    'clientid': '',
    // XUID 必须是非空占位值：模板 `--xuid ${auth_xuid}` 展开成空时，
    // 空参数会被 Process.start 丢弃，导致后续参数整体左移一位——
    // `--xuid --versionType release` 里 MC 把 `--versionType` 当成 xuid，
    // `release` 变孤儿参数，登录阶段报 `Invalid session`（MC 26.x 必现）。
    // 陶瓦 / HMCL / PCL CE 的离线登录都传 '0'。
    // 正版用 XSTS 下发的真实 XUID；取不到时与离线一样退回 '0'。
    'auth_xuid': onlineAccount && s.authXuid.isNotEmpty ? s.authXuid : '0',
    // user_type 必须和身份一致，写错会直接登录失败：
    // - 正版：`msa`，客户端走 Mojang 官方 session service；
    // - 离线 + 注入 agent：必须是 `mojang`（authlib-injector 的
    //   AccountTypeTransformer 只匹配它并改写成 msa，客户端才会主动请求
    //   profile/{uuid} 拿 textures；传 legacy 则根本不请求纹理，皮肤永远是
    //   默认 Steve/Alex，且 agent 日志一切正常）；
    // - 离线不注入：`legacy`，不触发任何正版会话校验。
    'user_type': onlineAccount ? 'msa' : (injectAgent ? 'mojang' : 'legacy'),
    'user_properties': '{}',
    'version_name': meta.id.isEmpty ? s.versionId : meta.id,
    'version_type': meta.type,
    'game_directory': gameDir,
    'game_assets': assetsDir,
    'assets_root': assetsDir,
    'assets_index_name': assetIndexId,
    'natives_directory': nativesDir,
    'library_directory': libraryDir,
    'classpath': classpath.join(';'),
    'classpath_separator': ';',
    // 官方版本 json 的 logging.client.argument 用 ${path} 指向 log4j 配置文件，
    // 缺失时 subst 会替换成空串 → -Dlog4j.configurationFile= 空路径 → 满屏
    // "Cannot locate file" / "Reconfiguration failed"，日志系统失效、游戏卡初始化。
    // 与官方 launcher 一致，指向 assets/log_configs/<file.id>。
    'path': '$assetsDir${Platform.pathSeparator}log_configs${Platform.pathSeparator}'
        '${meta.loggingClient?['file']?['id'] ?? 'client-1.21.2.xml'}',
    'launcher_name': kLauncherDisplayName,
    'launcher_version': launcherVersion,
    'resolution_width': '${s.width}',
    'resolution_height': '${s.height}',
    // quickPlay 占位符：官方 arg 在 features 命中时才展开，这里填真实值。
    'quickPlayPath': joining
        ? '$gameDir${Platform.pathSeparator}quickplay'
            '${Platform.pathSeparator}current.json'
        : '',
    'quickPlaySingleplayer': '',
    'quickPlayMultiplayer': joining && quickPlayOk ? s.joinAddress.trim() : '',
    'quickPlayRealms': '',
  };

  String subst(String v) {
    var out = v;
    for (final e in vars.entries) {
      if (out.contains(r'${')) {
        out = out.replaceAll('\${${e.key}}', e.value);
      }
    }
    // 未识别的占位符替换成空串，避免把 ${xxx} 原样喂给游戏。
    return out.replaceAllMapped(RegExp(r'\$\{([^}]*)\}'), (_) => '');
  }

  // ---- 5) JVM 参数 ----
  final jvm = <String>[
    '-Xmx${s.maxMemoryMb}M',
    '-Xms${s.minMemoryMb > 0 ? s.minMemoryMb : 512}M',
  ];
  // 让 Java 用 UTF-8 读参数（中文路径 / 用户名），并统一编码输出便于抓日志。
  jvm.addAll([
    '-Dfile.encoding=UTF-8',
    '-Dstdout.encoding=UTF-8',
    '-Dstderr.encoding=UTF-8',
  ]);
  // 自动 GC：Java 8 默认 Parallel GC，大内存下卡顿明显，补 G1；
  // Java 9+ 默认已是 G1，不再插入；用户自定义 GC 参数时不干预。
  if (s.javaMajor == 8) {
    final userJvm = [
      for (final h in s.jvmArgsHead) ...splitArgs(h),
      for (final t in s.jvmArgs) ...splitArgs(t),
    ].join(' ');
    if (!userJvm.contains('-XX:+Use') && !userJvm.contains('UseG1GC')) {
      jvm.add('-XX:+UseG1GC');
    }
  }
  // Log4j 配置：版本 json 的 logging client 声明了 argument 时补进 JVM 参数，
  // 避免 1.7+ 日志配置缺失导致的 log4j 报错（已存在则不重复插）。
  final logArg = meta.loggingClient?['argument'];
  if (logArg is String && logArg.isNotEmpty) {
    final v = subst(logArg);
    // 配置文件真实存在才注入：实测 1.12.2 自包含整合包的 json 声明了
    // logging client，但实例 assets/log_configs/ 是空的（整合包没带、下载器
    // 也没补）。把不存在的路径传给 log4j，log4j 退回默认配置后 INFO 级日志
    // 全丢——控制台只剩 ERROR、logs/latest.log 不生成，也就看不到
    // "Sound engine started" 这类主菜单就绪信号（launch-smoke 实测误判失败）。
    // 缺文件时跳过该参数，让游戏 jar 自带的 log4j2.xml 接管，日志正常落盘。
    final eq = v.indexOf('=');
    final cfgPath = eq >= 0 ? v.substring(eq + 1).trim().replaceAll('"', '') : '';
    final cfgExists = cfgPath.isNotEmpty && File(cfgPath).existsSync();
    if (cfgExists && !jvm.join(' ').contains('-Dlog4j.configurationFile')) {
      jvm.add(v);
    }
  }
  // 离线皮肤：authlib-injector 作为 -javaagent 必须在主类之前、且尽量靠前。
  // 用 insertAll 放在参数头之前；-javaagent 与 -D 参数都不在 kKeepAllArgs 的去重集合里，
  // 但它们的值互不相同，dedupArgs 按整条字符串比较不会误删。
  //
  // 关键：jar 路径「绝不能」在这里手动加双引号。Dart 的 Process.start 在 Windows
  // 下会把每个含空格的参数整体加引号传给 CreateProcess；参数里再内嵌一层引号会被
  // JVM 当成路径字符的一部分，报 "Error opening zip file or JAR manifest missing"
  // （路径带引号）→ agent 加载失败 → VM 初始化失败 → 游戏崩溃。直接传原始路径即可。
  if (injectAgent) {
    // 只有「离线 + 非联机 + 配置了离线皮肤」会走到这里：apiRoot 是本机
    // 临时 Yggdrasil 服务。正版账号与所有联机启动都不会注入（见「4) 占位符」）。
    // profileKey=disabled 开关实测无效（ProfileKeyFilter 的 AA== 假签名不受
    // 它控制），且联机根本不注入 agent，故不再添加该参数。
    jvm.insertAll(0, [
      '-javaagent:${s.skinJarPath}=${s.skinApiRoot}',
      '-Dauthlibinjector.side=client',
    ]);
  }
  // PCL 语义：参数头在版本 json 自带参数之前，参数尾在之后。
  for (final extra in s.jvmArgsHead) {
    jvm.addAll(splitArgs(extra).map(subst));
  }
  if (meta.jvmArgs.isEmpty) {
    // 旧版（≤1.12）json 没有 arguments.jvm，启动器要自己拼。
    jvm.addAll([
      '-Djava.library.path=$nativesDir',
      '-cp',
      classpath.join(';'),
      '-Dminecraft.launcher.brand=$kLauncherBrand',
      '-Dminecraft.launcher.version=$launcherVersion',
    ]);
  } else {
    for (final a in meta.jvmArgs) {
      for (final raw in a.expand(os: s.os, features: features)) {
        jvm.add(subst(raw));
      }
    }
    final joined = jvm.join(' ');
    if (!joined.contains('-Djava.library.path')) {
      jvm.add('-Djava.library.path=$nativesDir');
    }
    // 缺 `-cp` 的加载器 profile（少数整合包）兜底补上。
    if (!jvm.contains('-cp') && !jvm.contains('-classpath')) {
      jvm.addAll(['-cp', classpath.join(';')]);
    }
  }
  for (final extra in s.jvmArgs) {
    jvm.addAll(splitArgs(extra).map(subst));
  }

  // ---- 6) 游戏参数 ----
  final game = <String>[];
  if (meta.gameArgs.isNotEmpty) {
    for (final a in meta.gameArgs) {
      for (final raw in a.expand(os: s.os, features: features)) {
        game.add(subst(raw));
      }
    }
  } else if (meta.minecraftArguments != null &&
      meta.minecraftArguments!.isNotEmpty) {
    for (final raw in splitArgs(meta.minecraftArguments!)) {
      game.add(subst(raw));
    }
  } else {
    warnings.add('版本 json 里没有任何游戏参数，启动可能失败');
  }
  for (final extra in s.gameArgs) {
    game.addAll(splitArgs(extra).map(subst));
  }
  // 一键联机：在用户自定义参数之后追加，避免 ${...} 占位符再次介入。
  if (s.joinAddress.isNotEmpty) {
    game.addAll(joinGameArgs(s.joinAddress, meta.id.isEmpty ? s.versionId : meta.id));
  }
  // 1.13+ 已移除全屏启动参数，这里只提示，不硬塞未知参数。
  if (s.fullscreen) {
    warnings.add('该版本不支持命令行全屏，请在游戏内按 F11（设置里可改默认窗口大小）');
  }

  final mainClass = meta.mainClass ?? 'net.minecraft.client.main.Main';
  if (meta.mainClass == null) warnings.add('版本 json 没有 mainClass，按原版默认值猜测');

  // 参数流水线最后一步：去重。classpath / natives 前面已单独保序去重，
  // 这里处理 JVM / 游戏参数里因版本继承 + 用户参数叠加产生的重复项。
  // 随后修 BootstrapLauncher 的 ignoreList（见两个函数的注释）：
  // 0.1.17+ 只按文件名精确匹配，补真实客户端 jar 名即可；更早的版本是
  // 子串匹配全路径，还得把模糊 token 展开成具体文件，否则会误伤无关库。
  final baseJvm = dedupArgs(jvm);
  final bootstrapVer = bootstrapLauncherVersion(meta);
  final isBootstrap =
      mainClass == 'cpw.mods.bootstraplauncher.BootstrapLauncher';
  final finalJvm = isBootstrap &&
          bootstrapVer != null &&
          compareVersionStrings(bootstrapVer, '0.1.17') < 0
      ? rewriteSubstringIgnoreList(
          baseJvm,
          classpath: classpath,
          clientJar: clientJar,
        )
      : ensureClientJarIgnored(baseJvm, jarId);
  final finalGame = dedupArgs(game);

  return LaunchPlan(
    javaPath: s.javaPath,
    jvmArgs: finalJvm,
    mainClass: mainClass,
    gameArgs: finalGame,
    workingDir: gameDir,
    meta: meta,
    missingFiles: missing,
    warnings: warnings,
    nativeExtractions: natives,
  );
}

/// 旧式 natives 的 Maven 路径兜底（json 缺 classifiers.path 时）。
String? _mavenPath(Library lib, String classifier) {
  if (lib.group.isEmpty || lib.artifactName.isEmpty || lib.version.isEmpty) {
    return null;
  }
  final dir = lib.group.replaceAll('.', '/');
  return '$dir/${lib.artifactName}/${lib.version}/'
      '${lib.artifactName}-${lib.version}-$classifier.jar';
}

/// 把旧式 natives 压缩包解压到实例的 natives 目录。
/// 返回解压出的文件数；单个包失败只记录不抛出（其余包继续）。
Future<(int, List<String>)> extractNatives(LaunchPlan plan) async {
  var count = 0;
  final errors = <String>[];
  for (final n in plan.nativeExtractions) {
    final f = File(n.jarPath);
    if (!f.existsSync()) {
      errors.add('缺少原生库：${n.jarPath}');
      continue;
    }
    try {
      final dir = Directory(n.targetDir)..createSync(recursive: true);
      final archive = ZipDecoder().decodeBytes(f.readAsBytesSync());
      for (final file in archive) {
        if (!file.isFile) continue;
        final name = file.name.replaceAll('\\', '/');
        if (n.excludes.any((ex) => name.startsWith(ex))) continue;
        if (name.contains('..')) continue;
        final outPath = '${dir.path}${Platform.pathSeparator}'
            '${name.replaceAll('/', Platform.pathSeparator)}';
        File(outPath)
          ..parent.createSync(recursive: true)
          ..writeAsBytesSync(file.content as List<int>);
        count++;
      }
    } catch (e) {
      errors.add('解压 ${n.jarPath.split(Platform.pathSeparator).last} 失败：$e');
    }
  }
  return (count, errors);
}

/// 给实例声明（或按 MC 版本推断）需要的 Java 大版本。
int requiredJavaMajor(VersionMeta meta) {
  final j = meta.javaMajorVersion;
  if (j != null && j > 0) return j;
  return recommendedJavaMajor(meta.clientVersion ?? meta.id);
}

/// 清理多开遗留的 natives 目录。
///
/// 多开时每个会话用自己的 `natives_<tag>`，但从没有任何回收路径，
/// 跑几次就堆一批 20–50MB 的原生库副本。这里按「非当前会话 + 超过
/// [minAge] 未改动」回收：正在运行的另一会话目录刚被写过，不会误删。
/// 返回删除的目录名列表（便于日志/测试断言）。
List<String> pruneStaleNatives(
  String instanceDir, {
  String keepTag = '',
  Duration minAge = const Duration(days: 3),
  DateTime? now,
}) {
  final dir = Directory(instanceDir);
  if (!dir.existsSync()) return const [];
  final keep = 'natives${keepTag.isEmpty ? '' : '_$keepTag'}';
  final cutoff = (now ?? DateTime.now()).subtract(minAge);
  final removed = <String>[];
  List<FileSystemEntity> entries;
  try {
    entries = dir.listSync(followLinks: false);
  } catch (_) {
    return const [];
  }
  for (final e in entries) {
    if (e is! Directory) continue;
    final name = e.path.split(Platform.pathSeparator).last;
    if (!name.startsWith('natives')) continue;
    if (name == keep) continue;
    // 只认 `natives` 或 `natives_<tag>`，别误删用户自己的 `natives_backup_xxx` 之类？
    // 那类同样是我们的产物，统一按前缀回收；非目录已在上方跳过。
    try {
      if (e.statSync().modified.isAfter(cutoff)) continue;
      e.deleteSync(recursive: true);
      removed.add(name);
    } catch (_) {}
  }
  return removed;
}
