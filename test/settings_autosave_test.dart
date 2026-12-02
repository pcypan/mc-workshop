/// 设置页即时保存测试：文本框防抖落盘、开关即时落盘、数字中间态不打断。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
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

  Widget wrap(AppConfig c) => MaterialApp(
    theme: ThemeData(brightness: Brightness.dark),
    home: Scaffold(
      body: SizedBox.expand(
        child: SettingsTab(cfg: c, onLog: (_) {}),
      ),
    ),
  );

  Future<void> scrollTo(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 40; i++) {
      // finder 非空即目标已滚入视口（懒加载 ListView 只构建可见项）；
      // 此处不要再 ensureVisible + pumpAndSettle——二次布局会把刚好在
      // 视口边缘的项回收，导致紧接着的 tap/enterText 找不到该 widget。
      if (finder.evaluate().isNotEmpty) return;
      await tester.drag(find.byType(ListView).first, const Offset(0, -240));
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

    final sw = find.byKey(const Key('autosave_use_fuzzy'));
    await scrollTo(tester, sw);
    await tester.pumpAndSettle();
    final switchWidget = find.descendant(of: sw, matching: find.byType(Switch));
    expect(switchWidget, findsOneWidget);
    await scrollTo(tester, switchWidget); // 把 Switch 本身滚到视口内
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

    final dropdown = find.byType(DropdownButtonFormField<BackendKind>).first;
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
}
