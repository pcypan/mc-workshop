/// 皮肤生成埋点的单元测试。
///
/// 重点验证两件事：
/// 1. `detectFieldGaps` 的判定口径与 `normalizeRenderFields` 的补全逻辑一致——
///    口径不一致的话，统计出来的「缺失率」就是假的，据此调整决策槽会南辕北辙。
/// 2. `SkinGenLogSink` 在任何异常下都不抛（埋点绝不能让生成流程崩）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/core/diagnostics/skin_gen_diagnostics.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';

/// 一个「模型什么都没给」的最小配方：只有调色板和角色名。
SkinRecipe _bare() => SkinRecipe.fromJson({
      'name': 'Bare',
      'palette': {
        'base': '#808080',
        'dark': '#404040',
        'light': '#C0C0C0',
        'accent': '#FF0000',
        'accent2': '#00FF00',
        'eye': '#101010',
        'glow': '#FFFF00',
        'trim': '#202020',
        'skin': '#E8BD93',
      },
    });

SkinRecipe _withField(String key, Object value) {
  final json = _bare().toJson();
  if (key.contains('.')) {
    final parts = key.split('.');
    (json[parts[0]] as Map<String, dynamic>)[parts[1]] = value;
  } else {
    json[key] = value;
  }
  return SkinRecipe.fromJson(json);
}

