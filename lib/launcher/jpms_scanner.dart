/// JPMS 模块冲突定位：扫描 mods 目录里"内嵌了 net/minecraft 类"的 jar。
///
/// 背景：Forge 1.17+ 用 JPMS 启动，若某个 mod 的 jar 里带了 `net/minecraft/...`
/// 的类或 `module-info.class` 并导出同名包，JVM 在模块解析阶段就会抛
/// `java.lang.module.ResolutionException`，早于 Forge 加载 mod，崩得莫名其妙。
/// 这类 jar 多数是被汉化流程改写时把游戏类一起打进去的。
///
/// 设计：
/// - 只读 zip 中央目录拿条目名，**不解压任何内容**（179 个 mod 也很快）；
/// - 三重证据：内嵌 net/minecraft 类 / module-info.class / 日志里的模块名
///   与 jar 文件名匹配；按证据强度排序，第一个基本就是元凶；
/// - 纯 Dart + Isolate.run，不捕获 UI 对象。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';

/// 单个可疑 jar 的扫描结果。
class JpmsSuspect {
  final String path;
  final String fileName;

  /// jar 内 `net/minecraft/...class` 条目数量。
  final int minecraftClassCount;

  /// 前若干个冲突类路径（供 UI 展示，避免列表过长）。
  final List<String> sampleClasses;

  /// 是否带 module-info.class（JPMS 显式模块声明）。
  final bool hasModuleInfo;

  /// jar 文件名是否与日志里报出的冲突模块名匹配。
  final bool moduleNameMatch;

  /// 是否为 .jar.disabled（未启用，仅作参考）。
  final bool disabled;

  const JpmsSuspect({
    required this.path,
    required this.fileName,
    required this.minecraftClassCount,
    required this.sampleClasses,
    required this.hasModuleInfo,
    required this.moduleNameMatch,
    required this.disabled,
  });

  /// 证据权重：模块名匹配 > 内嵌 MC 类；module-info 只作附加加权。
  /// 排序时数值大的在前；同权重下类名多的在前。
  int get score =>
      (moduleNameMatch ? 100 : 0) +
      (minecraftClassCount > 0 ? 20 : 0) +
      (hasModuleInfo ? 5 : 0);

  /// 供 UI 直接显示的一行说明。
  String get summary {
    final parts = <String>[];
    if (minecraftClassCount > 0) parts.add('内嵌 $minecraftClassCount 个 net/minecraft 类');
    if (hasModuleInfo) parts.add('含 module-info');
    if (moduleNameMatch) parts.add('模块名与日志匹配');
    if (disabled) parts.add('已禁用');
    return parts.isEmpty ? '未发现明显特征' : parts.join(' · ');
  }
}

/// 把模块名 / 文件名规范化用于宽松匹配：
/// 小写、只留字母数字，这样 `xxx_1.20_1` 能匹配 `xxx-1.20.1.jar`。
String normalizeModuleToken(String raw) =>
    raw.toLowerCase().replaceAll(RegExp(r'[^a-z0-9]'), '');

bool _tokenMatches(String moduleName, String fileName) {
  final a = normalizeModuleToken(moduleName);
  final b = normalizeModuleToken(fileName);
  if (a.isEmpty || b.isEmpty) return false;
  if (a == b || a.contains(b) || b.contains(a)) return true;
  // 自动模块名常去掉版本段，取双方公共前缀（>=6 字符）作为兜底。
  var n = 0;
  while (n < a.length && n < b.length && a[n] == b[n]) {
    n++;
  }
  return n >= 6;
}

