/// 皮肤审查的语料审计：拿一批真实皮肤跑像素审查，看误杀率与各项阈值分布。
///
/// 默认读 `D:/MCWorkshop/namemc_raw`（587 张社区皮肤 + 若干非皮肤文件）。
/// 换语料时设环境变量 `SKIN_AUDIT_DIR`；目录不存在就整体跳过，不进 CI 噪音。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/launcher/skin_review.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('语料审计：社区皮肤误杀率', () async {
    final dir = Directory(
      Platform.environment['SKIN_AUDIT_DIR'] ?? 'D:/MCWorkshop/namemc_raw',
    );
    if (!dir.existsSync()) {
      // ignore: avoid_print
      print('SKIP: 语料目录不存在 ${dir.path}');
      return;
    }
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.toLowerCase().endsWith('.png'))
        .where((f) => !f.path.split(Platform.pathSeparator).last.startsWith('_'))
        .toList();

    var ok = 0;
    var fail = 0;
    var skipped = 0;
    final kindCount = <String, int>{};
    final dominant = <double>[];
    final faceShare = <double>[];
    final colors = <int>[];
    final failed = <String>[];

    for (final f in files) {
      SkinReviewReport r;
      try {
        r = await reviewSkinPng(f.readAsBytesSync());
      } catch (_) {
        skipped++; // 老版本 64×32 皮肤、非皮肤图
        continue;
      }
      if (r.pass) {
        ok++;
      } else {
        fail++;
        failed.add('${f.path.split(Platform.pathSeparator).last}: '
            '${r.blocking.map((i) => i.kind).join(',')}');
      }
      for (final i in r.issues) {
        kindCount[i.kind] = (kindCount[i.kind] ?? 0) + 1;
      }
      dominant.add((r.metrics['dominantShare'] as num).toDouble());
      faceShare.add((r.metrics['faceTopShare'] as num).toDouble());
      colors.add(r.metrics['distinctColors'] as int);
    }

    double pct(List<double> v, double q) {
      if (v.isEmpty) return 0;
      final s = [...v]..sort();
      return s[(q * (s.length - 1)).round()];
    }

    // ignore: avoid_print
    print('files=${files.length} ok=$ok fail=$fail skipped=$skipped');
    // ignore: avoid_print
    print('kinds=$kindCount');
    // ignore: avoid_print
    print('dominant p50=${pct(dominant, .5)} p90=${pct(dominant, .9)} '
        'max=${pct(dominant, 1)}');
    // ignore: avoid_print
    print('faceTopShare p50=${pct(faceShare, .5)} p95=${pct(faceShare, .95)}');
    // ignore: avoid_print
    print('failed sample: ${failed.take(12).join(' | ')}');

    // 社区皮肤本来就是「合格的成品」，误杀率必须压住。历史上的坑：
    // 镂空检查查四肢会让细臂皮肤误报近一半（Alex 四肢 UV 窄 1px）。
    final audited = ok + fail;
    if (audited >= 100) {
      expect(fail / audited, lessThan(0.10),
          reason: '审查阈值把太多真实皮肤判红，先看 kinds 里是哪一项在爆');
    }
  }, timeout: const Timeout(Duration(minutes: 10)));

  test('语料审计：内置预设必须判绿', () {
    for (final name in ['超人', '迪迦', '赛罗', '泰罗', '初代奥特曼']) {
      final r = canonicalRecipeFor(name);
      expect(r, isNotNull, reason: '预设 $name 应该存在');
      final rep = reviewRecipe(r!);
      expect(rep.pass, isTrue,
          reason: '预设 $name 被判红：'
              '${rep.blocking.map((i) => '${i.path}/${i.message}').join('；')}');
    }
  });
}
