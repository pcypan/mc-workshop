// 真实 jar 的「批量」端到端：直接调用批量页的三段编排 + 长尾，不再用合成样本。
// 用法：flutter pub run tools\long_tail_batch_e2e.dart
import 'dart:io';

import 'package:archive/archive.dart';

import 'package:mc_localizer_flutter/core/batch_localizer.dart';
import 'package:mc_localizer_flutter/core/jar_utils.dart';
import 'package:mc_localizer_flutter/core/localizer.dart';
import 'package:mc_localizer_flutter/core/long_tail_jar.dart';
import 'package:mc_localizer_flutter/core/resource_pack_export.dart';

int pass = 0;
int fail = 0;
void check(String n, bool ok, [String d = '']) {
  if (ok) {
    pass++;
    stdout.writeln('  ✓ $n${d.isEmpty ? '' : ' · $d'}');
  } else {
    fail++;
    stdout.writeln('  ✗ $n${d.isEmpty ? '' : ' · $d'}');
  }
}

void section(String t) => stdout.writeln('\n=== $t ===');

Map<String, String> readJarNames(String path) {
  final a = ZipDecoder().decodeBytes(File(path).readAsBytesSync());
  return {for (final f in a) if (f.isFile) f.name: ''};
}

Future<(Map<String, String>, List<String>)> fake(
  Map<String, String> flat,
) async =>
    (flat.map((k, v) => MapEntry(k, '中：$v')), const <String>[]);

