// 离线跑「配方归一化」，只为验证 eyeShape / pupilStyle 的配额稀释真的落到
// 真实配方上（不进 API、不花钱）。
//
// 用法：
//   $env:RECIPES=build\regen\v3_face.json
//   $env:OUTDIR=build\regen\v3_eye.json
//   flutter test tools/normalize_eye_fields.dart
//
// 输出：OUTDIR 文件名以 .json 结尾则写归一化后的数组；否则写 JSONL 统计。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';

void main() {
  test('归一化后眼轮廓 / 瞳孔分布', () {
    final inPath = Platform.environment['RECIPES'] ?? '';
    final outPath = Platform.environment['OUTDIR'] ?? 'build/regen/eye_norm.json';
    expect(inPath.isNotEmpty, isTrue, reason: '需要 RECIPES');

    final raw = File(inPath).readAsStringSync();
    final list = (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
    final out = <Map<String, dynamic>>[];

    final shapeCounts = <String, int>{};
    final pupilCounts = <String, int>{};
    final eyeStyleCounts = <String, int>{};

    for (final m in list) {
      final wrap = Map<String, dynamic>.from(m);
      final src = (wrap['recipe'] as Map?)?.cast<String, dynamic>() ??
          Map<String, dynamic>.from(m);
      var rec = SkinRecipe.fromJson(src);
      final before = rec.toJson();
      rec = normalizeEnumFields(rec);
      rec = ensurePatternFromDescription(rec, '');
      rec = normalizeRenderFields(rec);
      final after = rec.toJson();
      // v3_*.json 是「任务包装」格式 {name, recipe:{...}}，dump_uv 读 wrap['recipe']，
      // 所以不能把配方摊平写到顶层。
      if (wrap.containsKey('recipe')) {
        wrap['recipe'] = after;
        out.add(wrap);
      } else {
        out.add(after);
      }

      final h = after['head'] as Map<String, dynamic>;
      final eyeStyle = (h['eyeStyle'] ?? '') as String;
      final s = (h['eyeShape'] ?? '') as String;
      final p = (h['pupilStyle'] ?? '') as String;
      eyeStyleCounts[eyeStyle] = (eyeStyleCounts[eyeStyle] ?? 0) + 1;
      if (eyeStyle == 'detailed' || eyeStyle == 'lidded') {
        shapeCounts[s] = (shapeCounts[s] ?? 0) + 1;
      }
      if (eyeStyle == 'detailed') {
        pupilCounts[p] = (pupilCounts[p] ?? 0) + 1;
      }
      final hb = before['head'] as Map<String, dynamic>;
      // ignore: avoid_print
      print('  ${m['name'].toString().padRight(22)} '
          'eye=${eyeStyle.padRight(8)} '
          'shape ${(hb['eyeShape'] ?? '-').toString().padRight(7)}->'
          '${s.padRight(7)} '
          'pupil ${(hb['pupilStyle'] ?? '-').toString().padRight(9)}->$p');
    }

    File(outPath).writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert(out));

    // ignore: avoid_print
    print('--- eyeStyle $eyeStyleCounts');
    // ignore: avoid_print
    print('--- eyeShape(detailed only) $shapeCounts');
    // ignore: avoid_print
    print('--- pupilStyle(detailed only) $pupilCounts');
    // ignore: avoid_print
    print('--- written $outPath (${out.length})');

    // 有 detailed 样本时，形状必须真的被拉开，而不是原样 auto。
    if (shapeCounts.isNotEmpty) {
      final distinct = shapeCounts.keys.where((k) => shapeCounts[k]! > 0).length;
      expect(distinct, greaterThan(1),
          reason: 'eyeShape 没被稀释开：$shapeCounts');
    }
  });
}
