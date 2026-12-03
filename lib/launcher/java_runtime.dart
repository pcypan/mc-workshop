/// Java 运行时探测与选择。
///
/// 纯 Dart。探测来源按可靠性排序：显式指定 > PCL 自带 runtime >
/// 常见安装目录 > 注册表 > PATH。版本号优先读 JDK 自带的 `release`
/// 文件（不启动进程，快），读不到才执行 `java -version` 兜底。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

/// 本机实际存在的 Windows 盘符（返回 `C:` / `D:` 形式，不含反斜杠）。
/// 只做 26 次根目录 existsSync，不递归，开销极小；非 Windows 返回空。
List<String> _existingWindowsDriveLetters() {
  if (!Platform.isWindows) return const [];
  final drives = <String>[];
  for (var code = 'A'.codeUnitAt(0); code <= 'Z'.codeUnitAt(0); code++) {
    final letter = String.fromCharCode(code);
    if (Directory('$letter:\\').existsSync()) drives.add('$letter:');
  }
  return drives;
}

/// 在独立 isolate 里探测本机 Java。
///
/// 关键（与 mod_manager.loadModsInIsolate 同一个坑）：Isolate.run 的闭包必须在
/// 顶层函数里创建。若把 `Isolate.run(() => findJavaRuntimes(...))` 直接写在
/// State 的 async 方法内，序列化闭包会连带捕获 `this`（State 间接持有不可发送的
/// WidgetsFlutterBinding），运行时报「object is unsendable」——表现为 Java 探测
/// 失败、清单为空。顶层闭包只捕获 String / `List<String>`，可安全发送。
Future<List<JavaInfo>> findJavaRuntimesInIsolate({
  String minecraftDir = '',
  String extra = '',
  List<String> extraRoots = const [],
}) => Isolate.run(
  () => findJavaRuntimes(
    minecraftDir: minecraftDir,
    extra: extra,
    extraRoots: extraRoots,
  ),
);

class JavaInfo {
  final String path; // java.exe 绝对路径
  final String version; // 21.0.5 / 1.8.0_451
  final int major; // 21 / 8
  final String arch; // x86_64 / x86 / arm64
  final String vendor;
  final String home; // JAVA_HOME 等价的根目录
  final String source; // 探测来源（展示用）

  const JavaInfo({
    required this.path,
    required this.version,
    required this.major,
    required this.arch,
    required this.vendor,
    required this.home,
    required this.source,
  });

  String get label => 'Java $version${arch.isEmpty ? '' : ' ($arch)'}';
}

/// 解析 `1.8.0_451` / `21.0.5` / `17` 这类版本串为主版本号。
int javaMajorOf(String version) {
  final v = version.trim();
  if (v.isEmpty) return 0;
  if (v.startsWith('1.')) {
    final rest = v.substring(2);
    final dot = rest.indexOf('.');
    final head = dot < 0 ? rest : rest.substring(0, dot);
    final n = int.tryParse(head.replaceAll(RegExp(r'[^0-9]'), ''));
    return n ?? 0;
  }
  final m = RegExp(r'^\s*(\d+)').firstMatch(v);
  return m == null ? 0 : (int.tryParse(m.group(1)!) ?? 0);
}

/// Java 指定作用域（三态 + 自动）：
/// - auto：按 MC 版本/加载器自动推荐，从本机探测结果里挑最优。
/// - global：使用全局 javaPath（设置页「Java 运行时」下拉选的）。
/// - versionIndependent：使用版本独立 javaPath（单版本设置里选的）。
/// - versionFolder：使用 `<mc>/versions/<id>/java/` 下自带的 Java（PCL 同款）。
enum JavaScope {
  auto('自动'),
  global('全局'),
  versionIndependent('版本独立'),
  versionFolder('版本文件夹');

  const JavaScope(this.label);
  final String label;

