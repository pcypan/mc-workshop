/// 应用设置·外观页（效果图 30）：头部、左侧六项导航、主题卡片与强调色圆点。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/settings_tab.dart';

void main() {
  testWidgets('外观设置按新布局渲染并保存主题与强调色', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('settings_appearance_ui');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1280, 860));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final cfg = AppConfig(dataDir: tmp.path);
    var themeRefreshes = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox.expand(
            child: SettingsTab(
              cfg: cfg,
              onLog: (_) {},
              onThemeChanged: () => themeRefreshes++,
              initialSection: SettingsSection.appearance,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('应用设置'), findsOneWidget);
    expect(find.text('通用'), findsOneWidget);
    expect(find.text('外观'), findsWidgets);
    expect(find.text('路径与存储'), findsOneWidget);
    expect(find.text('翻译服务'), findsOneWidget);
    expect(find.text('数据与备份'), findsOneWidget);
    expect(find.text('关于与更新'), findsOneWidget);
    expect(find.byKey(const Key('settings_nav_about')), findsOneWidget);
    expect(find.text('主题模式'), findsOneWidget);
    expect(find.text('强调色'), findsOneWidget);
    expect(find.text('卡片圆角'), findsOneWidget);
    expect(find.text('壁纸背景'), findsOneWidget);

    await tester.tap(find.byKey(const Key('settings_theme_dark')));
    await tester.pumpAndSettle();
    expect(cfg.themeMode, 'dark');
    expect(themeRefreshes, greaterThan(0));

    await tester.tap(find.byKey(const Key('settings_accent_purple')));
    await tester.pumpAndSettle();
    expect(cfg.accentColor, 'purple');
    expect(tester.takeException(), isNull);

    // 自定义强调色：色块 + HEX 输入 + 拾色按钮，与界面底色自定义一致。
    expect(find.byKey(const Key('settings_accent_custom')), findsOneWidget);
    expect(find.byKey(const Key('settings_accent_custom_hex')), findsOneWidget);
    expect(find.byKey(const Key('settings_accent_pick_color')), findsOneWidget);
    await tester.ensureVisible(
      find.byKey(const Key('settings_accent_custom_hex')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('settings_accent_custom_hex')),
      '#D94F70',
    );
    await tester.pumpAndSettle();
    expect(cfg.accentColor, 'custom');
    expect(cfg.accentCustomHex, '#D94F70');
    expect(themeRefreshes, greaterThan(1));
    expect(tester.takeException(), isNull);
  });
}