/// 扫描 mods 目录，返回按可疑度降序排列的 jar 列表。
///
/// [moduleHints] 是 JPMS 日志里报出的冲突模块名，可为空；只用于加权排序，
/// 不影响"是否可疑"的判定——内嵌 net/minecraft 类本身就是强证据。
List<JpmsSuspect> scanJpmsSuspects(
  String modsDir, {
  List<String> moduleHints = const [],
  int sampleLimit = 5,
}) {
  final dir = Directory(modsDir);
  if (!dir.existsSync()) return const [];
  final hints = moduleHints.where((s) => s.trim().isNotEmpty).toList();
  final out = <JpmsSuspect>[];

  for (final entity in dir.listSync(followLinks: false)) {
    if (entity is! File) continue;
    final name = entity.path.split(Platform.pathSeparator).last;
    final lower = name.toLowerCase();
    final disabled = lower.endsWith('.jar.disabled');
    if (!lower.endsWith('.jar') && !disabled) continue;

    InputFileStream? input;
    try {
      input = InputFileStream(entity.path);
      // latin1 容错与 mod_manager 一致：中文整合包的 jar 文件名可能是 GBK。
      final archive = ZipDecoder(filenameEncoding: latin1).decodeStream(input);
      final classes = <String>[];
      var classCount = 0;
      var hasModuleInfo = false;
      for (final f in archive.files) {
        if (!f.isFile) continue;
        final entry = f.name.replaceAll('\\', '/');
        final entryLower = entry.toLowerCase();
        if (entryLower == 'module-info.class' ||
            entryLower.endsWith('/module-info.class')) {
          hasModuleInfo = true;
          continue;
        }
        if (!entryLower.startsWith('net/minecraft/')) continue;
        if (!entryLower.endsWith('.class')) continue;
        classCount++;
        if (classes.length < sampleLimit) classes.add(entry);
      }
      final match = hints.any((h) => _tokenMatches(h, name));
      // 单独 module-info 是正常模块化 mod，不算可疑；必须同时有内嵌游戏类，
      // 或文件名与日志报出的冲突模块名匹配，才列入结果。
      if (classCount == 0 && !match) continue;
      out.add(JpmsSuspect(
        path: entity.path,
        fileName: name,
        minecraftClassCount: classCount,
        sampleClasses: classes,
        hasModuleInfo: hasModuleInfo,
        moduleNameMatch: match,
        disabled: disabled,
      ));
    } catch (_) {
      // 坏 jar / 被占用的文件跳过，不让它中断整次扫描。
      continue;
    } finally {
      input?.close();
    }
  }

  out.sort((a, b) {
    final s = b.score.compareTo(a.score);
    if (s != 0) return s;
    final c = b.minecraftClassCount.compareTo(a.minecraftClassCount);
    if (c != 0) return c;
    return a.fileName.toLowerCase().compareTo(b.fileName.toLowerCase());
  });
  return out;
}

/// 在独立 isolate 里扫描，避免大整合包读中央目录时卡住 UI。
///
/// 闭包只捕获 [modsDir] / [moduleHints]（均为可发送对象），不捕获 State。
Future<List<JpmsSuspect>> scanJpmsSuspectsInIsolate(
  String modsDir,
  List<String> moduleHints,
) => Isolate.run(() => scanJpmsSuspects(modsDir, moduleHints: moduleHints));

/// 一个「声称提供 Minecraft 包」的 jar（版本 jar / client-extra / 冒名 mod）。
///
/// 与 [JpmsSuspect] 的区别：那个只看 mods 里谁内嵌了游戏类，是「猜」；
/// 这个把实例目录、`libraries/net/minecraft` 和 mods 一起看，直接回答
/// 「模块图上到底有几份 Minecraft」，能分辨「两份客户端 jar 重复」
/// 和「某个 mod 冒名」——这两种处置方式完全不同。
class JpmsProvider {
  final String path;
  final String fileName;

  /// `versions` / `libraries` / `mods`
  final String origin;

  /// jar 内 `net/minecraft/...class` 条目数量。
  final int minecraftClassCount;

  /// 是否带 module-info.class（显式模块声明）。
  final bool hasModuleInfo;

  /// MANIFEST.MF 里的 `Automatic-Module-Name`，没有则为空。
  /// 这是「谁自称 minecraft」最直接的证据。
  final String declaredModule;

  final List<String> sampleClasses;
  final bool disabled;

  const JpmsProvider({
    required this.path,
    required this.fileName,
    required this.origin,
    required this.minecraftClassCount,
    required this.hasModuleInfo,
    required this.declaredModule,
    required this.sampleClasses,
    required this.disabled,
  });

  /// 是否与日志里报出的某个模块名对得上。
  bool matchesModule(List<String> hints) {
    if (hints.isEmpty) return false;
    if (declaredModule.isNotEmpty &&
        hints.any((h) => normalizeModuleToken(h) ==
            normalizeModuleToken(declaredModule))) {
      return true;
    }
    return hints.any((h) => _tokenMatches(h, fileName) ||
        (declaredModule.isNotEmpty && _tokenMatches(h, declaredModule)));
  }

  String get originLabel => switch (origin) {
        'versions' => '版本目录',
        'libraries' => 'libraries',
        'modulePath' => '启动参数 -p',
        _ => 'mods',
      };

  String get summary {
    final parts = <String>[];
    if (declaredModule.isNotEmpty) parts.add('声明模块名 $declaredModule');
    if (minecraftClassCount > 0) parts.add('内嵌 $minecraftClassCount 个 net/minecraft 类');
    if (hasModuleInfo) parts.add('含 module-info');
    if (disabled) parts.add('已禁用');
    return parts.isEmpty ? '未发现明显特征' : parts.join(' · ');
  }
}