  static JavaScope fromName(String name) => JavaScope.values.firstWhere(
        (e) => e.name == name,
        orElse: () => JavaScope.auto,
      );

  static JavaScope fromIndex(int i) => (i >= 0 && i < JavaScope.values.length)
      ? JavaScope.values[i]
      : JavaScope.auto;
}

/// 版本文件夹 Java 根目录：`<mc>/versions/<id>/java`。
String versionJavaDirFor(String minecraftDir, String instanceId) {
  final sep = Platform.pathSeparator;
  return '$minecraftDir${sep}versions$sep$instanceId${sep}java';
}

/// 扫描某个版本文件夹里的 Java（PCL 把 Java 放在 `<version>/java/` 下）。
Future<List<JavaInfo>> findJavaInVersionFolder(
  String minecraftDir,
  String instanceId,
) async {
  final dir = versionJavaDirFor(minecraftDir, instanceId);
  if (dir.isEmpty || !Directory(dir).existsSync()) return const [];
  return findJavaRuntimes(extraRoots: [dir]);
}

/// Minecraft 版本到推荐 Java 大版本（json 没写 javaVersion 时兜底）。
int recommendedJavaMajor(String mcVersion) {
  final m = RegExp(r'(\d+)\.(\d+)(?:\.(\d+))?').firstMatch(mcVersion);
  if (m == null) return 8;
  final major = int.tryParse(m.group(1)!) ?? 1;
  final minor = int.tryParse(m.group(2)!) ?? 0;
  final patch = int.tryParse(m.group(3) ?? '0') ?? 0;
  // 2026 起 MC 改用年份.序号 命名（26.1、26.3…），这几个版本统一要 Java 25。
  if (major >= 26) return 25;
  if (major != 1) return 21;
  if (minor >= 21) return 21;
  if (minor == 20 && patch >= 5) return 21;
  if (minor >= 18) return 17;
  if (minor == 17) return 16;
  return 8;
}

