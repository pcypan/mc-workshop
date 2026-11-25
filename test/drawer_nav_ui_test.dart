/// 抽屉导航交互测试：迷你栏 4 分组常驻，点分组展开抽屉、点入口/遮罩收起。
/// HomePage 依赖 window_manager 原生通道与启动器页的 Java 扫描，
/// 这里 mock 掉窗口通道、隔离游戏目录，并用有限 pump（页面有无限动画）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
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

  testWidgets('迷你栏 4 分组常驻，点分组展开抽屉、点入口收起', (tester) async {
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

    // 4 个分组图标常驻（Tooltip 文案可见），默认抽屉收起。
    for (final label in ['开始', '汉化', '游戏工具', '系统']) {
      expect(find.byTooltip(label), findsOneWidget, reason: '$label 分组应在迷你栏常驻');
    }
    // 抽屉默认收起：不该出现分组标题行「汉化」作为抽屉头。
    expect(find.text('单文件与批量'), findsNothing);

    // 点「汉化」分组 → 抽屉展开，列出该组入口。
    await tester.tap(find.byTooltip('汉化'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('汉化工坊'), findsOneWidget);
    expect(find.text('单文件与批量'), findsOneWidget);
    expect(tester.takeException(), isNull, reason: '抽屉展开不应溢出');

    // 点抽屉里的入口 → 切页并收起抽屉。
    await tester.tap(find.text('术语表'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    expect(find.text('单文件与批量'), findsNothing);

    expect(tester.takeException(), isNull);
  });
}
