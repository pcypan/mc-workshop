/// 设置页壁纸透明度滑块：未设壁纸时禁用，设置壁纸后可拖动并立即写盘。
library;

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/settings_tab.dart';

void main() {
  late Directory tmp;
  late AppConfig cfg;
  var themeRefreshes = 0;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('wallpaper_opacity_ui');
    cfg = AppConfig(dataDir: tmp.path);
    themeRefreshes = 0;
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<void> pumpSettings(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(brightness: Brightness.dark),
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
    ));
    await tester.pump();
    // 「外观」区块在长列表靠后位置：逐段滚动直到滑块本体进入视口。
    // 只看「壁纸透明度」文字不够：新增配色色块后文字先于滑块露出，
    // 过早停会让后续 tap 落到视口外，误判为未写盘。
    final sliderKey = const Key('settings_wallpaper_opacity');
    final view = tester.view.physicalSize / tester.view.devicePixelRatio;
    for (var i = 0; i < 40; i++) {
      final finder = find.byKey(sliderKey);
      if (finder.evaluate().isNotEmpty) {
        final box = tester.renderObject<RenderBox>(finder);
        final topLeft = box.localToGlobal(Offset.zero);
        if (topLeft.dy >= 0 && topLeft.dy + box.size.height <= view.height) {
          break;
        }
      }
      await tester.drag(find.byType(ListView).first, const Offset(0, -300));
      await tester.pump();
    }
  }

  testWidgets('未设壁纸时透明度滑块禁用', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await pumpSettings(tester);

    expect(find.text('壁纸透明度'), findsOneWidget);
    final slider = tester.widget<Slider>(
      find.byKey(const Key('settings_wallpaper_opacity')),
    );
    expect(slider.onChanged, isNull, reason: '无壁纸时不应能调透明度');
  });

  testWidgets('有壁纸时滑块可用，拖动立即写盘并触发主题重建', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    cfg.wallpaperPath = '${tmp.path}${Platform.pathSeparator}bg.png';
    await pumpSettings(tester);

    expect(find.text('壁纸透明度'), findsOneWidget);
    final sliderFinder = find.byKey(const Key('settings_wallpaper_opacity'));
    final slider = tester.widget<Slider>(sliderFinder);
    expect(slider.onChanged, isNotNull);
    expect(slider.value, closeTo(0.18, 1e-9)); // 默认保持历史外观

    await tester.tap(sliderFinder, warnIfMissed: false);
    await tester.pump();

    final data = jsonDecode(
      File(cfg.configPath).readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(data['wallpaperOpacity'], isA<num>());
    expect(themeRefreshes, greaterThan(0), reason: '拖动后应重建以实时预览');
  });
}
