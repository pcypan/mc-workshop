/// 皮肤生成器 UI 回归：提示词直出、性别选择、进度入口与预览位置。
/// 独立文件：widget binding 会拦截 HttpClient，不和真实网络测试混放。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/ui/skin_craft_page.dart';

void main() {
  testWidgets('AI 生成区只保留提示词直出，含性别选择与进度条入口', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('skin_craft_ui');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1100, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final warns = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: SkinCraftPage(
          cfg: AppConfig(dataDir: tmp.path),
          onLog: (_) {},
          onWarn: warns.add,
          onSaved: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('用提示词直接生成皮肤，或把图片做成皮肤'), findsOneWidget);

    // 切到 AI 生成页。
    await tester.tap(find.text('AI 生成'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('skin_ai_prompt')), findsOneWidget);
    expect(find.byKey(const Key('skin_ai_generate')), findsOneWidget);
    expect(find.text('生成皮肤'), findsOneWidget);
    // 重试入口常驻，未生成前禁用（_lastPrompt 为空）。
    expect(find.byKey(const Key('skin_ai_regenerate')), findsOneWidget);
    final regen = tester.widget<OutlinedButton>(
      find.byKey(const Key('skin_ai_regenerate')),
    );
    expect(regen.onPressed, isNull);
    // 历史与微调配色只在有生成结果后出现。
    expect(find.byKey(const Key('skin_ai_history')), findsNothing);
    expect(find.byKey(const Key('skin_ai_tune')), findsNothing);
    // 自动扩写开关默认开；未生成时无扩写结果卡。
    expect(find.byKey(const Key('skin_ai_auto_expand')), findsOneWidget);
    // API 设置区对应 v5 流程：文本模型为主力、生图模型降级为兜底。
    expect(
      find.text('扩写提示词模型（文本 · 按价格低→高，⭐ 性价比首选）'),
      findsOneWidget,
    );
    expect(
      find.text('备用生图模型（仅配方失败时兜底，一般不用改）'),
      findsOneWidget,
    );
    // 扩写模型下拉列表存在，默认硅基流动自家模型；下拉按供应商过滤，
    // 不显示别家模型（如官方 deepseek-flash / glm-5.3-flash）。
    expect(find.byKey(const Key('skin_ai_expand_model')), findsOneWidget);
    expect(find.text('GLM-5.3（硅基）'), findsOneWidget);
    expect(
      tester.widget<Checkbox>(find.byKey(const Key('skin_ai_auto_expand'))).value,
      isTrue,
    );
    expect(find.byKey(const Key('skin_ai_expanded')), findsNothing);
    // 内置技能卡片可见，告知用户生成时自动调用。
    expect(find.textContaining('内置技能 · 完整角色皮肤'), findsOneWidget);
    // 文生图 / 图生图双模式与参考图入口已删除。
    expect(find.text('文生图（输入描述出图）'), findsNothing);
    expect(find.text('图生图（参考图重绘）'), findsNothing);
    expect(find.byKey(const Key('skin_ai_ref')), findsNothing);
    expect(find.byKey(const Key('skin_ai_ref_prompt')), findsNothing);

    // 性别选择：默认男，可切到女。
    final male = find.byKey(const Key('skin_craft_gender_male'));
    final female = find.byKey(const Key('skin_craft_gender_female'));
    expect(male, findsOneWidget);
    expect(female, findsOneWidget);
    expect(tester.widget<ChoiceChip>(male).selected, isTrue);
    await tester.tap(female);
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(female).selected, isTrue);

    // 未生成时不显示进度条和预览；未配置 API 时点击生成给明确提示。
    expect(find.byKey(const Key('skin_ai_progress')), findsNothing);
    expect(find.text('生成预览'), findsNothing);
    expect(find.byKey(const Key('skin_craft_figure_front')), findsNothing);
    expect(find.byKey(const Key('skin_craft_figure_back')), findsNothing);
    await tester.tap(find.byKey(const Key('skin_ai_generate')));
    await tester.pumpAndSettle();
    expect(warns.any((w) => w.contains('API Key')), isTrue);
    expect(find.byKey(const Key('skin_ai_progress')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('API 设置区提示与翻译共用，一键共用可清空独立 Key', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('skin_craft_shared_ui');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1100, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    // 翻译配置已填 Key/地址，皮肤自己留空 → 应提示继承翻译。
    final cfg = AppConfig(dataDir: tmp.path);
    cfg.engine
      ..apiKey = 'sk-translate'
      ..baseUrl = 'https://api.deepseek.com/v1';
    await tester.pumpWidget(
      MaterialApp(
        home: SkinCraftPage(
          cfg: cfg,
          onLog: (_) {},
          onWarn: (_) {},
          onSaved: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('AI 生成'));
    await tester.pumpAndSettle();

    // 继承翻译 Key 后 configured=true，API 设置区默认折叠，先展开。
    await tester.tap(find.byKey(const Key('skin_ai_settings')));
    await tester.pumpAndSettle();

    expect(find.text('与翻译共用 API'), findsOneWidget);
    expect(find.text('共用翻译配置'), findsOneWidget);
    expect(find.textContaining('当前生效：Key 来自翻译'), findsOneWidget);
    expect(find.text('已继承翻译配置，留空即可'), findsOneWidget);

    // 填一个独立 Key → 来源提示切换为「皮肤独立」；点一键共用后清空回到继承。
    final keyField = find.byWidgetPredicate(
      (w) => w is TextField && w.decoration?.labelText == 'API Key（留空 = 用翻译的）',
    );
    expect(keyField, findsOneWidget);
    await tester.enterText(keyField, 'sk-skin-only');
    await tester.pumpAndSettle();
    expect(find.textContaining('当前生效：Key 皮肤独立'), findsOneWidget);

    await tester.tap(find.text('共用翻译配置'));
    await tester.pumpAndSettle();
    expect(find.textContaining('当前生效：Key 来自翻译'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('生成预览与皮肤库共用同一套 SkinFigure 渲染', () {
    // 生成器不再自绘小人：UV 分区、体型、缩放必须由 skin_preview.dart 统一提供。
    final src = File('lib/ui/skin_craft_page.dart').readAsStringSync();
    expect(src, contains("import 'skin_preview.dart';"));
    expect('SkinFigure('.allMatches(src).length, greaterThanOrEqualTo(2));
    expect(src, isNot(contains('class _FigurePainter')));
    expect(src, contains("Key('skin_craft_figure_front')"));
    expect(src, contains("Key('skin_craft_figure_back')"));
  });

  testWidgets('图片制作页仍有选图入口、处理方式与性别选择', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('skin_craft_img');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1100, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        home: SkinCraftPage(
          cfg: AppConfig(dataDir: tmp.path),
          onLog: (_) {},
          onWarn: (_) {},
          onSaved: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('skin_craft_pick')), findsOneWidget);
    expect(find.byKey(const Key('skin_craft_mode_cover')), findsOneWidget);
    expect(find.byKey(const Key('skin_craft_gender_female')), findsOneWidget);
    expect(find.text('4 · 预览'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
