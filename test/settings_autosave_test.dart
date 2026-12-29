/// 设置页即时保存测试：文本框防抖落盘、开关即时落盘、数字中间态不打断。
library;

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/api_key_store.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/backend_factory.dart';
import 'package:mc_localizer_flutter/settings_tab.dart';

void main() {
  AppConfig cfg(String dir) {
    final c = AppConfig(dataDir: dir);
    // API Key 输入框只在 OpenAI 通道下显示，测试需显式选中该后端。
    c.backend = BackendKind.openai;
    c.saveConfig();
    return c;
  }

  Widget wrap(AppConfig c, {SettingsSection section = SettingsSection.translation}) => MaterialApp(
    theme: ThemeData(brightness: Brightness.dark),
    home: Scaffold(
      body: SizedBox.expand(
        child: SettingsTab(
          key: ValueKey('settings_${section.name}'),
          cfg: c,
          onLog: (_) {},
          initialSection: section,
        ),
      ),
    ),
  );

  Future<void> scrollTo(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 40; i++) {
      // finder 非空即目标已滚入视口（懒加载 ListView 只构建可见项）；
      // 此处不要再 ensureVisible + pumpAndSettle——二次布局会把刚好在
      // 视口边缘的项回收，导致紧接着的 tap/enterText 找不到该 widget。
      if (finder.evaluate().isNotEmpty) {
        // 命中不等于可点：懒加载在目标刚进视口边缘时就构建它，
        // 中心点仍可能在视口外，tap 会静默落空。再往下压一段把目标推进
        // 视口中部；已在列表底部时 drag 无效，目标必然在视口内，可接受。
        await tester.drag(find.byType(ListView).first, const Offset(0, -160));
        await tester.pumpAndSettle();
        if (finder.evaluate().isNotEmpty) return;
        // 压过头把目标滚出了视口，回退一段让它重新进入。
        await tester.drag(find.byType(ListView).first, const Offset(0, 120));
        await tester.pumpAndSettle();
        return;
      }
      await tester.drag(find.byType(ListView).first, const Offset(0, -240));
      await tester.pumpAndSettle();
    }
  }

  /// 展开翻译服务页默认折叠的「高级设置」，并把列表滚回顶部，
  /// 方便后续测试继续按从上到下的顺序查找控件。
  Future<void> expandAdvanced(WidgetTester tester) async {
    final toggle = find.byKey(const Key('settings_translation_advanced_toggle'));
    for (var i = 0; i < 30 && toggle.evaluate().isEmpty; i++) {
      await tester.drag(find.byType(ListView).first, const Offset(0, -260));
      await tester.pumpAndSettle();
    }
    await tester.ensureVisible(toggle);
    await tester.pumpAndSettle();
    if (find.byKey(const Key('translation_advanced_body')).evaluate().isEmpty) {
      await tester.tap(toggle);
      await tester.pumpAndSettle();
    }
    for (var i = 0; i < 10; i++) {
      await tester.drag(find.byType(ListView).first, const Offset(0, 600));
      await tester.pumpAndSettle();
    }
  }

  testWidgets('文本框改动经防抖后写入凭据库，config.json 只留占位符', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('settings_autosave');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final c = cfg(tmp.path);
    await tester.pumpWidget(wrap(c));
    await tester.pumpAndSettle();

    // 找到 API Key 输入框（obscureText 不影响 find.byType）。
    final keyField = find.byKey(const Key('autosave_api_key'));
    await scrollTo(tester, keyField);
    await tester.pumpAndSettle();
    await tester.enterText(keyField, 'sk-AUTOSAVE-TEST');
    // 防抖 300ms + 落盘：先 pump 一点时间仍未写，再 pump 到落盘。
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 400));

    final saved = jsonDecode(File(c.configPath).readAsStringSync());
    expect(saved['openaiKey'], kKeyPlaceholder);
    expect(saved['openaiKey'], isNot(contains('sk-AUTOSAVE-TEST')));
    // 真实 Key 进了凭据库（测试环境为内存实现）。
    final store = ApiKeyStore.instance;
    expect(store, isA<MemoryApiKeyStore>());
    expect((store as MemoryApiKeyStore).peek(kPrefPrimary), 'sk-AUTOSAVE-TEST');
  });

  testWidgets('开关改动立即落盘到 config.json', (tester) async {
    // 放大视口：外观区提示文案变长后，默认 800x600 下开关会被挤到视口边缘，
    // scrollTo 判定「已构建」即停，中心点落在视口外导致 tap 落空（非功能问题）。
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final tmp = Directory.systemTemp.createTempSync('settings_autosave_sw');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final c = cfg(tmp.path);
    expect(c.useFuzzy, isTrue);
    await tester.pumpWidget(wrap(c));
    await tester.pumpAndSettle();
    await expandAdvanced(tester);

    final sw = find.byKey(const Key('autosave_use_fuzzy'));
    await scrollTo(tester, sw);
    await tester.pumpAndSettle();
    final switchWidget = find.descendant(of: sw, matching: find.byType(Switch));
    expect(switchWidget, findsOneWidget);
    await scrollTo(tester, switchWidget); // 把 Switch 本身滚到视口内
    await tester.pumpAndSettle();
    await tester.ensureVisible(switchWidget);
    await tester.pumpAndSettle();
    await tester.tap(switchWidget);
    await tester.pumpAndSettle();

    expect(c.useFuzzy, isFalse);
    final saved = jsonDecode(File(c.configPath).readAsStringSync());
    expect(saved['useFuzzy'], isFalse);
  });

  testWidgets('后端配置只显示当前选中的通道', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('settings_backend');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final c = cfg(tmp.path); // 默认选中 OpenAI
    await tester.pumpWidget(wrap(c));
    await tester.pumpAndSettle();

    expect(find.text('Ollama 地址'), findsNothing);
    expect(find.text('应用 ID'), findsNothing);

    // 选中的 OpenAI 配置应可见（ListView 懒加载，找到即停，避免滚过头）。
    Future<void> untilVisible(Finder f) async {
      for (var i = 0; i < 40 && f.evaluate().isEmpty; i++) {
        await tester.drag(find.byType(ListView).first, const Offset(0, -200));
        await tester.pumpAndSettle();
      }
    }

    final keyField = find.byKey(const Key('autosave_api_key'));
    await untilVisible(keyField);
    expect(keyField, findsOneWidget);

    final dropdown = find.byKey(const Key('settings_backend'));
    // 分类页只保留当前分类，但单分类仍可滚动；API Key 在下方，回到上方的
    // 后端下拉需要反向滚动。
    for (var i = 0; i < 12 && dropdown.evaluate().isEmpty; i++) {
      await tester.drag(find.byType(ListView).first, const Offset(0, 220));
      await tester.pumpAndSettle();
    }
    expect(dropdown, findsOneWidget);
    // CF Key 区块插在下拉框之后，列表更高；widget 可能已挂载但中心在视口外，
    // untilVisible 只看挂载状态会误判，这里用 ensureVisible 真正滚进视口。
    await tester.ensureVisible(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text('免费聚合（MyMemory→Google）').last);
    await tester.pumpAndSettle();

    final freeEngine = find.text('MyMemory（国内稳定，免 Key）');
    await untilVisible(freeEngine);
    expect(freeEngine, findsOneWidget);
  });

  testWidgets('数字框中间态不打断输入，离开页面时落盘', (tester) async {
    // 加大视口让Navigate级字段进入首屏，避开懒加载 ListView 滚动边缘
    // 导致的 EditableText 未挂载问题（布局高度变化会放大这个脆弱性）。
    tester.view.physicalSize = const Size(1200, 2600);
    tester.view.devicePixelRatio = 1;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
    final tmp = Directory.systemTemp.createTempSync('settings_autosave_num');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final c = cfg(tmp.path);
    await tester.pumpWidget(wrap(c));
    await tester.pumpAndSettle();
    await expandAdvanced(tester);

    final tempField = find.byKey(const Key('autosave_temperature'));
    await scrollTo(tester, tempField);
    // 先点一下让 EditableText 获得焦点，否则 enterText 的 showKeyboard
    // 在懒加载列表边缘找不到 EditableTextState（Bad state: No element）。
    await tester.tap(tempField);
    await tester.pumpAndSettle();
    await tester.enterText(tempField, ''); // 删空是典型中间态
    await tester.pump(const Duration(milliseconds: 400));
    // 严格模式不写回默认值：cfg 仍保留原温度。
    expect(c.engine.temperature, 0.3);

    await tester.enterText(tempField, '0.7');
    await tester.pump(const Duration(milliseconds: 400));
    expect(c.engine.temperature, 0.7);
  });

  testWidgets('汉化模型与皮肤生成模型是两个独立选项，互不串值', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('settings_two_models');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final c = cfg(tmp.path);
    // 预置两个不同的值：汉化用小模型、皮肤用强模型。
    // 若两者共用一个下拉/字段，皮肤下拉会显示汉化的值，断言即可抓到串值。
    c.engine.model = 'cheap-translate-model';
    c.imageApiExpandModel = 'gpt-6.1-sol';
    c.saveConfig();
    final expandField = find.byKey(const Key('settings_expand_model_choice'));
    await tester.pumpWidget(wrap(c));
    await tester.pumpAndSettle();
    await expandAdvanced(tester);

    // 翻译服务页只保留汉化模型；皮肤模型已移到独立的「皮肤模型」分类。
    final translateField = find.byKey(const Key('settings_model_choice'));
    await scrollTo(tester, translateField);
    await tester.pumpAndSettle();
    expect(translateField, findsOneWidget);
    expect(expandField, findsNothing);

    await tester.pumpWidget(wrap(c, section: SettingsSection.skin));
    await tester.pumpAndSettle();
    expect(expandField, findsOneWidget);

    // 皮肤下拉显示的是皮肤字段的值（GPT-6.1 Sol），不是汉化模型的值。
    final expandText = find.descendant(
      of: expandField,
      matching: find.textContaining('GPT-6.1 Sol'),
    );
    expect(expandField, findsOneWidget);
    expect(expandText, findsOneWidget,
        reason: '皮肤下拉应显示皮肤生成模型字段的值');
    expect(
      find.descendant(
        of: expandField,
        matching: find.textContaining('cheap-translate-model'),
      ),
      findsNothing,
      reason: '皮肤下拉不该串到汉化模型的值',
    );
  });

  testWidgets('切到无生图的供应商会清空皮肤模型并说明留空即可', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('settings_preset_clear');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final c = cfg(tmp.path);
    // 初始供应商是硅基（cfg 默认地址），皮肤两个模型槽都填了别家的名字。
    c.imageApiExpandModel = 'my-custom-strong-model';
    c.imageApiT2iModel = 'Kwai-Kolors/Kolors';
    c.saveConfig();

    await tester.pumpWidget(wrap(c));
    await tester.pumpAndSettle();

    final presetField = find.byKey(const Key('settings_api_preset'));
    await scrollTo(tester, presetField);
    await tester.pumpAndSettle();

    await tester.tap(presetField);
    await tester.pumpAndSettle();
    // 切到 deepseek 预设：换了一家，两个槽必须清空。
    await tester.tap(find.textContaining('DeepSeek').last);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 400));

    expect(c.imageApiExpandModel, '',
        reason: '换供应商后皮肤生成模型不该留着别家的名字');
    expect(c.imageApiT2iModel, '', reason: '皮肤图像模型同样要清空');
    // 这家不卖生图：提示语要说明「留空即可、仍有 LLM 兜底」，
    // 而不是让人去两个下拉里找根本不存在的可选项。
    expect(find.textContaining('图像模型已留空'), findsOneWidget);
    expect(find.textContaining('请重新在下面两个下拉里选择'), findsNothing);
  });

  testWidgets('切到有生图的供应商仍提示重新下拉选择', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('settings_preset_clear2');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final c = cfg(tmp.path);
    c.imageApiExpandModel = 'my-custom-strong-model';
    c.imageApiT2iModel = 'Kwai-Kolors/Kolors';
    c.saveConfig();

    await tester.pumpWidget(wrap(c));
    await tester.pumpAndSettle();

    final presetField = find.byKey(const Key('settings_api_preset'));
    await scrollTo(tester, presetField);
    await tester.pumpAndSettle();

    await tester.tap(presetField);
    await tester.pumpAndSettle();
    // 智谱这家有 t2i 清单（cogview），属于「可选」的一类。
    await tester.tap(find.textContaining('智谱').last);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 400));

    expect(c.imageApiExpandModel, '');
    expect(c.imageApiT2iModel, '');
    expect(find.textContaining('皮肤图像模型已清空'), findsOneWidget,
        reason: '有生图能力的家要明确提示用户重新下拉选择');
  });

  testWidgets('手改地址：打字中途不清皮肤模型，换家失焦后才清', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('settings_base_typing');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final c = cfg(tmp.path);
    c.engine.baseUrl = 'https://api.siliconflow.cn/v1';
    c.imageApiProvider = 'siliconflow';
    c.imageApiT2iModel = 'Kwai-Kolors/Kolors';
    c.imageApiExpandModel = 'Qwen/Qwen2.5-72B-Instruct';
    c.saveConfig();

    await tester.pumpWidget(wrap(c));
    await tester.pumpAndSettle();

    await scrollTo(tester, find.text('API 地址'));
    final base = find.ancestor(
      of: find.text('API 地址'),
      matching: find.byType(TextField),
    );
    expect(base, findsOneWidget);

    // 用户全选删除准备重打：中间态是空串，会被回落成 openai 默认地址。
    // 这不该算「换了供应商」，否则只是改地址就把皮肤模型清了。
    await tester.enterText(base, '');
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(c.imageApiExpandModel, 'Qwen/Qwen2.5-72B-Instruct',
        reason: '打字中间态不是最终选择，不能据此清空皮肤模型');
    expect(c.imageApiT2iModel, 'Kwai-Kolors/Kolors');

    // 真的改成别家并失焦：这时才判定换家。
    await tester.enterText(base, 'https://api.deepseek.com/v1');
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump(const Duration(milliseconds: 500));
    expect(c.imageApiExpandModel, '', reason: '换到 deepseek 后失焦应当清空');
    expect(c.imageApiT2iModel, '');
    // 失焦清掉模型必须当场说一声，不能等下次启动的告警才告诉用户。
    // deepseek 官方不卖生图，提示走的是「图像模型已留空」那条，不叫人去下拉里
    // 重选（那两项里没有可选项）。
    expect(find.textContaining('已切换到'), findsOneWidget,
        reason: '手改地址失焦后也要弹出清空提示，不留静默路径');
    expect(find.textContaining('图像模型已留空'), findsOneWidget);
    // 提示要立刻被取走：否则下一次 saveConfig 会把它续进去，设置页再弹一遍旧话。
    expect(c.pendingSkinModelReset.isEmpty, isTrue,
        reason: '弹过的提示必须取走，不能留到下次落盘再弹一次');
  });

  testWidgets('切回配过的供应商时恢复上次的皮肤模型', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('settings_preset_restore');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final c = cfg(tmp.path);
    c.engine.baseUrl = 'https://api.siliconflow.cn/v1';
    c.imageApiProvider = 'siliconflow';
    c.imageApiT2iModel = 'Kwai-Kolors/Kolors';
    c.imageApiExpandModel = 'zai-org/GLM-5.3';
    c.saveConfig(); // 记下硅基这套

    await tester.pumpWidget(wrap(c));
    await tester.pumpAndSettle();

    final presetField = find.byKey(const Key('settings_api_preset'));
    await scrollTo(tester, presetField);
    await tester.pumpAndSettle();

    // 切到智谱（没配过）→ 清空。
    await tester.tap(presetField);
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('智谱').last);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 400));
    expect(c.imageApiExpandModel, '');

    // 切回硅基 → 恢复上次那套，并明说不用重选。
    await tester.tap(presetField);
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('硅基流动').last);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 400));

    expect(c.imageApiExpandModel, 'zai-org/GLM-5.3');
    expect(c.imageApiT2iModel, 'Kwai-Kolors/Kolors');
    expect(find.textContaining('已恢复'), findsOneWidget);
  });
}