/// 扫描本机所有可用 Java，按版本号倒序。
///
/// [minecraftDir] 用于发现 PCL 自带的 `runtime/`；[extra] 是用户手动
/// 指定的 java.exe（永远排在最前）；[extraRoots] 是额外的扫描根目录
/// （软件自己下载的 Java 就放在数据目录的 `java/` 下）。
Future<List<JavaInfo>> findJavaRuntimes({
  String minecraftDir = '',
  String extra = '',
  List<String> extraRoots = const [],
}) async {
  final sep = Platform.pathSeparator;
  final seen = <String>{};
  final out = <JavaInfo>[];

  Future<void> probe(String exe, String source) async {
    final norm = _normalize(exe);
    if (norm.isEmpty || !seen.add(norm.toLowerCase())) return;
    final info = _readJavaInfo(norm, source);
    if (info != null) out.add(info);
  }

  if (extra.trim().isNotEmpty) {
    await probe(_exeOf(extra.trim()), '手动指定');
  }

  // ---- 0) 调用方指定的额外根目录（软件内置 java/）----
  for (final r in extraRoots) {
    if (r.isEmpty || !Directory(r).existsSync()) continue;
    for (final f in _findJavaExes(r, maxDepth: 5)) {
      await probe(f, '软件内置');
    }
  }

  // ---- 1) PCL 自带 runtime：<mc>/runtime/<组件>/<平台>/bin/java.exe ----
  if (minecraftDir.isNotEmpty) {
    final rt = Directory('$minecraftDir${sep}runtime');
    if (rt.existsSync()) {
      for (final f in _findJavaExes(rt.path, maxDepth: 5)) {
        await probe(f, 'PCL runtime');
      }
    }
  }

  // ---- 2) 常见安装目录 ----
  // 不再写死 C:/D:/E:：按本机实际存在的盘符生成候选，E 盘之后装 Java 也能发现。
  final env = Platform.environment;
  final roots = <String>[];
  for (final drive in _existingWindowsDriveLetters()) {
    roots.addAll([
      '$drive\\Program Files\\Java',
      '$drive\\Program Files (x86)\\Java',
      '$drive\\Program Files\\Microsoft',
      '$drive\\Program Files\\Eclipse Adoptium',
      '$drive\\Program Files\\Eclipse Foundation',
      '$drive\\Program Files\\Zulu',
      '$drive\\Program Files\\BellSoft',
      '$drive\\Program Files\\Amazon Corretto',
      '$drive\\Program Files\\Semeru',
      '$drive\\Program Files\\GraalVM',
      '$drive\\Java',
      '$drive\\Program Files\\Java',
    ]);
  }
  if (env['LOCALAPPDATA'] != null) {
    roots.add('${env['LOCALAPPDATA']}\\Programs');
    roots.add('${env['LOCALAPPDATA']}\\Packages');
  }
  if (env['USERPROFILE'] != null) {
    roots.add('${env['USERPROFILE']}\\.jdks');
    roots.add('${env['USERPROFILE']}\\scoop\\apps');
  }
  for (final r in roots) {
    final d = Directory(r);
    if (!d.existsSync()) continue;
    final List<FileSystemEntity> children;
    try {
      children = d.listSync();
    } catch (_) {
      continue;
    }
    for (final ch in children) {
      if (ch is! Directory) continue;
      final exe = '${ch.path}${sep}bin${sep}java.exe';
      if (File(exe).existsSync()) {
        await probe(exe, '安装目录');
      }
    }
  }

  // ---- 3) JAVA_HOME / PATH ----
  final javaHome = env['JAVA_HOME'];
  if (javaHome != null && javaHome.isNotEmpty) {
    final exe = '$javaHome${sep}bin${sep}java.exe';
    if (File(exe).existsSync()) await probe(exe, 'JAVA_HOME');
  }
  final path = env['PATH'] ?? '';
  for (final part in path.split(';')) {
    if (part.trim().isEmpty) continue;
    final exe = '${part.trim()}${sep}java.exe';
    if (File(exe).existsSync()) await probe(exe, 'PATH');
  }

  // ---- 4) 注册表（JavaSoft / Adoptium），失败静默 ----
  for (final key in const [
    'HKLM\\SOFTWARE\\JavaSoft\\JDK',
    'HKLM\\SOFTWARE\\JavaSoft\\JRE',
    'HKLM\\SOFTWARE\\WOW6432Node\\JavaSoft\\JDK',
    'HKCU\\SOFTWARE\\JavaSoft\\JDK',
  ]) {
    try {
      final r = await Process.run('reg', ['query', key, '/s', '/v', 'JavaHome']);
      final text = '${r.stdout}';
      for (final line in const LineSplitter().convert(text)) {
        final i = line.indexOf('REG_SZ');
        if (i < 0) continue;
        final home = line.substring(i + 6).trim();
        if (home.isEmpty) continue;
        final exe = '$home${sep}bin${sep}java.exe';
        if (File(exe).existsSync()) await probe(exe, '注册表');
      }
    } catch (_) {}
  }

  out.sort((a, b) {
    final m = b.major.compareTo(a.major);
    return m != 0 ? m : _compareVersion(b.version, a.version);
  });
  return out;
}

/// 数值化比较版本串："21.0.10" 必须大于 "21.0.5"，字典序会判反。
int _compareVersion(String a, String b) {
  List<int> parts(String s) => s
      .split(RegExp(r'[^0-9]+'))
      .where((p) => p.isNotEmpty)
      .map((p) => int.tryParse(p) ?? 0)
      .toList();
  final pa = parts(a);
  final pb = parts(b);
  final n = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < n; i++) {
    final x = i < pa.length ? pa[i] : 0;
    final y = i < pb.length ? pb[i] : 0;
    final c = x.compareTo(y);
    if (c != 0) return c;
  }
  return 0;
}

