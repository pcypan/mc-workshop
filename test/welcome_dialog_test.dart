// 首次启动引导 widget 测试：展示、翻页、动作返回、落盘标记。
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/welcome_dialog.dart';

void main() {
  Widget wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

  testWidgets('引导展示首步，「跳过」落盘标记并返回 none', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('welcome_ui');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final cfg = AppConfig(dataDir: tmp.path);
    WelcomeAction? result;
    await tester.pumpWidget(wrap(Builder(builder: (context) {
      return ElevatedButton(
        onPressed: () async => result = await showWelcomeIfNeeded(context, cfg),
        child: const Text('show'),
      );
    })));
    await tester.tap(find.text('show'));
    await tester.pumpAndSettle();
    expect(find.text('欢迎来到 MC 汉化启动器'), findsOneWidget);
    expect(find.text('跳过'), findsOneWidget);

    await tester.tap(find.text('跳过'));
    await tester.pumpAndSettle();
    expect(result, WelcomeAction.none);
    expect(AppConfig.loadFrom(tmp.path).hasSeenWelcome, isTrue);
  });

  testWidgets('翻到有动作的一步，点动作返回对应 enum', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('welcome_act');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final cfg = AppConfig(dataDir: tmp.path);
    WelcomeAction? result;
    await tester.pumpWidget(wrap(Builder(builder: (context) {
      return ElevatedButton(
        onPressed: () async => result = await showWelcomeIfNeeded(context, cfg),
        child: const Text('show'),
      );
    })));
    await tester.tap(find.text('show'));
    await tester.pumpAndSettle();

    // 第 2 步（index 1）：去游戏中心。
    await tester.tap(find.text('下一步'));
    await tester.pumpAndSettle();
    expect(find.text('第一步：指定游戏目录'), findsOneWidget);
    await tester.tap(find.text('去设置游戏目录'));
    await tester.pumpAndSettle();
    expect(result, WelcomeAction.gameCenter);
  });

  testWidgets('最后一步显示「开始使用」，点击后关闭', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('welcome_last');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.pumpWidget(wrap(Builder(builder: (context) {
      return ElevatedButton(
        onPressed: () => showWelcomeIfNeeded(context, AppConfig(dataDir: tmp.path)),
        child: const Text('show'),
      );
    })));
    await tester.tap(find.text('show'));
    await tester.pumpAndSettle();
    for (var i = 0; i < 3; i++) {
      await tester.tap(find.text('下一步'));
      await tester.pumpAndSettle();
    }
    expect(find.text('开始使用'), findsOneWidget);
    await tester.tap(find.text('开始使用'));
    await tester.pumpAndSettle();
    expect(find.text('开始使用'), findsNothing);
  });
}
