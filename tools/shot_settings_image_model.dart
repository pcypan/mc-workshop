/// 截图工具（不属于产品代码）：把设置页新增的「皮肤图像模型」区块渲染成 PNG，
/// 用于人工验收布局与文案。
///
/// 跑法：flutter test tools\shot_settings_image_model.dart
/// 输出：build\ui_shots\settings_image_model*.png
///
/// 注意：这里一律用 pump 固定时长，不用 pumpAndSettle —— 设置页有轮询/动画，
/// pumpAndSettle 会一直等不到「静止」而挂死。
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
  // toImage 走真实的 GPU 光栅化，必须在 runAsync 里跑：testWidgets 默认是
  // fake async，直接 await 会永远等不到 future 完成（表现为整个测试挂死）。
  await tester.runAsync(() async {
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final img = await boundary.toImage(pixelRatio: 2.0);
    final bd = await img.toByteData(format: ui.ImageByteFormat.png);
    final out = Directory('build\\ui_shots')
      ..createSync(recursive: true);
    File('${out.path}\\$name.png').writeAsBytesSync(bd!.buffer.asUint8List());
  });
}

Future<void> _scrollUntil(WidgetTester tester, Finder target) async {
  // 用 Scrollable 驱动的官方滚动，而不是手势 drag：drag 从控件中心起手，
  // 设置页中心常常正落在 TextField 上，手势会被输入框吃掉，滚不动。
  await tester.scrollUntilVisible(
    target,
    240,
    scrollable: find.byType(Scrollable).first,
    maxScrolls: 120,
  );
  await _settle(tester, 3);
}

Future<void> _loadCjkFont() async {
  // flutter test 用的是只有方块字形的测试字体，中文会全变豆腐块。
  // 这里手动挂一份系统黑体进去，截图才看得出真实文案。
  const candidates = [
    r'C:\Windows\Fonts\simhei.ttf',
    r'C:\Windows\Fonts\msyh.ttc',
    r'C:\Windows\Fonts\simsun.ttc',
  ];
  for (final path in candidates) {
    final f = File(path);
    if (!f.existsSync()) continue;
    final loader = FontLoader('CjkShot');
    loader.addFont(Future.value(f.readAsBytesSync().buffer.asByteData()));
    await loader.load();
    break;
  }
  // test 环境同样不带 MaterialIcons，图标会画成方块。从 Flutter SDK 缓存里补。
  // 本机 SDK 在 E:\flutter，先试写死路径，再按 flutter_tester 位置推导兜底。
  final iconCandidates = <String>[
    r'E:\flutter\bin\cache\artifacts\material_fonts\materialicons-regular.otf',
    '${File(Platform.resolvedExecutable).parent.parent.parent.path}'
        r'\material_fonts\materialicons-regular.otf',
  ];
  for (final path in iconCandidates) {
    final icon = File(path);
    if (!icon.existsSync()) continue;
    final loader = FontLoader('MaterialIcons');
    loader.addFont(Future.value(icon.readAsBytesSync().buffer.asByteData()));
    await loader.load();
    break;
  }
}

void main() {
  testWidgets('渲染皮肤图像模型区块', (tester) async {
    await _loadCjkFont();
    final tmp = Directory.systemTemp.createTempSync('shot');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final cfg = AppConfig(dataDir: tmp.path);
    cfg.backend = BackendKind.openai;
    // 假的 Key，只为了让「复用翻译接口的 Key（••••abcd）」这行显示真实形态。
    cfg.engine.apiKey = 'sk-demo-0000-abcd';
    cfg.saveConfig();

    await tester.binding.setSurfaceSize(const Size(760, 900));
    final key = GlobalKey();
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(
        brightness: Brightness.dark,
        fontFamily: 'CjkShot',
      ),
      home: RepaintBoundary(
        key: key,
        child: Scaffold(body: SettingsTab(cfg: cfg, onLog: (_) {})),
      ),
    ));
    await _settle(tester, 12);

    final provider = find.byKey(const Key('settings_image_model_provider'));
    await _scrollUntil(tester, provider);

    // 回滚一点，让区块落在视口偏上，上下都能看到相邻的配方模型项。
    await tester.drag(find.byType(ListView).first, const Offset(0, 140));
    await _settle(tester, 4);
    await _shot(tester, key, 'settings_image_model_off');

    // 选中硅基流动，展开三个字段。
    await tester.tap(provider);
    await _settle(tester, 6);
    final item = find.text('硅基流动（推荐）').last;
    expect(item, findsOneWidget, reason: '下拉里应有硅基流动');
    await tester.tap(item);
    await _settle(tester, 8);
    await _shot(tester, key, 'settings_image_model_on');
  });
}