/// 选出满足 [requiredMajor] 的 Java：优先精确相等，其次更大的最小版本。
/// 都不满足时返回 null（调用方决定是否提示用户安装）。
///
/// [priorityPaths] 为用户可调的 Java 优先级（java.exe 路径，按偏好排序）。
/// 命中顺序：按优先级列表逐个找第一个兼容（major >= required）的 Java；
/// 优先级里没有可用项时回退到默认策略。对齐 PCL 2.13 的 Java 列表排序。
JavaInfo? pickJava(
  List<JavaInfo> all,
  int requiredMajor, {
  List<String> priorityPaths = const [],
  JavaVersionRange range = const JavaVersionRange(),
}) {
  if (all.isEmpty) return null;
  final usable = all.where((j) => j.arch != 'x86').toList();
  var pool = usable.isEmpty ? all : usable;

  // 版本范围优先于 requiredMajor：用户显式指定的区间收窄候选。
  // 范围内一个可用项都没有时视为范围写错，忽略它、退回默认策略，
  // 避免因为一个输错的范围直接让游戏无法启动。
  var effectiveRange = range;
  if (!range.isEmpty) {
    final inRange = pool.where((j) => range.matches(j.major)).toList();
    if (inRange.isNotEmpty) {
      pool = inRange;
    } else {
      effectiveRange = const JavaVersionRange();
    }
  }

  bool fits(JavaInfo j) => j.major >= requiredMajor &&
      (effectiveRange.isEmpty || effectiveRange.matches(j.major));

  if (priorityPaths.isNotEmpty) {
    for (final p in priorityPaths) {
      final key = p.toLowerCase().replaceAll('\\', '/');
      for (final j in pool) {
        if (j.path.toLowerCase().replaceAll('\\', '/') == key && fits(j)) {
          return j;
        }
      }
    }
  }

  final exact = pool.where((j) => j.major == requiredMajor && fits(j)).toList();
  if (exact.isNotEmpty) {
    exact.sort((a, b) => _compareVersion(b.version, a.version));
    return exact.first;
  }
  final newer = pool.where(fits).toList();
  if (newer.isEmpty) return null;
  newer.sort((a, b) => a.major.compareTo(b.major));
  final bestMajor = newer.first.major;
  final sameMajor = newer.where((j) => j.major == bestMajor).toList()
    ..sort((a, b) => _compareVersion(b.version, a.version));
  return sameMajor.first;
}

/// Java 版本范围：用户可为单个版本指定允许的 Java 大版本区间。
/// 对齐 PCL「自动选择指定版本的 Java」：输入 `21` / `17-21` / `>=17` / `[17,21]`。
class JavaVersionRange {
  const JavaVersionRange({this.min = 0, this.max = 0});
  final int min; // 0 = 不限
  final int max; // 0 = 不限

  bool matches(int major) =>
      (min == 0 || major >= min) && (max == 0 || major <= max);

  bool get isEmpty => min == 0 && max == 0;

  @override
  String toString() => isEmpty
      ? '不限'
      : (min == max ? '$min' : (max == 0 ? '>=$min' : (min == 0 ? '<=$max' : '$min-$max')));
}