/// 扫出实例里所有「提供 net/minecraft 包」的 jar，按「版本目录 → libraries → mods」
/// 归组，组内按内嵌类数量降序。
///
/// [instanceDir] 是 `versions/<实例名>`；[root] 是游戏根（`.minecraft`）。
/// 只读中央目录与一条 MANIFEST.MF，不解压其它内容。
List<JpmsProvider> scanJpmsProviders({
  required String instanceDir,
  required String root,
  String mcVersion = '',
  String modsDir = '',
  List<String> moduleHints = const [],
  int sampleLimit = 3,
}) {
  final candidates = <String, String>{}; // path -> origin（同路径只留一次）
  final sep = Platform.pathSeparator;

  void addJarsIn(String dir, String origin, {int depth = 0}) {
    final d = Directory(dir);
    if (!d.existsSync()) return;
    List<FileSystemEntity> entries;
    try {
      entries = d.listSync(followLinks: false);
    } catch (_) {
      return;
    }
    for (final e in entries) {
      final name = e.path.split(RegExp(r'[\\/]')).last;
      final lower = name.toLowerCase();
      if (e is File && (lower.endsWith('.jar') || lower.endsWith('.jar.disabled'))) {
        candidates.putIfAbsent(e.path, () => origin);
      } else if (e is Directory && depth > 0) {
        addJarsIn(e.path, origin, depth: depth - 1);
      }
    }
  }

  // 版本目录：实例自己的 jar（含整合包塞进来的副本）
  addJarsIn(instanceDir, 'versions');
  // 同 MC 版本的原版目录：与实例目录不同时也要看，这里最容易出现「两份」
  if (mcVersion.trim().isNotEmpty) {
    final vanilla = '$root${sep}versions$sep${mcVersion.trim()}';
    if (Directory(vanilla).existsSync() &&
        Directory(vanilla).absolute.path != Directory(instanceDir).absolute.path) {
      addJarsIn(vanilla, 'versions');
    }
  }
  // MC 自身的库目录：client.jar / client-extra.jar 都在这里
  addJarsIn('$root${sep}libraries${sep}net${sep}minecraft', 'libraries', depth: 4);
  if (modsDir.trim().isNotEmpty) addJarsIn(modsDir.trim(), 'mods');

  final out = <JpmsProvider>[];
  for (final entry in candidates.entries) {
    final path = entry.key;
    final origin = entry.value;
    final name = path.split(RegExp(r'[\\/]')).last;
    final disabled = name.toLowerCase().endsWith('.jar.disabled');

    try {
      final info = _readJarInfo(path, sampleLimit: sampleLimit);
      final hintMatch = moduleHints.any((h) =>
          (info.declaredModule.isNotEmpty &&
              normalizeModuleToken(h) ==
                  normalizeModuleToken(info.declaredModule)) ||
          _tokenMatches(h, name));
      // 无关 jar 不进结果：既没有游戏类、也没声明模块名、也对不上日志的模块。
      if (info.minecraftClassCount == 0 &&
          !info.hasModuleInfo &&
          info.declaredModule.isEmpty &&
          !hintMatch) {
        continue;
      }
      out.add(JpmsProvider(
        path: path,
        fileName: name,
        origin: origin,
        minecraftClassCount: info.minecraftClassCount,
        hasModuleInfo: info.hasModuleInfo,
        declaredModule: info.declaredModule,
        sampleClasses: info.sampleClasses,
        disabled: disabled,
      ));
    } catch (_) {
      continue;
    }
  }

  const order = {'versions': 0, 'libraries': 1, 'mods': 2};
  out.sort((a, b) {
    final o = (order[a.origin] ?? 9).compareTo(order[b.origin] ?? 9);
    if (o != 0) return o;
    final c = b.minecraftClassCount.compareTo(a.minecraftClassCount);
    if (c != 0) return c;
    return a.fileName.toLowerCase().compareTo(b.fileName.toLowerCase());
  });
  return out;
}

/// isolate 版本：参数全是可发送的字符串 / 列表。
Future<List<JpmsProvider>> scanJpmsProvidersInIsolate({
  required String instanceDir,
  required String root,
  String mcVersion = '',
  String modsDir = '',
  List<String> moduleHints = const [],
}) =>
    Isolate.run(() => scanJpmsProviders(
          instanceDir: instanceDir,
          root: root,
          mcVersion: mcVersion,
          modsDir: modsDir,
          moduleHints: moduleHints,
        ));

/// 单个 jar 的关键特征。
class _JarInfo {
  final int minecraftClassCount;
  final bool hasModuleInfo;
  final String declaredModule;
  final List<String> sampleClasses;
  const _JarInfo(
    this.minecraftClassCount,
    this.hasModuleInfo,
    this.declaredModule,
    this.sampleClasses,
  );
}

