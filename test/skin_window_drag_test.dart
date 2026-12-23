/// 回归：frameless 窗口下，push 出来的皮肤类全屏页标题栏必须能拖动窗口。
///
/// 窗口是 TitleBarStyle.hidden，唯一拖动入口是 windowManager.startDragging()。
/// 主页用自绘 _titleBar 实现了它；但皮肤生成器/编辑器/手动绘制都是
/// Navigator.push 的独立 Scaffold + 标准 AppBar，会把自绘标题栏盖住。
/// 若子页没有自己的拖动入口，用户进去后就再也拖不动窗口。
///
/// 本测试 mock window_manager channel，在 AppBar 区域模拟拖动，
/// 断言 'startDragging' 被调用——精确对应用户症状「窗口无法拖动」。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/ui/manual_skin_painter_page.dart';
import 'package:mc_localizer_flutter/ui/skin_craft_page.dart';
import 'package:mc_localizer_flutter/ui/skin_editor_page.dart';

void main() {
  late List<String> calls;

  setUp(() {
    calls = <String>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('window_manager'),
      (call) async {
        calls.add(call.method);
        // startDragging 在 Windows 上会先查 isFullScreen，全屏则直接返回。
        if (call.method == 'isFullScreen') return false;
        if (call.method == 'isMaximized') return false;
        if (call.method == 'getBounds') {
          return {
            'left': 0.0,
            'top': 0.0,
            'width': 1100.0,
            'height': 900.0,
          };
        }
        return null;
      },
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('window_manager'), null);
  });

  Future<AppConfig> cfgIn(Directory tmp) async => AppConfig(dataDir: tmp.path);

  /// 在 AppBar 空白标题区域做一次真实拖动，返回捕获到的 method 调用。
  Future<void> dragAppBar(WidgetTester tester) async {
    final appBar = find.byType(AppBar).first;
    final center = tester.getCenter(appBar);
    final gesture = await tester.startGesture(center);
    await gesture.moveBy(const Offset(80, 0));
    await gesture.up();
    await tester.pumpAndSettle();
  }

  testWidgets('皮肤生成器标题栏可拖动窗口', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('drag_craft');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1100, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(MaterialApp(
      home: SkinCraftPage(
        cfg: await cfgIn(tmp),
        onLog: (_) {},
        onWarn: (_) {},
        onSaved: () {},
      ),
    ));
    await tester.pumpAndSettle();

    calls.clear();
    await dragAppBar(tester);

    expect(calls, contains('startDragging'),
        reason: '点进皮肤生成器后，标题栏拖动应触发窗口拖动');
  });

  testWidgets('皮肤编辑器标题栏可拖动窗口', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('drag_editor');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1100, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(MaterialApp(
      home: SkinEditorPage(
        dataDir: tmp.path,
        onWarn: (_) {},
      ),
    ));
    await tester.pumpAndSettle();

    calls.clear();
    await dragAppBar(tester);

    expect(calls, contains('startDragging'),
        reason: '点进皮肤编辑器后，标题栏拖动应触发窗口拖动');
  });

  testWidgets('手动绘制页标题栏可拖动窗口', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('drag_manual');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1100, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(MaterialApp(
      home: ManualSkinPainterPage(
        onWarn: (_) {},
      ),
    ));
    await tester.pumpAndSettle();

    calls.clear();
    await dragAppBar(tester);

    expect(calls, contains('startDragging'),
        reason: '点进手动绘制页后，标题栏拖动应触发窗口拖动');
  });
}