/// 解析用户输入的 Java 版本范围字符串。无法解析时返回空范围（不限）。
/// 支持：`21` / `17-21` / `>=17` / `<=21` / `[17,21]` / `(17,21]`。
JavaVersionRange parseJavaVersionRange(String input) {
  final s = input.trim();
  if (s.isEmpty) return const JavaVersionRange();

  final range = RegExp(r'^(\[|\()(\d+)\s*,\s*(\d*)(\]|\))$').firstMatch(s);
  if (range != null) {
    final lo = int.tryParse(range.group(2)!) ?? 0;
    final hi = int.tryParse(range.group(3) ?? '') ?? 0;
    return JavaVersionRange(min: lo, max: hi);
  }
  final cmp = RegExp(r'^(>=|<=|>|<)\s*(\d+)$').firstMatch(s);
  if (cmp != null) {
    final n = int.tryParse(cmp.group(2)!) ?? 0;
    if (cmp.group(1) == '>=' || cmp.group(1) == '>') {
      return JavaVersionRange(min: n);
    }
    return JavaVersionRange(max: n);
  }
  final dash = RegExp(r'^(\d+)\s*[-~]\s*(\d+)$').firstMatch(s);
  if (dash != null) {
    return JavaVersionRange(
      min: int.tryParse(dash.group(1)!) ?? 0,
      max: int.tryParse(dash.group(2)!) ?? 0,
    );
  }
  final single = int.tryParse(s);
  if (single != null && single > 0) {
    return JavaVersionRange(min: single, max: single);
  }
  return const JavaVersionRange();
}

/// 给定 java.exe 或 home 目录，尽量补全成 java.exe 路径。
String _exeOf(String p) {
  final sep = Platform.pathSeparator;
  if (p.toLowerCase().endsWith('java.exe')) return p;
  if (p.toLowerCase().endsWith('javaw.exe')) return p;
  return '$p${sep}bin${sep}java.exe';
}

/// 规范化路径：去掉引号、file:// 前缀，转绝对路径（不存在则原样返回）。
String _normalize(String p) {
  var s = p.trim().replaceAll('"', '');
  if (s.startsWith('file://')) s = s.substring(7);
  try {
    return File(s).absolute.path;
  } catch (_) {
    return s;
  }
}

List<String> _findJavaExes(String root, {required int maxDepth}) {
  final out = <String>[];
  void walk(Directory d, int depth) {
    if (depth > maxDepth) return;
    final List<FileSystemEntity> items;
    try {
      items = d.listSync(followLinks: false);
    } catch (_) {
      return;
    }
    for (final e in items) {
      if (e is Directory) {
        walk(e, depth + 1);
      } else if (e is File) {
        final n = e.path.split(Platform.pathSeparator).last.toLowerCase();
        if (n == 'java.exe') out.add(e.path);
      }
    }
  }

  walk(Directory(root), 0);
  return out;
}

/// 读取 Java 版本信息：先看 release 文件，失败再跑 `java -version`。
JavaInfo? _readJavaInfo(String javaExe, String source) {
  final sep = Platform.pathSeparator;
  final home = File(javaExe).parent.parent.path;
  var version = '';
  var arch = '';
  var vendor = '';

  final release = File('$home${sep}release');
  if (release.existsSync()) {
    try {
      for (final line in const LineSplitter().convert(release.readAsStringSync())) {
        final eq = line.indexOf('=');
        if (eq < 0) continue;
        final k = line.substring(0, eq).trim();
        final v = line.substring(eq + 1).trim().replaceAll('"', '');
        switch (k) {
          case 'JAVA_VERSION':
            version = v;
          case 'OS_ARCH':
            arch = v.trim();
          case 'IMPLEMENTOR':
            vendor = v.trim();
        }
      }
    } catch (_) {}
  }

  if (version.isEmpty) {
    try {
      final r = Process.runSync(javaExe, ['-version'], runInShell: false);
      final text = '${r.stderr}${r.stdout}';
      final m = RegExp(r'version\s+"([^"]+)"').firstMatch(text);
      version = m?.group(1) ?? '';
      final vm = RegExp(r'(64-Bit|32-Bit)').firstMatch(text);
      if (arch.isEmpty && vm != null) {
        arch = vm.group(1) == '64-Bit' ? 'x86_64' : 'x86';
      }
    } catch (_) {
      return null;
    }
  }

  final major = javaMajorOf(version);
  if (major == 0) return null;
  return JavaInfo(
    path: javaExe,
    version: version,
    major: major,
    arch: arch,
    vendor: vendor,
    home: home,
    source: source,
  );
}
