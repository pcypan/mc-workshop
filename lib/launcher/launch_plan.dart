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
import 'multiplayer.dart' show joinGameArgs;
import 'version_meta.dart';

/// 用户可调的启动设置（持久化在 launcher.json 里）。
class LaunchSettings {
  final String minecraftDir;
  final String versionId;
  final String username;
  final String javaPath;
  final int maxMemoryMb;
  final int minMemoryMb;
  final List<String> jvmArgs;
  final List<String> gameArgs;
  final int width;
  final int height;
  final bool fullscreen;
  final bool demo;
  final OsContext os;
  /// 一键加入的服务器地址（host[:port]）。非空时追加 quickPlay / server 参数。
  final String joinAddress;

  const LaunchSettings({
    required this.minecraftDir,
    required this.versionId,
    this.username = 'Steve',
    this.javaPath = '',
    this.maxMemoryMb = 4096,
    this.minMemoryMb = 512,
    this.jvmArgs = const [],
    this.gameArgs = const [],
    this.width = 1280,
    this.height = 720,
    this.fullscreen = false,
    this.demo = false,
    this.os = OsContext.windows,
    this.joinAddress = '',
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

/// 构建启动计划。[checkFiles] 为 true 时校验磁盘上文件是否存在。
LaunchPlan buildLaunchPlan(
  LaunchSettings s, {
  bool checkFiles = true,
}) {
  final sep = Platform.pathSeparator;
  final mcDir = s.minecraftDir;
  final versionsDir = '$mcDir${sep}versions';
  final libraryDir = '$mcDir${sep}libraries';
  final assetsDir = '$mcDir${sep}assets';
  final instanceDir = '$versionsDir$sep${s.versionId}';
  final nativesDir = '$instanceDir${sep}natives';

  final warnings = <String>[];
  final missing = <String>[];
  final meta = VersionMeta.load(versionsDir, s.versionId, warnings: warnings);

  final features = <String, bool>{
    'is_demo_user': s.demo,
    'has_custom_resolution': s.width > 0 && s.height > 0,
    'has_quick_plays_support': false,
    'is_quick_play_singleplayer': false,
    'is_quick_play_multiplayer': false,
    'is_quick_play_realms': false,
  };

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
  for (final lib in meta.libraries) {
    if (!lib.allows(s.os, features)) continue;
    if (lib.isNativeArchive) {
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
  final jarId = _resolveJarId(mcDir, meta);
  final clientJar = '$versionsDir$sep$jarId$sep$jarId.jar';
  if (checkFiles && !File(clientJar).existsSync()) addMissing(clientJar);
  if (jarId != s.versionId) {
    warnings.add('使用 $jarId 的客户端 jar（加载器继承自原版）');
  }
  addClasspath(clientJar);

  // ---- 3) 资源索引 ----
  final assetIndexId = meta.assetIndexId ?? meta.assets ?? 'legacy';
  final assetIndexFile = '$assetsDir${sep}indexes$sep$assetIndexId.json';
  if (checkFiles && !File(assetIndexFile).existsSync()) {
    addMissing(assetIndexFile);
  }

  // ---- 4) 占位符 ----
  final uuid = offlineUuid(s.username);
  final vars = <String, String>{
    'auth_player_name': s.username,
    'auth_uuid': uuid,
    'auth_access_token': '0',
    'auth_session': '-',
    'clientid': '',
    'auth_xuid': '',
    'user_type': 'legacy',
    'user_properties': '{}',
    'version_name': meta.id.isEmpty ? s.versionId : meta.id,
    'version_type': meta.type,
    'game_directory': mcDir,
    'game_assets': assetsDir,
    'assets_root': assetsDir,
    'assets_index_name': assetIndexId,
    'natives_directory': nativesDir,
    'library_directory': libraryDir,
    'classpath': classpath.join(';'),
    'classpath_separator': ';',
    'launcher_name': 'MCModLocalizer',
    'launcher_version': '1.0.0',
    'resolution_width': '${s.width}',
    'resolution_height': '${s.height}',
    'quickPlayPath': '',
    'quickPlaySingleplayer': '',
    'quickPlayMultiplayer': '',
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
  if (meta.jvmArgs.isEmpty) {
    // 旧版（≤1.12）json 没有 arguments.jvm，启动器要自己拼。
    jvm.addAll([
      '-Djava.library.path=$nativesDir',
      '-cp',
      classpath.join(';'),
      '-Dminecraft.launcher.brand=MCModLocalizer',
      '-Dminecraft.launcher.version=1.0.0',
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

  return LaunchPlan(
    javaPath: s.javaPath,
    jvmArgs: jvm,
    mainClass: mainClass,
    gameArgs: game,
    workingDir: mcDir,
    meta: meta,
    missingFiles: missing,
    warnings: warnings,
    nativeExtractions: natives,
  );
}

/// 版本实际使用的客户端 jar id。
/// 顺序：显式 `jar` 字段 > 自身 jar > 原版 clientVersion > 自身 id。
String _resolveJarId(String mcDir, VersionMeta meta) {
  final sep = Platform.pathSeparator;
  bool has(String id) =>
      File('$mcDir${sep}versions$sep$id$sep$id.jar').existsSync();

  final jar = meta.jar;
  if (jar != null && jar.isNotEmpty && has(jar)) return jar;
  if (has(meta.id)) return meta.id;
  final cv = meta.clientVersion;
  if (cv != null && cv.isNotEmpty && has(cv)) return cv;
  return jar != null && jar.isNotEmpty ? jar : meta.id;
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
