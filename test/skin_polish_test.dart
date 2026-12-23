/// 遗留收尾回归：
///   - 草稿新旧提示：formatDraftSavedAt / isStaleDraft / draftBannerText；
///   - 手绘页 →「保存并去换色」回跳入口（openRecolor 回传）；
///   - 参考图模式两个可调开关：全量软先验（toRecipePromptClause fullPrior）、
///     参考图最多出 2 张（_refBatchCount）。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/skin_reference.dart';
import 'package:mc_localizer_flutter/ui/manual_skin_painter_page.dart';
import 'package:mc_localizer_flutter/ui/skin_craft_page.dart';
import 'package:mc_localizer_flutter/ui/skin_draft_store.dart';

/// 1×1 透明 PNG（合法图片，让参考图卡片里的 Image.memory 有东西可解）。
final Uint8List _tinyPng = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII=');

void main() {
  group('草稿新旧提示', () {
    final now = DateTime(2026, 12, 16, 10, 0);
    int at(DateTime t) => t.millisecondsSinceEpoch;

    test('formatDraftSavedAt：刚刚 / 分钟前 / 今天 / 昨天 / 月日 / 跨年', () {
      expect(formatDraftSavedAt(0, now: now), '');
      expect(
        formatDraftSavedAt(at(DateTime(2026, 12, 16, 9, 59, 40)), now: now),
        '刚刚保存',
      );
      expect(
        formatDraftSavedAt(at(DateTime(2026, 12, 16, 9, 52)), now: now),
        '8 分钟前保存',
      );
      expect(
        formatDraftSavedAt(at(DateTime(2026, 12, 16, 8, 5)), now: now),
        '今天 08:05 保存',
      );
      expect(
        formatDraftSavedAt(at(DateTime(2026, 12, 15, 23, 10)), now: now),
        '昨天 23:10 保存',
      );
      expect(
        formatDraftSavedAt(at(DateTime(2026, 12, 3, 21, 5)), now: now),
        '12 月 3 日 21:05 保存',
      );
      expect(
        formatDraftSavedAt(at(DateTime(2025, 11, 3, 21, 5)), now: now),
        '2025-11-03 21:05 保存',
      );
    });

    test('isStaleDraft：7 天内不算旧，满 7 天算旧，无时间戳不算', () {
      expect(isStaleDraft(0, now: now), isFalse);
      expect(
        isStaleDraft(at(DateTime(2026, 12, 12, 10, 0)), now: now),
        isFalse,
      );
      expect(
        isStaleDraft(at(DateTime(2026, 12, 9, 10, 0)), now: now),
        isTrue,
      );
    });

    test('draftBannerText：层数 / 披风 / 时间拼进括号，陈旧草稿追加提醒', () {
      final fresh = draftBannerText(
        savedAtMs: at(DateTime(2026, 12, 16, 9, 55)),
        layerCount: 2,
        hasCape: true,
        now: now,
      );
      expect(fresh, '发现上次自动保存的草稿（2 层 · 含披风 · 5 分钟前保存）');

      final plain = draftBannerText(savedAtMs: 0, now: now);
      expect(plain, '发现上次自动保存的草稿');

      final editor = draftBannerText(
        savedAtMs: at(DateTime(2026, 12, 16, 8, 5)),
        kind: '换色草稿',
        now: now,
      );
      expect(editor, '发现上次自动保存的换色草稿（今天 08:05 保存）');

      final stale = draftBannerText(
        savedAtMs: at(DateTime(2026, 12, 1, 9, 0)),
        layerCount: 1,
        now: now,
      );
      expect(stale, contains('12 月 1 日 09:00 保存'));
      expect(stale, contains('较早前保存，恢复会覆盖当前底图'));
    });
  });

  group('参考图全量软先验', () {
    const fullBody = SkinReferenceAnalysis(
      subject: 'hero',
      descriptionEn: 'Blue suit hero with red cape, full body.',
      colors: {'inner_garment': '#1E4FD8', 'boots': '#8B0000'},
      tags: const [],
      genderHint: 'male',
      frameHint: 'full_body',
    );

    test('开关关：不写全量先验段', () {
      final clause = fullBody.toRecipePromptClause(
        priorColors: {'boots': '#112233', 'belt': '#FFD700'},
        priorName: '超人',
      );
      expect(clause, isNot(contains('soft prior only')));
    });

    test('开关开：整套标准配色写成软先验，并声明图上观察优先', () {
      final clause = fullBody.toRecipePromptClause(
        priorColors: {'boots': '#112233', 'belt': '#FFD700'},
        priorName: '超人',
        fullPrior: true,
      );
      expect(clause, contains('soft prior only'));
      expect(clause, contains('(超人)'));
      expect(clause, contains('boots #112233'));
      expect(clause, contains('belt #FFD700'));
      expect(clause, contains('observed color'));
      // 图上已有的部位仍以观察色为准（原分区色保留）
      expect(clause, contains('#1E4FD8'));
    });

    test('开关开但没给先验色：不写空段', () {
      final clause = fullBody.toRecipePromptClause(fullPrior: true);
      expect(clause, isNot(contains('soft prior only')));
    });
  });

  group('手绘页 → 换色页回跳入口', () {
    testWidgets('默认不显示「保存并去换色」按钮', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(const MaterialApp(
        home: ManualSkinPainterPage(),
      ));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('manual_goto_recolor')), findsNothing);
      expect(find.byKey(const Key('manual_save')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('allowRecolorJump 打开时显示按钮，点击回传 openRecolor=true',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 1200));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      ManualPaintResult? result;
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (ctx) => Scaffold(
            body: Center(
              child: ElevatedButton(
                key: const Key('open_painter'),
                onPressed: () async {
                  result = await Navigator.of(ctx).push<ManualPaintResult>(
                    MaterialPageRoute<ManualPaintResult>(
                      builder: (_) =>
                          const ManualSkinPainterPage(allowRecolorJump: true),
                    ),
                  );
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ));
      await tester.tap(find.byKey(const Key('open_painter')));
      await tester.pumpAndSettle();
      final btn = find.byKey(const Key('manual_goto_recolor'));
      expect(btn, findsOneWidget);

      await tester.tap(btn);
      // 标题栏有双击最大化手势：单击要等双击判定超时后才触发 onPressed
      await tester.pump(const Duration(milliseconds: 400));
      for (var i = 0; i < 25 && result == null; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 100)));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(result, isNotNull, reason: '点保存并去换色应带着结果返回');
      expect(result!.openRecolor, isTrue);
      expect(result!.png, isNotEmpty);
      expect(tester.takeException(), isNull);
    });
  });

  group('参考图模式两个可调开关（生成页 UI）', () {
    testWidgets('全量软先验开关 + 参考图最多出 2 张开关', (tester) async {
      final tmp = Directory.systemTemp.createTempSync('skin_polish_ref');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      await tester.binding.setSurfaceSize(const Size(1100, 1500));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(MaterialApp(
        home: SkinCraftPage(
          cfg: AppConfig(dataDir: tmp.path),
          onLog: (_) {},
          onWarn: (_) {},
          onSaved: () {},
        ),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('AI 设计'));
      await tester.pumpAndSettle();

      // 内置角色名 + 参考图（绕过系统选图框）
      await tester.enterText(find.byKey(const Key('skin_ai_prompt')), '超人');
      await tester.pumpAndSettle();
      final dynamic st = tester.state(find.byType(SkinCraftPage));
      const analysis = SkinReferenceAnalysis(
        subject: 'superman',
        descriptionEn: 'Blue suit hero.',
        colors: {'inner_garment': '#1E4FD8'},
        tags: [],
        genderHint: 'male',
        frameHint: 'full_body',
      );
      st.debugSetReference(_tinyPng, name: 'sup.png', analysis: analysis);
      await tester.pumpAndSettle();

      // ① 全量软先验：默认关，可打开
      final priorSwitch = find.byKey(const Key('skin_ai_ref_full_prior'));
      await tester.ensureVisible(priorSwitch);
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(priorSwitch).value, isFalse);
      await tester.tap(priorSwitch);
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(priorSwitch).value, isTrue);

      // ② 参考图最多出 2 张：默认开（一次 3 张时生效），关掉后恢复 3 张文案
      final capSwitch = find.byKey(const Key('skin_ai_ref_cap_batch'));
      await tester.ensureVisible(capSwitch);
      await tester.pumpAndSettle();
      expect(capSwitch, findsOneWidget);
      expect(tester.widget<Switch>(capSwitch).value, isTrue);
      expect(find.text('按参考图生成 2 张候选'), findsOneWidget);

      await tester.tap(capSwitch);
      await tester.pumpAndSettle();
      expect(tester.widget<Switch>(capSwitch).value, isFalse);
      expect(find.text('按参考图生成 3 张候选'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}