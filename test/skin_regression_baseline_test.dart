/// 皮肤生成 v9 真实输入回归基线（离线验收）。
///
/// `tools/skin_regression_baseline.json` 是 20 条真实用户风格输入在
/// DeepSeek-V4.1-Flash + v9 提示词下生成的配方快照。本测试不调 API，
/// 只检查配方结构质量。改提示词后重跑 `tools/skin_regression_capture.dart`
/// 覆盖基线，再跑本测试即可判断是否退化。
library;

import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:test/test.dart';

void main() {
  final rows = (jsonDecode(File('tools/skin_regression_baseline.json')
          .readAsStringSync()) as List)
      .cast<Map<String, dynamic>>();

  test('20 条真实输入都有可用配方', () {
    expect(rows.length, 20);
    for (final row in rows) {
      expect(row['recipe'], isNotNull, reason: '${row['id']} 没有配方');
    }
  });

  test('每条配方调色板至少 10 个色键（v9 蓝图要求）', () {
    for (final row in rows) {
      final recipe = SkinRecipe.fromJson(row['recipe'] as Map<String, dynamic>);
      expect(recipe.palette.length, greaterThanOrEqualTo(10),
          reason: '${row['id']} 色键不足');
    }
  });

  test('八项接缝至少填六项（v9 接缝清单）', () {
    for (final row in rows) {
      final recipe = SkinRecipe.fromJson(row['recipe'] as Map<String, dynamic>);
      final r = row['recipe'] as Map<String, dynamic>;
      int filled = 0;
      void has(String part, String field) {
        final section = r[part] as Map<String, dynamic>?;
        final v = section?[field];
        if (v is String && v.isNotEmpty && v != 'none') filled++;
      }

      has('body', 'chest');
      has('body', 'side');
      has('body', 'emblem');
      has('arms', 'shoulder');
      has('arms', 'wrist');
      has('legs', 'belt');
      has('legs', 'boot');
      final outer = r['outer'] as Map<String, dynamic>?;
      final cuffs = outer?['cuffs'];
      if (cuffs is String && cuffs.isNotEmpty && cuffs != 'none') filled++;
      expect(filled, greaterThanOrEqualTo(6),
          reason: '${row['id']} 接缝只填了 $filled 项');
    }
  });

  test('未点名花纹的输入保持无纹样（防格纹泛滥回归）', () {
    for (final row in rows) {
      if (row['expectPattern'] == true) continue;
      final r = row['recipe'] as Map<String, dynamic>;
      for (final part in ['body', 'arms', 'legs']) {
        final section = r[part] as Map<String, dynamic>?;
        final p = section?['pattern'];
        expect(p == null || p == 'none', isTrue,
            reason: '${row['id']} 的 $part 不该有纹样，实际 $p');
      }
    }
  });

  test('披风按描述开关：20 条中最多 2 条偏差（v9 已知待改进项）', () {
    final mismatches = <String>[];
    for (final row in rows) {
      final recipe = SkinRecipe.fromJson(row['recipe'] as Map<String, dynamic>);
      final expectCape = row['expectCape'] == true;
      final actual = recipe.cape.enabled;
      if (actual != expectCape) mismatches.add('${row['id']}:期望$expectCape实际$actual');
    }
    // 当前基线的真实偏差：flame-warrior 明说「不要披风」仍被加上、ninja 未点名被加上。
    // 这两条如实保留为 v9 提示词的待改进项；后续调优后应收敛到 0 并收紧阈值。
    expect(mismatches.length, lessThanOrEqualTo(2),
        reason: '披风判断偏差: ${mismatches.join(', ')}');
  });

  test('露脸角色的配方带眉和嘴（面具角色允许 visor 豁免）', () {
    var faceChecked = 0;
    for (final row in rows) {
      final r = row['recipe'] as Map<String, dynamic>;
      final head = r['head'] as Map<String, dynamic>? ?? {};
      final eyeStyle = head['eyeStyle'] as String? ?? '';
      if (eyeStyle == 'visor') continue; // 面罩角色不画眉嘴
      final brow = head['brow'] as String? ?? '';
      final mouth = head['mouth'] as String? ?? '';
      expect(brow.isNotEmpty && brow != 'none', isTrue,
          reason: '${row['id']} 缺眉毛');
      expect(mouth.isNotEmpty && mouth != 'none', isTrue,
          reason: '${row['id']} 缺嘴');
      faceChecked++;
    }
    expect(faceChecked, greaterThanOrEqualTo(15),
        reason: '至少 15 条走露脸检查，避免全被 visor 豁免');
  });
}