Future<void> main() async {
  final sep = Platform.pathSeparator;
  final root = Directory('build${sep}lt_batch')
    ..createSync(recursive: true);
  // 每次从干净目录起跑：上一次就地模式留下的 .disabled 会污染下一次的资源包断言
  if (root.existsSync()) root.deleteSync(recursive: true);
  root.createSync(recursive: true);
  final modsDir = Directory('${root.path}${sep}mods')..createSync(recursive: true);

  // 真实样本：3 个带手册的 + 2 个普通 mod（只走语言文件）
  const sources = <String>[
    r'D:\MCWorkshop\ProbeInstall\mods\dimdungeons-194-forge-1.20.1.jar',
    r'D:\MCWorkshop\ProbeInstall\mods\irons_spellbooks-1.20.1-3.4.0.9-fix.jar',
    r'D:\MCWorkshop\ProbeInstall\mods\goety-2.5.36.1.jar',
    r'D:\MCWorkshop\ProbeInstall\mods\cull-fewer-leaves-1.1.3+26.1-fabric.jar',
    r'D:\MCWorkshop\downloads\mods\ysm-equipment-render-patch-mc1.20.1-1.0.0.jar',
  ];
  final jars = <String>[];
  for (final s in sources) {
    if (!File(s).existsSync()) {
      stdout.writeln('  跳过（不存在）: $s');
      continue;
    }
    final target = '${modsDir.path}$sep${s.split(sep).last}';
    File(target).writeAsBytesSync(File(s).readAsBytesSync());
    jars.add(target);
  }
  check('准备好真实样本', jars.length >= 3, '${jars.length} 个 jar');

  section('1. 资源包模式（原 jar 必须一个字节不动）');
  final before = {for (final j in jars) j: File(j).readAsBytesSync()};
  final sw = Stopwatch()..start();
  final prep = await prepareBatchJars(jars);
  final prepMs = sw.elapsedMilliseconds;
  final languageTargetCount =
      prep.ok.fold<int>(0, (sum, p) => sum + p.preps.length);
  check('批量准备成功', prep.ok.isNotEmpty,
      '${prep.ok.length} 个 JAR / $languageTargetCount 个语言目标'
      ' / ${prep.errors.length} 跳过 · ${prepMs}ms');
  for (final e in prep.errors.entries) {
    stdout.writeln('    跳过 ${e.key.split(sep).last}: ${e.value}');
  }

  sw.reset();
  final tr = await translateBatchJars(prep.ok, backend: fake);
  final trMs = sw.elapsedMilliseconds;
  check('批量翻译完成（去重生效）', tr.originalTexts >= tr.uniqueTexts,
      '${tr.originalTexts} 条 → 去重 ${tr.uniqueTexts} 条 · ${trMs}ms');

  final items = <ResourcePackExportItem>[];
  final extra = <String, List<int>>{};
  var ltTexts = 0;
  var ltSkippedZh = 0;
  final expectedResourceZhEntries = <String>[];
  sw.reset();
  for (final p in prep.ok) {
    final scan = scanJarLongTail(p.jarPath);
    if (!scan.isEmpty) {
      if (scan.hasPending) {
        final r = await translateJarLongTail(scan, fake, glossary: const {});
        ltTexts += r.appliedTexts;
        extra.addAll(
          applyJarLongTail(scan, writePatchouliIntoJar: false).patchouliEntries,
        );
      } else if (scan.patchouliWithZh > 0) {
        ltSkippedZh++;
      }
    }
    for (var i = 0; i < p.preps.length; i++) {
      final target = p.preps[i];
      expectedResourceZhEntries.add(zhEntryName(target.sourceEntry));
      items.add(ResourcePackExportItem(
        jarPath: p.jarPath,
        prep: target,
        translations: mergedTranslationsForPrep(
          target,
          tr.forTarget(p.jarPath, target.sourceEntry),
        ),
      ));
    }
  }
  final ltMs = sw.elapsedMilliseconds;
  check('长尾：确实有 jar 因官方中文被跳过', ltSkippedZh > 0, '$ltSkippedZh 个');
  check('长尾：译文与手册条目非空', ltTexts > 0 && extra.isNotEmpty,
      '$ltTexts 条 / ${extra.length} 个手册条目 · ${ltMs}ms');

  sw.reset();
  final out = await exportTranslationResourcePack(
    items,
    '${root.path}${sep}batch_pack.zip',
    packFormat: 15,
    extraEntries: extra,
  );
  final expMs = sw.elapsedMilliseconds;
  final names = readJarNames(out.path);
  check('资源包内含 pack.mcmeta', names.containsKey('pack.mcmeta'));
  check('资源包收纳全部语言目标', out.fileCount >= languageTargetCount,
      '${out.fileCount} 个包内文件 · ${out.entryCount} 个语言条目'
      ' · $languageTargetCount 个语言目标');
  final missingResourceZh = expectedResourceZhEntries
      .where((name) => !names.containsKey(name))
      .toList();
  check('资源包包含每个命名空间的 zh_cn 文件', missingResourceZh.isEmpty,
      missingResourceZh.isEmpty
          ? '${expectedResourceZhEntries.length} 个路径全部存在'
          : '缺失：${missingResourceZh.take(5).join(', ')}');
  check('资源包内含手册 zh_cn', names.keys.any((k) => k.contains('patchouli_books') && k.contains('/zh_cn/')),
      '${names.keys.where((k) => k.contains('/zh_cn/')).length} 个 zh_cn 条目');
  var unchanged = 0;
  for (final j in jars) {
    if (_same(before[j]!, File(j).readAsBytesSync())) unchanged++;
  }
  check('资源包模式：所有原 jar 字节未变', unchanged == jars.length,
      '$unchanged/${jars.length}');
  check('资源包模式：没有 .disabled', jars.every((j) => !File('$j.disabled').existsSync()));
  stdout.writeln('  导出耗时 ${expMs}ms · 包体 ${(File(out.path).lengthSync() / 1024 / 1024).toStringAsFixed(2)}MB');

  section('2. 就地模式（写回 jar + .disabled 备份）');
  sw.reset();
  var packedOk = 0;
  for (final p in prep.ok) {
    final mergedByPrep = [
      for (final target in p.preps)
        mergedTranslationsForPrep(
          target,
          tr.forTarget(p.jarPath, target.sourceEntry),
        ),
    ];
    await packLocalizationTargets(
      p.jarPath,
      p.preps,
      mergedByPrep,
      inPlace: true,
    );
    final scan = scanJarLongTail(p.jarPath);
    if (scan.hasPending) {
      await translateJarLongTail(scan, fake, glossary: const {});
    }
    final ap = applyJarLongTail(scan, writePatchouliIntoJar: true);
    final entries = readJarNames(p.jarPath);
    final expectedZhEntries =
        p.preps.map((target) => zhEntryName(target.sourceEntry)).toList();
    final missingZh = expectedZhEntries
        .where((name) => !entries.containsKey(name))
        .toList();
    final hasAllZhLang = missingZh.isEmpty;
    final hasBookZh = entries.keys.any((k) => k.contains('/zh_cn/'));
    final needBook = scan.hasPatchouli && scan.patchouliWithZh < scan.patchouliFiles;
    if (hasAllZhLang && (!needBook || hasBookZh) && ap.warnings.isEmpty) packedOk++;
    if (missingZh.isNotEmpty) {
      stdout.writeln(
          '    缺少语言文件 ${p.jarPath.split(sep).last}: '
          '${missingZh.take(5).join(', ')}');
    }
    if (ap.warnings.isNotEmpty) {
      stdout.writeln('    警告 ${p.jarPath.split(sep).last}: ${ap.warnings.first}');
    }
  }
  final inPlaceMs = sw.elapsedMilliseconds;
  check('就地模式：每个 jar 都有 zh_cn 语言文件（手册按需）',
      packedOk == prep.ok.length, '$packedOk/${prep.ok.length} · ${inPlaceMs}ms');
  check('就地模式：每个 jar 都留了 .disabled',
      jars.where((j) => prep.ok.any((p) => p.jarPath == j)).every((j) => File('$j.disabled').existsSync()));

  section('3. 重复执行（第二次应几乎全是跳过）');
  sw.reset();
  final prep2 = await prepareBatchJars(jars);
  var allSkip = true;
  var remainingTargets = 0;
  for (final p in prep2.ok) {
    for (final target in p.preps) {
      if (target.remaining.isNotEmpty) {
        allSkip = false;
        remainingTargets++;
      }
    }
  }
  final scanPending = jars
      .map((j) => scanJarLongTail(j))
      .where((s) => s.hasPending)
      .length;
  check('语言文件无新待译', allSkip,
      '${prep2.ok.length} 个 JAR / $remainingTargets 个仍有待译目标'
      ' · ${sw.elapsedMilliseconds}ms');
  check('长尾无新待译', scanPending == 0, '$scanPending 个仍有待译');

  section('汇总');
  stdout.writeln('通过 $pass 项，失败 $fail 项');
  exitCode = fail == 0 ? 0 : 1;
}

bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
