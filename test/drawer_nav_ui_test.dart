/// 驾驶舱侧栏交互测试：4 分组常驻、默认展开可折叠、点入口切页。
/// HomePage 依赖 window_manager 原生通道与启动器页的 Java 扫描，
/// 这里 mock 掉窗口通道、隔离游戏目录，并用有限 pump（页面有无限动画）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    // window_manager 走 MethodChannel('window_manager')；测试里全部回退空值。
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('window_manager'),
      (call) async {
        switch (call.method) {
          case 'isMaximized':
            return false;
          case 'getBounds':
            return {
              'left': 0.0,
              'top': 0.0,
              'width': 1280.0,
              'height': 800.0,
            };
          default:
            return null;
        }
      },
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('window_manager'), null);
  });

  Future<AppConfig> cfgIn(Directory tmp) async {
    final cfg = AppConfig(dataDir: tmp.path)..hasSeenWelcome = true;
    // 隔离启动器页的真实扫描：指定空 .minecraft。
    final mc = Directory('${tmp.path}${Platform.pathSeparator}.minecraft')
      ..createSync();
    File('${tmp.path}${Platform.pathSeparator}launcher.json')
        .writeAsStringSync(jsonEncode({'minecraftDir': mc.path}));
    return cfg;
  }

  testWidgets('驾驶舱侧栏 4 分组常驻，默认展开可折叠，点入口切页', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('drawer_nav');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final cfg = await cfgIn(tmp);
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(brightness: Brightness.dark),
      home: HomePage(cfg: cfg),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull, reason: '首帧不应溢出');

    // 4 个分组标题常驻（侧栏默认 212px 展开，全部在树里）。
    for (final label in ['开始', '汉化', '游戏工具', '系统']) {
      expect(find.byTooltip(label), findsOneWidget,
          reason: '$label 分组应在侧栏常驻');
    }
    expect(find.byKey(const Key('cockpit_nav_10')), findsOneWidget,
        reason: '默认展开应能看到汉化工坊入口');

    // 点「汉化」分组标题 → 该组收起，入口从树里移除（其他组不受影响）。
    await tester.tap(find.byTooltip('汉化'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const Key('cockpit_nav_10')), findsNothing);
    expect(find.byKey(const Key('cockpit_nav_16')), findsOneWidget,
        reason: '收起汉化组不应影响游戏工具组');

    // 再点一次 → 恢复展开。
    await tester.tap(find.byTooltip('汉化'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.byKey(const Key('cockpit_nav_10')), findsOneWidget);

    // 点入口切页（用 key 精确命中侧栏，避免与仪表盘快速开始同名卡混淆）。
    await tester.tap(find.byKey(const Key('cockpit_nav_2')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.takeException(), isNull);
  });
}
