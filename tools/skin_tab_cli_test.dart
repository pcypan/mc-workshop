// CLI 视觉复核：把「皮肤库」页真渲染出来，落 PNG，用来对比卡片改版前后的观感。
//
// 用法（E:\mc_localizer_flutter 下）：
//   E:\flutter\bin\flutter.bat test --no-pub --update-goldens tools\skin_tab_cli_test.dart
//
// 产物：build\cli_skin_grid.png（浅色主题，6 列内置皮肤网格）
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/skin_tab.dart';

final _log = StringBuffer();

void _step(String s) {
  _log.writeln(s);
  try {
    File('build/cli_skin_steps.txt').writeAsStringSync(_log.toString());
  } catch (_) {}
  // ignore: avoid_print
  print('[step] $s');
}

Future<void> _registerFont(String path, List<String> families) async {
  final f = File(path);
  if (!f.existsSync()) return;
  final bytes = f.readAsBytesSync();
  for (final family in families) {
    final l = FontLoader(family)
      ..addFont(Future.value(ByteData.view(bytes.buffer)));
    await l.load();
  }
}

Future<void> _loadFonts() async {
  await _registerFont(r'C:\Windows\Fonts\simhei.ttf', const [
    'Roboto',
    'CliFont',
    'Segoe UI',
    'Microsoft YaHei',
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

/// 皮肤缩略图是解码成 ui.Image 再 drawImageRect 的，解码是真实异步：
/// 先 pump 建卡片，再给真实时间，再 pump 收图。
Future<void> _settleImages(WidgetTester t) async {
  await _pumpFrames(t, 4);
  for (var i = 0; i < 4; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 400)),
    );
    await _pumpFrames(t, 4);
  }
}

void main() {
  testWidgets('皮肤库网格（CLI 渲染）', (tester) async {
    HttpOverrides.global = null;
    _step('start');
    await _loadFonts();
    _step('fonts ok');

    final tmp = Directory.systemTemp.createTempSync('skintab_cli');
    final cfg = AppConfig(dataDir: tmp.path);

    tester.view.physicalSize = const Size(1393, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          brightness: Brightness.light,
          useMaterial3: true,
          fontFamily: 'CliFont',
        ),
        home: Scaffold(
          body: SkinTab(cfg: cfg, onLog: (_) {}, onWarn: (_) {}),
        ),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 600)),
    );
    await _pumpFrames(tester, 8);
    _step('页面首帧，内置表条数=${find.textContaining('内置皮肤').evaluate().length}');

    final expand = find.widgetWithText(OutlinedButton, '展开挑选');
    _step('展开按钮=${expand.evaluate().length}');
    if (expand.evaluate().isNotEmpty) {
      await tester.ensureVisible(expand);
      await _pumpFrames(tester, 4);
      await tester.tap(expand);
      await _pumpFrames(tester, 8);
      _step('已点开内置皮肤');
    }

    await _settleImages(tester);
    _step('图片解码等待完成');

    final firstCard = find.text('Astro Boy Frame');
    _step('首卡可见=${firstCard.evaluate().length}');
    if (firstCard.evaluate().isNotEmpty) {
      await Scrollable.ensureVisible(
        tester.element(firstCard.first),
        alignment: 0.06,
        duration: Duration.zero,
      );
      await _pumpFrames(tester, 6);
    }

    await expectLater(
      find.byType(Scaffold).first,
      matchesGoldenFile('../build/cli_skin_grid.png'),
    );
    _step('png -> build/cli_skin_grid.png');

    // 悬停态：操作按钮只在 hover 时出现，单独出一张证明它没丢。
    final hoverTarget = find.text('Marshmallow Doc');
    if (hoverTarget.evaluate().isNotEmpty) {
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(hoverTarget.first));
      await _pumpFrames(tester, 8);
      _step('悬停后 3D 图标数=${find.byIcon(Icons.view_in_ar_outlined).evaluate().length}');
      await expectLater(
        find.byType(Scaffold).first,
        matchesGoldenFile('../build/cli_skin_grid_hover.png'),
      );
      _step('png -> build/cli_skin_grid_hover.png');
      await mouse.removePointer();
    }
    _step('DONE');
  }, timeout: const Timeout(Duration(minutes: 3)));
}

