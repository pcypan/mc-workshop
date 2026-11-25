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

/// Minecraft 版本到推荐 Java 大版本（json 没写 javaVersion 时兜底）。
int recommendedJavaMajor(String mcVersion) {
  final m = RegExp(r'(\d+)\.(\d+)(?:\.(\d+))?').firstMatch(mcVersion);
  if (m == null) return 8;
  final major = int.tryParse(m.group(1)!) ?? 1;
  final minor = int.tryParse(m.group(2)!) ?? 0;
  final patch = int.tryParse(m.group(3) ?? '0') ?? 0;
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
JavaInfo? pickJava(List<JavaInfo> all, int requiredMajor) {
  if (all.isEmpty) return null;
  final usable = all.where((j) => j.arch != 'x86').toList();
  final pool = usable.isEmpty ? all : usable;
  final exact = pool.where((j) => j.major == requiredMajor).toList();
  if (exact.isNotEmpty) {
    exact.sort((a, b) => _compareVersion(b.version, a.version));
    return exact.first;
  }
  final newer = pool.where((j) => j.major >= requiredMajor).toList();
  if (newer.isEmpty) return null;
  newer.sort((a, b) => a.major.compareTo(b.major));
  final bestMajor = newer.first.major;
  final sameMajor = newer.where((j) => j.major == bestMajor).toList()
    ..sort((a, b) => _compareVersion(b.version, a.version));
  return sameMajor.first;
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