void main() {
  group('detectFieldGaps 判定口径', () {
    test('完全空配方：能测到的缺失字段全部抓出来', () {
      final raw = _bare();
      final normalized = _withField('shading', 'ramp');
      final gaps = detectFieldGaps(raw, normalized);

      expect(gaps, contains(SkinFieldGap.shading));
      expect(gaps, contains(SkinFieldGap.bodyBase));
      expect(gaps, contains(SkinFieldGap.armsBase));
      expect(gaps, contains(SkinFieldGap.legsBase));
    });

    test('trimOutline 是已知盲区：默认 true，判不出「模型没给」', () {
      // RecipeOuter.trimOutline 默认值就是 true（skin_recipe.dart:373），
      // 缺失字段被默认值填上，和模型真写了 true 无法区分。
      // 这条测试把这个限制钉住，防止以后有人误以为埋点能测到它。
      final gaps = detectFieldGaps(_bare(), _withField('shading', 'ramp'));
      expect(gaps, isNot(contains(SkinFieldGap.trimOutline)));
    });

    test("body.base='skin' 是真实决策，不能算缺失", () {
      // Emberfist Fighter 就是裸露上身，把 base 写成 skin。
      // 若把它统计成「模型漏字段」，就会误导人去改提示词。
      final raw = _withField('body.base', 'skin');
      final gaps = detectFieldGaps(raw, raw);
      expect(gaps, isNot(contains(SkinFieldGap.bodyBase)));
    });

    test("base 写成占位符 'base' 算缺失", () {
      final raw = _withField('arms.base', 'base');
      final gaps = detectFieldGaps(raw, raw);
      expect(gaps, contains(SkinFieldGap.armsBase));
    });

    test('已给 shading=ramp 与 trimOutline=true 时不再报缺失', () {
      var raw = _withField('shading', 'ramp');
      final json = raw.toJson();
      (json['outer'] as Map<String, dynamic>)['trimOutline'] = true;
      raw = SkinRecipe.fromJson(json);

      final gaps = detectFieldGaps(raw, raw);
      expect(gaps, isNot(contains(SkinFieldGap.shading)));
      expect(gaps, isNot(contains(SkinFieldGap.trimOutline)));
    });

    test('未启纹样时不检查 patternColor（否则会把普通角色全记成缺失）', () {
      final raw = _bare();
      final gaps = detectFieldGaps(raw, _withField('shading', 'ramp'));
      expect(gaps, isNot(contains(SkinFieldGap.patternColor)));
    });

    test('纹样被本地清空后，不再判 patternColor（这是真踩过的坑）', () {
      // 实际链路里 `ensurePatternFromDescription` 会在描述没点名花纹时把纹样
      // 关掉。清空后 patternColor 根本不会被渲染用到，记成「模型缺失」是假信号。
      // 起初用 raw.pattern 判定，导致 patternColor 缺失率虚高。
      var raw = _bare();
      final rawJson = raw.toJson();
      (rawJson['body'] as Map<String, dynamic>)['pattern'] = 'stripe';
      raw = SkinRecipe.fromJson(rawJson);

      // 归一化后纹样已被清空。
      var norm = _withField('shading', 'ramp');
      final normJson = norm.toJson();
      (normJson['body'] as Map<String, dynamic>)['pattern'] = 'none';
      norm = SkinRecipe.fromJson(normJson);

      expect(detectFieldGaps(raw, norm), isNot(contains(SkinFieldGap.patternColor)));
    });

    test('纹样保留且花纹色被改写时才判 patternColor', () {
      var raw = _bare();
      final rawJson = raw.toJson();
      (rawJson['body'] as Map<String, dynamic>)
        ..['pattern'] = 'stripe'
        ..['patternColor'] = 'accent2';
      raw = SkinRecipe.fromJson(rawJson);

      var norm = _withField('shading', 'ramp');
      final normJson = norm.toJson();
      (normJson['body'] as Map<String, dynamic>)
        ..['pattern'] = 'stripe'
        ..['patternColor'] = 'accent'; // 自动选取改成了 accent
      norm = SkinRecipe.fromJson(normJson);

      expect(detectFieldGaps(raw, norm), contains(SkinFieldGap.patternColor));
    });
  });

  group('SkinGenLogSink', () {
    late Directory tmp;

    setUp(() => tmp = Directory.systemTemp.createTempSync('skin_log_test'));
    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    SkinGenRecord makeRecord({required bool ok, List<SkinFieldGap> gaps = const []}) =>
        SkinGenRecord(
          id: 'r1',
          time: DateTime(2026, 12, 10, 12),
          trigger: SkinGenTrigger.create,
          input: '红发女骑士',
          recipePrompt: 'a red-haired female knight...',
          expanded: true,
          model: 'deepseek-flash',
          fromPreset: false,
          gaps: gaps,
          patternCleared: 0,
          paletteCount: 12,
          ok: ok,
        );

    test('写入后能原样读回', () {
      final sink = SkinGenLogSink('${tmp.path}/log.jsonl');
      sink.append(makeRecord(ok: true, gaps: [SkinFieldGap.shading]));

      final all = sink.readAll();
      expect(all, hasLength(1));
      expect(all.first.input, '红发女骑士');
      expect(all.first.expanded, isTrue);
      expect(all.first.gaps, [SkinFieldGap.shading]);
      expect(all.first.paletteCount, 12);
    });

    test('路径为空时静默不写，也不抛', () {
      final sink = SkinGenLogSink('');
      expect(sink.enabled, isFalse);
      expect(() => sink.append(makeRecord(ok: true)), returnsNormally);
      expect(sink.readAll(), isEmpty);
    });

    test('目录不可写时静默降级（埋点不能拖垮生成）', () {
      // 用一个必然创建失败的位置：把文件路径当成父目录。
      final blocker = File('${tmp.path}/blocker')..writeAsStringSync('x');
      final sink = SkinGenLogSink('${blocker.path}/nested/log.jsonl');
      expect(() => sink.append(makeRecord(ok: true)), returnsNormally);
    });

    test('坏行跳过，其余记录照常读出', () {
      final path = '${tmp.path}/log.jsonl';
      final sink = SkinGenLogSink(path);
      sink.append(makeRecord(ok: true));
      File(path).writeAsStringSync(
        'not-json\n${jsonEncode(makeRecord(ok: false).toJson())}\n',
        mode: FileMode.append,
      );

      final all = sink.readAll();
      expect(all, hasLength(2));
      expect(all.last.ok, isFalse);
    });

    test('输入超长会被截断，避免单行撑爆日志', () {
      final sink = SkinGenLogSink('${tmp.path}/log.jsonl');
      final long = 'A' * 2000;
      sink.append(SkinGenRecord(
        id: 'r2',
        time: DateTime(2026, 12, 10),
        trigger: SkinGenTrigger.create,
        input: long,
        recipePrompt: long,
        expanded: true,
        model: 'm',
        fromPreset: false,
        gaps: const [],
        patternCleared: 0,
        paletteCount: 10,
        ok: true,
      ));
      final all = sink.readAll();
      expect(all.first.input.length, lessThan(long.length));
      expect(all.first.input.endsWith('…'), isTrue);
    });
  });

  group('SkinGenSummary 聚合', () {
    SkinGenRecord rec({
      required bool ok,
      bool fromPreset = false,
      List<SkinFieldGap> gaps = const [],
      String model = 'm1',
      bool expanded = true,
      String? expandError,
      int? expandChars,
    }) =>
        SkinGenRecord(
          id: 'x',
          time: DateTime(2026, 12, 10),
          trigger: SkinGenTrigger.create,
          input: 'in',
          recipePrompt: 'p',
          expanded: expanded,
          model: model,
          fromPreset: fromPreset,
          gaps: gaps,
          patternCleared: 0,
          paletteCount: 10,
          ok: ok,
          expandError: expandError,
          expandChars: expandChars,
        );

    test('canonical 预设不计入猜错率分母', () {
      // 超人 / 迪迦走本地模板，根本不经过模型，把它算进分母会稀释真实缺失率。
      final s = SkinGenSummary.fromRecords([
        rec(ok: true, fromPreset: true),
        rec(ok: true, gaps: [SkinFieldGap.shading]),
        rec(ok: true),
      ]);
      expect(s.total, 3);
      expect(s.presetCount, 1);
      expect(s.modelRuns, 2);
      expect(s.gapRate(SkinFieldGap.shading), closeTo(0.5, 1e-9));
    });

    test('空记录集不除零', () {
      final s = SkinGenSummary.fromRecords(const []);
      expect(s.total, 0);
      expect(s.gapRate(SkinFieldGap.shading), 0);
    });

    test('扩写字数分布与失败计数', () {
      final s = SkinGenSummary.fromRecords([
        rec(ok: true, expandChars: 300),
        rec(ok: true, expandChars: 120),
        rec(ok: false, expandError: 'timeout'),
      ]);
      expect(s.expandChars, [120, 300]);
      expect(s.expandFailed, 1);
      expect(s.okCount, 2);
    });
  });
}
