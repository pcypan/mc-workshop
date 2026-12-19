/// 截图工具（不属于产品代码）：抓「切换供应商后清空皮肤模型 + 提示条」。
///
/// 跑法：flutter test tools\shot_provider_switch.dart
/// 输出：build\ui_shots\provider_switch.png
///
/// 为什么不用 pumpAndSettle：设置页有轮询与动画，永远等不到静止。全程 pump 固定帧数。
/// 为什么不用 drag 滚动：手指从控件中心起手，常落在 TextField 上被吃掉；改用
/// scrollUntilVisible 走官方滚动。
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart' show FontLoader;
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/backend_factory.dart';
import 'package:mc_localizer_flutter/settings_tab.dart';

Future<void> _settle(WidgetTester tester, [int frames = 6]) async {
  for (var i = 0; i < frames; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _shot(WidgetTester tester, GlobalKey key, String name) async {
  await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final img = await boundary.toImage(pixelRatio: 2.0);
    final bd = await img.toByteData(format: ui.ImageByteFormat.png);
    final out = Directory('build\\ui_shots')..createSync(recursive: true);
    File('${out.path}\\$name.png').writeAsBytesSync(bd!.buffer.asUint8List());
  });
}

Future<void> _loadFonts() async {
  for (final path in const [
    r'C:\Windows\Fonts\simhei.ttf',
    r'C:\Windows\Fonts\msyh.ttc',
  ]) {
    final f = File(path);
    if (!f.existsSync()) continue;
    final loader = FontLoader('CjkShot');
    loader.addFont(Future.value(f.readAsBytesSync().buffer.asByteData()));
    await loader.load();
    break;
  }
  for (final path in <String>[
    r'E:\flutter\bin\cache\artifacts\material_fonts\materialicons-regular.otf',
    '${File(Platform.resolvedExecutable).parent.parent.parent.path}'
        r'\material_fonts\materialicons-regular.otf',
  ]) {
    final icon = File(path);
    if (!icon.existsSync()) continue;
    final loader = FontLoader('MaterialIcons');
    loader.addFont(Future.value(icon.readAsBytesSync().buffer.asByteData()));
    await loader.load();
    break;
  }
}

void main() {
  testWidgets('渲染切换供应商后的清空提示', (tester) async {
    await _loadFonts();
    final tmp = Directory.systemTemp.createTempSync('shot_switch');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final cfg = AppConfig(dataDir: tmp.path);
    cfg.backend = BackendKind.openai;
    cfg.engine.apiKey = 'sk-demo-0000-abcd';
    // 切换前：两个皮肤模型槽都填着硅基的型号。
    cfg.imageApiExpandModel = 'Qwen/Qwen3-235B-A22B';
    cfg.imageApiT2iModel = 'Kwai-Kolors/Kolors';
    cfg.saveConfig();

    await tester.binding.setSurfaceSize(const Size(1180, 1240));
    final key = GlobalKey();
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(brightness: Brightness.dark, fontFamily: 'CjkShot'),
      home: RepaintBoundary(
        key: key,
        child: Scaffold(body: SettingsTab(cfg: cfg, onLog: (_) {})),
      ),
    ));
    await _settle(tester, 12);

    final preset = find.byKey(const Key('settings_api_preset'));
    await tester.scrollUntilVisible(
      preset,
      240,
      scrollable: find.byType(Scrollable).first,
      maxScrolls: 120,
    );
    await _settle(tester, 4);

    await tester.tap(preset);
    await _settle(tester, 6);
    final deepseek = find.textContaining('DeepSeek').last;
    expect(deepseek, findsOneWidget, reason: '下拉里应有 DeepSeek 预设');
    await tester.tap(deepseek);
    // 提示条默认显示 6 秒：pump 到 800ms 时它在，且模型已清空的照面也在同一屏。
    await _settle(tester, 16);
    await _shot(tester, key, 'provider_switch');
  });
}