/// 读中央目录 + 一条 MANIFEST.MF；坏 jar 直接抛给调用方跳过。
_JarInfo _readJarInfo(String path, {int sampleLimit = 3}) {
  final input = InputFileStream(path);
  try {
    final archive = ZipDecoder(filenameEncoding: latin1).decodeStream(input);
    final classes = <String>[];
    var classCount = 0;
    var hasModuleInfo = false;
    var manifest = '';
    for (final f in archive.files) {
      if (!f.isFile) continue;
      final entryName = f.name.replaceAll('\\', '/');
      final entryLower = entryName.toLowerCase();
      if (entryLower == 'meta-inf/manifest.mf') {
        try {
          manifest = utf8.decode(f.content.toList(), allowMalformed: true);
        } catch (_) {}
        continue;
      }
      if (entryLower == 'module-info.class' ||
          entryLower.endsWith('/module-info.class')) {
        hasModuleInfo = true;
        continue;
      }
      if (!entryLower.startsWith('net/minecraft/')) continue;
      if (!entryLower.endsWith('.class')) continue;
      classCount++;
      if (classes.length < sampleLimit) classes.add(entryName);
    }
    var declared = '';
    if (manifest.isNotEmpty) {
      declared = RegExp(
        r'Automatic-Module-Name:\s*([^\r\n]+)',
        caseSensitive: false,
      ).firstMatch(manifest)?.group(1)?.trim() ??
          '';
    }
    return _JarInfo(classCount, hasModuleInfo, declared, classes);
  } finally {
    input.close();
  }
}

/// 从本次启动的 JVM 参数里挑出挂在模块路径上的 jar。
///
/// JPMS 冲突只发生在 module path 上的具名/自动模块之间；classpath 里的 jar
/// 属于 unnamed module，根本不参与解析。所以核对冲突来源时只看 `-p`
/// 就够，而且这是「本次真的加载了哪几个 jar」的实锤，不需要猜目录。
List<String> modulePathJarsFromJvmArgs(List<String> args) {
  final sep = Platform.isWindows ? ';' : ':';
  final out = <String>[];
  void take(String value) {
    for (final part in value.split(sep)) {
      final p = part.trim();
      if (!p.toLowerCase().endsWith('.jar')) continue;
      out.add(p);
    }
  }

  const flags = {'-p', '--module-path', '--upgrade-module-path'};
  for (var i = 0; i < args.length; i++) {
    final a = args[i].trim();
    if (flags.contains(a)) {
      if (i + 1 < args.length) {
        i++;
        take(args[i]);
      }
      continue;
    }
    for (final f in flags) {
      final prefix = '$f=';
      if (a.startsWith(prefix)) {
        take(a.substring(prefix.length));
        break;
      }
    }
  }
  // 去重但保留顺序（同一 jar 被重复挂载时只查一次）。
  final seen = <String>{};
  return [
    for (final p in out)
      if (seen.add(p.toLowerCase())) p,
  ];
}

/// 只看这次启动真正挂到模块路径上的 jar，判断谁提供 Minecraft。
///
/// 比扫目录准：目录里可能躺着别的整合包的历史版本客户端（`client-1.16.5-srg.jar`
/// 之类），它们没进 `-p` 就不会冲突，扫目录会把它们误算成「两份客户端」。
List<JpmsProvider> scanJpmsProvidersFromArgs(
  List<String> jvmArgs, {
  List<String> moduleHints = const [],
  int sampleLimit = 3,
}) {
  final out = <JpmsProvider>[];
  for (final path in modulePathJarsFromJvmArgs(jvmArgs)) {
    if (!File(path).existsSync()) continue;
    final name = path.split(RegExp(r'[\\/]')).last;
    try {
      final info = _readJarInfo(path, sampleLimit: sampleLimit);
      final hintMatch = moduleHints.any((h) =>
          (info.declaredModule.isNotEmpty &&
              normalizeModuleToken(h) ==
                  normalizeModuleToken(info.declaredModule)) ||
          _tokenMatches(h, name));
      if (info.minecraftClassCount == 0 &&
          !info.hasModuleInfo &&
          info.declaredModule.isEmpty &&
          !hintMatch) {
        continue;
      }
      out.add(JpmsProvider(
        path: path,
        fileName: name,
        origin: 'modulePath',
        minecraftClassCount: info.minecraftClassCount,
        hasModuleInfo: info.hasModuleInfo,
        declaredModule: info.declaredModule,
        sampleClasses: info.sampleClasses,
        disabled: name.toLowerCase().endsWith('.jar.disabled'),
      ));
    } catch (_) {
      continue;
    }
  }
  out.sort((a, b) {
    final c = b.minecraftClassCount.compareTo(a.minecraftClassCount);
    if (c != 0) return c;
    return a.fileName.toLowerCase().compareTo(b.fileName.toLowerCase());
  });
  return out;
}

/// isolate 版本。
Future<List<JpmsProvider>> scanJpmsProvidersFromArgsInIsolate(
  List<String> jvmArgs,
  List<String> moduleHints,
) =>
    Isolate.run(
      () => scanJpmsProvidersFromArgs(jvmArgs, moduleHints: moduleHints),
    );
