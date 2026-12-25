// 整合包内「可安全回写」的硬编码文案批量汉化。
//
// 资源包只能覆盖 lang 文件里的键；模组列表里的描述（mods.toml）、内置资源包
// 的名字与简介（pack.mcmeta）、jar 内自带的 snbt 与脚本提示都写死在 jar 里，
// 只能改文件本身。本文件把这批文本并入整合包一键汉化流水线，范围刻意收窄：
//
//   · 只动 json / toml / snbt / script 四类文本；
//   · **不碰** class 常量池（字节码改写风险高，只由硬编码页单独报告）；
//   · 每次写回前强制备份原版为 `xxx.jar.disabled`（与单文件汉化口径一致）。
import 'dart:io';

import 'hardcoded_scan.dart';
import 'glossary.dart' show applyGlossary;
import 'jar_utils.dart' show hasSignature;

/// 整合包里可以「整句替换、不影响加载」的文本类型。
///
/// 这几类是数据文件，改动只是字符串内容；class 常量池不在其列。
const Set<HardcodedKind> kPackSafeHardcodedKinds = {
  HardcodedKind.json,
  HardcodedKind.toml,
  HardcodedKind.snbt,
  HardcodedKind.script,
};

/// 批量结果。
class ModpackHardcodedResult {
  /// 实际被改写的 jar 数。
  final int jars;

  /// 命中处数（同一句出现多次各算一处）。
  final int hits;

  /// 改写处数。
  final int translated;

  /// jar 内被改写的文件数。
  final int filesModified;

  /// 只报告、未改写的条目数（class 常量池，按设计跳过）。
  final int skipped;

  /// 因 jar 带签名而跳过写回的 jar 数（非失败；文案保持英文）。
  final int signedSkipped;

  final List<String> warnings;

  const ModpackHardcodedResult({
    this.jars = 0,
    this.hits = 0,
    this.translated = 0,
    this.filesModified = 0,
    this.skipped = 0,
    this.signedSkipped = 0,
    this.warnings = const [],
  });

  bool get isEmpty => translated == 0;

  String get label => translated == 0
      ? '无模组元数据文案'
      : '模组元数据 $jars 个包 · $translated 处';
}

/// 扫描 [modsDir] 下所有 jar，把可回写的硬编码英文译成中文并原地写回。
///
/// [backend] 与语言文件翻译共用同一个后端，因此配额、缓存、术语库行为一致。
/// 词库已收录的句子直接命中，不消耗后端配额。
Future<ModpackHardcodedResult> applyModpackHardcodedTexts({
  required String modsDir,
  required Future<(Map<String, String>, List<String>)> Function(
    Map<String, String>,
  ) backend,
  Map<String, String> glossary = const {},
  HardcodedScanOptions? options,

  /// 每个 jar 开始处理时的回调：(已处理数, 总数, jar 文件名)。
  void Function(int done, int total, String name)? onJar,
}) async {
  final dir = Directory(modsDir);
  if (!dir.existsSync()) return const ModpackHardcodedResult();

  final jars = dir
      .listSync()
      .whereType<File>()
      .where((f) {
        final n = f.path.toLowerCase();
        return n.endsWith('.jar');
      })
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));

  final opt = options ?? (HardcodedScanOptions()..scanClassConstants = false);
  final warnings = <String>[];
  var jarCount = 0, hits = 0, translated = 0, files = 0, skipped = 0;
  var signedSkipped = 0;
  var done = 0;

  // 第一遍：只扫描 + 汇总所有待译文本。旧实现逐 jar `await` 调后端，
  // 336 个 jar 就是 336 次串行请求（实测 ~2 小时）；这里合并成一次后端调用，
  // 由后端内部按 token 切批 + maxWorkers 并发，写完再逐 jar 回写。
  final plans = <(File, String, List<HardcodedHit>)>[];
  var scannedJars = 0;
  for (final jar in jars) {
    scannedJars++;
    if (scannedJars % 20 == 0) {
      await Future<void>.delayed(Duration.zero);
    }
    final name = jar.path.split(Platform.pathSeparator).last;
    final scan = scanHardcoded(jar.path, options: opt);
    if (!scan.ok) {
      warnings.add('$name：扫描失败（${scan.msg}）');
      continue;
    }
    skipped += scan.reportOnlyCount;
    final selected = scan.hits
        .where((h) => h.canRewrite && kPackSafeHardcodedKinds.contains(h.kind))
        .toList();
    if (selected.isEmpty) continue;
    // 签名 jar 一律不写回，提前跳过还能省掉它的翻译请求。
    if (hasSignature(jar.path)) {
      signedSkipped++;
      skipped += selected.length;
      warnings.add('$name：$name 带签名，已跳过元数据写回（原 jar 未改动）');
      continue;
    }
    plans.add((jar, name, selected));
  }

  if (plans.isNotEmpty) {
    final flat = <String, String>{};
    for (final (_, _, selected) in plans) {
      for (final h in selected) {
        flat[h.source] = h.source;
      }
    }
    final (prefilled, remaining) = applyGlossary(flat, glossary);
    final translations = <String, String>{...prefilled};
    if (remaining.isNotEmpty) {
      try {
        final (tr, backendWarnings) = await backend(remaining);
        translations.addAll(tr);
        warnings.addAll(backendWarnings);
      } catch (e) {
        warnings.add('模组元数据翻译调用失败：$e');
      }
    }

    // 第二遍：逐 jar 校验并原子改写（本地 IO，毫秒级），逐个上报进度。
    for (final (jar, name, selected) in plans) {
      done++;
      onJar?.call(done, plans.length, name);
      // 让出事件循环一帧，界面才能刷新写回进度（同步改写本身很快）。
      await Future<void>.delayed(Duration.zero);
      final r = applyHardcodedRewrites(
        jar.path,
        selected,
        translations,
        glossary: glossary,
        createBackup: true,
      );
      if (!r.ok) {
        // 只有「jar 带签名」才是预期的跳过分支（文案保持英文、不碰字节），
        // 单独计数并记一条提示；读取/写回/备份失败必须照实报出来，
        // 不能混进跳过里让用户以为「安全跳过了」。
        if (r.signed) {
          signedSkipped++;
          skipped += selected.length;
          warnings.add('$name：$name 带签名，已跳过元数据写回（原 jar 未改动）');
        } else {
          warnings.add('$name：${r.msg}');
          skipped += selected.length;
        }
        continue;
      }
      if (r.translated == 0) continue;
      jarCount++;
      hits += selected.length;
      translated += r.translated;
      files += r.filesModified;
      warnings.addAll(r.warns.take(2).map((w) => '$name：$w'));
    }
  }

  return ModpackHardcodedResult(
    jars: jarCount,
    hits: hits,
    translated: translated,
    filesModified: files,
    skipped: skipped,
    signedSkipped: signedSkipped,
    warnings: warnings,
  );
}
