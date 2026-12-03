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
