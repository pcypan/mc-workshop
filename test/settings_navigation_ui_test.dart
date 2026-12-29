/// 多级设置导航：分组侧栏、搜索定位、一次只显示一个分类。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/settings_tab.dart';

void main() {
  testWidgets('设置按分组切换且搜索可直达分类', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('settings_nav_ui');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1280, 860));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final cfg = AppConfig(dataDir: tmp.path);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox.expand(
            child: SettingsTab(cfg: cfg, onLog: (_) {}),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));

    expect(find.byKey(const Key('settings_search')), findsOneWidget);
    expect(find.byKey(const Key('settings_content_general')), findsOneWidget);
    // 新导航按效果图分组：通用、外观、路径与存储、翻译服务、数据与备份等，无旧分组标题。
    expect(find.text('通用'), findsWidgets);
    expect(find.text('数据与备份'), findsWidgets);
    expect(find.text('应用'), findsNothing);
    expect(find.text('数据与隐私'), findsNothing);
    expect(find.byKey(const Key('settings_nav_appearance')), findsOneWidget);
    expect(find.byKey(const Key('settings_nav_translation')), findsOneWidget);
    expect(find.byKey(const Key('settings_nav_skin')), findsOneWidget);
    expect(find.byKey(const Key('settings_nav_downloads')), findsOneWidget);
    expect(find.byKey(const Key('settings_nav_about')), findsOneWidget);
    expect(find.byKey(const Key('settings_nav_diagnostics')), findsNothing);
    expect(find.text('汉化输出位置'), findsOneWidget);

    await tester.tap(find.byKey(const Key('settings_nav_translation')));
    await tester.pump();
    expect(
      find.byKey(const Key('settings_content_translation')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('settings_content_general')), findsNothing);
    expect(find.text('翻译后端'), findsWidgets);

    // 搜索“皮肤”会定位到皮肤模型分类。
    await tester.enterText(find.byKey(const Key('settings_search')), '皮肤');
    await tester.pump();
    expect(find.byKey(const Key('settings_content_skin')), findsOneWidget);
    expect(find.byKey(const Key('settings_content_translation')), findsNothing);

    // 搜索“壁纸”会定位到外观分类，而不是把所有分类同时堆出来。
    await tester.enterText(find.byKey(const Key('settings_search')), '壁纸');
    await tester.pump();
    expect(
      find.byKey(const Key('settings_content_appearance')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('settings_content_translation')), findsNothing);
    expect(find.byKey(const Key('settings_nav_downloads')), findsNothing);
  });
}
