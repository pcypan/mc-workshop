/// 皮肤生成器 UI 回归：提示词直出、性别选择、进度入口与预览位置。
/// 独立文件：widget binding 会拦截 HttpClient，不和真实网络测试混放。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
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

    expect(find.text('用提示词生成皮肤，或编辑现成皮肤换色'), findsOneWidget);

    // 切到 AI 生成页。
    await tester.tap(find.text('AI 设计'));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('skin_ai_prompt')), findsOneWidget);
    expect(find.byKey(const Key('skin_ai_generate')), findsOneWidget);
    expect(find.text('生成 3 张候选皮肤'), findsOneWidget);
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
    // 皮肤生成已改为「跟随翻译接口」：不再有皮肤独立的扩写模型下拉，
    // 也不再有「备用生图模型」兜底 —— 图生图那条路整条移除了。
    expect(find.byKey(const Key('skin_ai_expand_model')), findsNothing);
    expect(find.text('备用生图模型（仅配方失败时兜底，一般不用改）'), findsNothing);
    // 取而代之的是只读的接口展示 + 模型列表刷新入口。
    expect(find.textContaining('接口配置 · 跟随翻译'), findsOneWidget);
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
    // 参考图改成了「选图 → 视觉模型识别 → 分区色」这一套，入口是卡片上的选图按钮。
    expect(find.byKey(const Key('skin_ai_reference')), findsOneWidget);
    expect(find.byKey(const Key('skin_ai_ref_pick')), findsOneWidget);
    expect(find.byKey(const Key('skin_ai_ref_clear')), findsNothing,
        reason: '没选图时不该出现移除按钮');

    // 性别选择：默认男，可切到女。
    final male = find.byKey(const Key('skin_craft_gender_male'));
    final female = find.byKey(const Key('skin_craft_gender_female'));
    expect(male, findsOneWidget);
    expect(female, findsOneWidget);
    expect(tester.widget<ChoiceChip>(male).selected, isTrue);
    await tester.tap(female);
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(female).selected, isTrue);

    // 一次出几张：默认 3 张，可切到 1/2/3，按钮文案随数量变。
    for (final n in [1, 2, 3]) {
      expect(find.byKey(Key('skin_ai_batch_$n')), findsOneWidget);
    }
    expect(
      tester.widget<ChoiceChip>(find.byKey(const Key('skin_ai_batch_3'))).selected,
      isTrue,
      reason: '默认一次出 3 张候选',
    );
    expect(find.text('生成 3 张候选皮肤'), findsOneWidget);
    await tester.tap(find.byKey(const Key('skin_ai_batch_1')));
    await tester.pumpAndSettle();
    expect(
      tester.widget<ChoiceChip>(find.byKey(const Key('skin_ai_batch_1'))).selected,
      isTrue,
    );
    expect(find.text('只出 1 张，最省额度。'), findsOneWidget);
    expect(find.text('生成皮肤'), findsOneWidget);
    await tester.tap(find.byKey(const Key('skin_ai_batch_2')));
    await tester.pumpAndSettle();
    expect(find.text('生成 2 张候选皮肤'), findsOneWidget);

    // 未生成时不显示进度条和预览；未配置 API 时点击生成给明确提示。
    expect(find.byKey(const Key('skin_ai_progress')), findsNothing);
    expect(find.text('生成预览'), findsNothing);
    expect(find.byKey(const Key('skin_craft_figure_front')), findsNothing);
    expect(find.byKey(const Key('skin_craft_figure_back')), findsNothing);
    await tester.ensureVisible(find.byKey(const Key('skin_ai_generate')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('skin_ai_generate')));
    await tester.pumpAndSettle();
    // 未配置时必须是「指向翻译设置」的提示，而不是笼统的「填 API Key」。
    expect(warns.any((w) => w.contains('翻译接口')), isTrue,
        reason: '皮肤生成现在跟随翻译配置，提示应指明去哪配');
    expect(find.byKey(const Key('skin_ai_progress')), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('接口配置区只读展示翻译配置，并提供刷新模型列表入口', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('skin_craft_shared_ui');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1100, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    // 翻译配置已填 Key/地址 → 皮肤生成直接复用，不再需要皮肤自己填。
    final cfg = AppConfig(dataDir: tmp.path);
    cfg.engine
      ..apiKey = 'sk-translate'
      ..baseUrl = 'https://api.deepseek.com/v1'
      ..model = 'deepseek-flash';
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
    await tester.tap(find.text('AI 设计'));
    await tester.pumpAndSettle();

    // 已配置 → 设置区默认折叠，先展开。AI 页内容较长，设置区可能在视口外，
    // 先滚到可见再点，避免 tap 落空（之前高度 900 时 y=913 点不到）。
    await tester.ensureVisible(find.byKey(const Key('skin_ai_settings')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('skin_ai_settings')));
    await tester.pumpAndSettle();

    expect(find.text('与汉化共用同一套接口'), findsOneWidget);
    // 只读展示：地址与模型都能看到，但**不再有可编辑的 Key/地址输入框**。
    expect(find.textContaining('https://api.deepseek.com/v1'), findsOneWidget);
    expect(find.textContaining('deepseek-flash'), findsWidgets);
    expect(
      find.byWidgetPredicate(
        (w) => w is TextField && w.decoration?.labelText == 'API Key（留空 = 用翻译的）',
      ),
      findsNothing,
      reason: '皮肤独立的 Key 输入框必须已移除',
    );
    // 刷新模型列表按钮存在。
    expect(find.byKey(const Key('skin_ai_refresh_models')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('编辑器返回皮肤库会把意图带回调用方', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('skin_craft_nav');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1100, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    String? popped;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                key: const Key('open_craft_for_nav'),
                onPressed: () async {
                  popped = await Navigator.of(context).push<String>(
                    MaterialPageRoute<String>(
                      builder: (_) => SkinCraftPage(
                        cfg: AppConfig(dataDir: tmp.path),
                        onLog: (_) {},
                        onWarn: (_) {},
                        onSaved: () {},
                      ),
                    ),
                  );
                },
                child: const Text('打开皮肤工坊'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open_craft_for_nav')));
    await tester.pumpAndSettle();

    // 打开皮肤编辑器，再点顶部「返回皮肤库」。
    await tester.tap(find.byKey(const Key('skin_craft_edit_open')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('skin_edit_back_library')), findsOneWidget);
    // 直接调用按钮回调，避开 DraggableAppBar 标题栏在无窗口测试里的手势层。
    final backButton = tester.widget<TextButton>(
      find.byKey(const Key('skin_edit_back_library')),
    );
    backButton.onPressed!();
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 100));

    // 皮肤工坊必须把 library 结果带回调用方，由主壳切到皮肤库页；
    // 修复前这里只 pop 一层，从首页进入会退回主界面。
    expect(popped, 'library');
    expect(tester.takeException(), isNull);
  });

  test('生成预览与皮肤库共用同一套 SkinFigure 渲染', () {
    // 生成器不再自绘小人：UV 分区、体型、缩放必须由 skin_preview.dart 统一提供。
    // 页面按模块拆成主文件 + part，检查时合并整个库的源码。
    final mainSrc = File('lib/ui/skin_craft_page.dart').readAsStringSync();
    final partNames = RegExp(r"part '([^']+)';")
        .allMatches(mainSrc)
        .map((m) => m.group(1)!)
        .toList();
    final src = [
      mainSrc,
      ...partNames.map((p) => File('lib/ui/$p').readAsStringSync()),
    ].join('\n');
    expect(src, contains("import 'skin_preview.dart';"));
    expect('SkinFigure('.allMatches(src).length, greaterThanOrEqualTo(2));
    expect(src, isNot(contains('class _FigurePainter')));
    expect(src, contains("Key('skin_craft_figure_front')"));
    expect(src, contains("Key('skin_craft_figure_back')"));
  });

  testWidgets('皮肤编辑页只有打开编辑器入口，性别/预览已移入编辑器', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('skin_craft_edit');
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

    // 默认进「皮肤编辑」页，只有一个打开编辑器入口。
    expect(find.byKey(const Key('skin_craft_edit_open')), findsOneWidget);
    // 性别选择 + 预览已移入编辑器，入口页不再重复展示。
    expect(find.byKey(const Key('skin_craft_gender_female')), findsNothing);
    expect(find.text('3 · 预览'), findsNothing);
    // 旧的「选图 + 处理方式」入口应彻底消失。
    expect(find.byKey(const Key('skin_craft_pick')), findsNothing);
    expect(find.byKey(const Key('skin_craft_mode_cover')), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
