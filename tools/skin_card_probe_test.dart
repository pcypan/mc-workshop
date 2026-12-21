// 探针：按真机条件（1.25 DPR + 应用真实主题）渲染皮肤库，复现「悬停绿框只圈住半张卡」。
//
//   E:\flutter\bin\flutter.bat test --no-pub --update-goldens tools\skin_card_probe_test.dart
//
// 产物：build\probe_hover_125.png
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/skin_tab.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';

Future<void> _registerFont(String path, List<String> families) async {
  final f = File(path);
  if (!f.existsSync()) return;
  final bytes = f.readAsBytesSync();
  for (final family in families) {
    final l = FontLoader(family)..addFont(Future.value(ByteData.view(bytes.buffer)));
    await l.load();
  }
}

Future<void> _loadFonts() async {
  await _registerFont(r'C:\Windows\Fonts\simhei.ttf', const [
    'Roboto',
    'CliFont',
    'Segoe UI',
    'Microsoft YaHei',
    'Microsoft YaHei UI',
    'monospace',
  ]);
  await _registerFont(
    r'E:\flutter\bin\cache\artifacts\material_fonts\MaterialIcons-Regular.otf',
    const ['MaterialIcons'],
  );
}

Future<void> _pumpFrames(WidgetTester t, int n) async {
  for (var i = 0; i < n; i++) {
    await t.pump(const Duration(milliseconds: 60));
  }
}

Future<void> _settleImages(WidgetTester t) async {
  await _pumpFrames(t, 4);
  for (var i = 0; i < 4; i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 400)));
    await _pumpFrames(t, 4);
  }
}

void main() {
  testWidgets('皮肤库悬停（1.25 DPR + 真主题）', (tester) async {
    HttpOverrides.global = null;
    await _loadFonts();

    final tmp = Directory.systemTemp.createTempSync('skinprobe');
    final cfg = AppConfig(dataDir: tmp.path);

    tester.view.physicalSize = const Size(1437, 1049);
    tester.view.devicePixelRatio = 1.25;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildMcTheme(Brightness.light),
        home: Scaffold(body: SkinTab(cfg: cfg, onLog: (_) {}, onWarn: (_) {})),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 600)));
    await _pumpFrames(tester, 8);

    final expand = find.widgetWithText(OutlinedButton, '展开挑选');
    if (expand.evaluate().isNotEmpty) {
      await tester.ensureVisible(expand);
      await _pumpFrames(tester, 4);
      await tester.tap(expand);
      await _pumpFrames(tester, 8);
    }
    await _settleImages(tester);

    // 把树上所有「带描边的盒子」打出来：找用户截图里那个绿框到底是谁画的。
    final boxes = <String>[];
    for (final el in find.byWidgetPredicate((w) {
      if (w is Container) return w.decoration is BoxDecoration;
      if (w is AnimatedContainer) return w.decoration is BoxDecoration;
      if (w is DecoratedBox) return w.decoration is BoxDecoration;
      return false;
    }).evaluate()) {
      final w = el.widget;
      final deco = w is Container
          ? w.decoration
          : w is AnimatedContainer
              ? w.decoration
              : (w as DecoratedBox).decoration;
      final d = deco as BoxDecoration;
      final b = d.border;
      if (b is! Border) continue;
      final side = b.top;
      if (side.style == BorderStyle.none) continue;
      final size = (el.renderObject as RenderBox?)?.size;
      final col = side.color;
      final greenish = col.g > col.r && col.g > col.b;
      boxes.add('${size?.width.toStringAsFixed(1)}x${size?.height.toStringAsFixed(1)} '
          'w=${side.width} a=${col.a.toStringAsFixed(2)} '
          'rgb=${(col.r * 255).round()},${(col.g * 255).round()},${(col.b * 255).round()} '
          'r=${d.borderRadius} green=$greenish');
    }
    // ignore: avoid_print
    print('[boxes] ${boxes.join('\n[boxes] ')}');

    final target = find.text('Bubblegum Brawler');
    if (target.evaluate().isNotEmpty) {
      await Scrollable.ensureVisible(
        tester.element(target.first),
        alignment: 0.35,
        duration: Duration.zero,
      );
      await _pumpFrames(tester, 6);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(target.first));
      await _pumpFrames(tester, 10);
      await expectLater(
        find.byType(Scaffold).first,
        matchesGoldenFile('../build/probe_hover_125.png'),
      );
      await mouse.removePointer();
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
