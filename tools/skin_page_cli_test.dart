// CLI 验证：用 flutter test 把「皮肤生成器 → AI 设计 → AI 直绘」这张卡片真正渲染出来，
// 并走一遍两条路径（定稿目录 0 token / 目录外让模型写规格），最后落成 PNG。
//
// 用法（E:\mc_localizer_flutter 下）：
//   E:\flutter\bin\flutter.bat test --no-pub --update-goldens tools\skin_page_cli_test.dart
//
// 产物：
//   build\cli_ui_catalog.png   定稿目录路径：3 张候选已出
//   build\cli_ui_model.png     目录外路径：让模型写规格后 3 张候选
//   build\cli_steps.txt        逐步进度 + 断言（卡住时看这个定位）
//
// 注意：页面里有持续动画，`pumpAndSettle` 会一直不 settle（默认 10 分钟才抛），
// 所以这里全用 `pump(固定时长)`。flutter_test 默认字体 Ahem 会把中文画成方块，
// 先把系统 SimHei 注册成 Roboto 才能截出可读的图。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/ui/skin_craft_page.dart';

const _cfgBackup =
    r'C:\Users\asus\AppData\Roaming\com.example\mc_localizer_flutter\config.before_amd_minicpm_20261114_1000.json';

final _sf = StringBuffer();

void _step(String s) {
  _sf.writeln(s);
  try {
    File('build/cli_steps.txt').writeAsStringSync(_sf.toString());
  } catch (_) {}
  // ignore: avoid_print
  print('[step] $s');
}

String _firstNonEmpty(List<Object?> vals, [String fb = '']) {
  for (final v in vals) {
    final s = (v ?? '').toString().trim();
    if (s.isNotEmpty) return s;
  }
  return fb;
}

Future<void> _pumpFrames(WidgetTester t, int n) async {
  for (var i = 0; i < n; i++) {
    await t.pump(const Duration(milliseconds: 60));
  }
}

Future<void> _registerFont(String path, List<String> families) async {
  final f = File(path);
  if (!f.existsSync()) {
    _step('font missing: $path');
    return;
  }
  final bytes = f.readAsBytesSync();
  for (final family in families) {
    final loader = FontLoader(family)
      ..addFont(Future.value(ByteData.view(Uint8List.fromList(bytes).buffer)));
    await loader.load();
  }
  _step('font ok: $path -> ${families.join('/')}');
}

/// 测试环境默认字体是 Ahem（方块），应用主题用的是 Segoe UI / 微软雅黑，
/// 图标用 MaterialIcons。三者都换成真字体，截图才有可读性。
Future<void> _loadRealFonts() async {
  const families = [
    'Roboto',
    'CliFont',
    'Segoe UI',
    'Microsoft YaHei UI',
    'Microsoft YaHei',
    'Cascadia Mono',
    'Consolas',
    'monospace',
  ];
  for (final path in [
    r'C:\Windows\Fonts\simhei.ttf',
    r'C:\Windows\Fonts\msyh.ttc',
  ]) {
    if (File(path).existsSync()) {
      await _registerFont(path, families);
      break;
    }
  }
  await _registerFont(
    r'E:\flutter\bin\cache\artifacts\material_fonts\MaterialIcons-Regular.otf',
    const ['MaterialIcons'],
  );
}

/// 皮肤预览是 `ui.Image` 解码后 `drawImageRect` 画的，解码是真实异步：
/// 必须「先 pump 把卡片建出来（发出解码请求）→ 给一段真实时间 → 再 pump 收图」。
Future<void> _settleImages(WidgetTester t) async {
  await _pumpFrames(t, 4);
  for (var i = 0; i < 3; i++) {
    await t.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 500)));
    await _pumpFrames(t, 4);
  }
}

void main() {
  testWidgets(
    'AI 设计页 · AI 直绘卡（CLI 渲染 + 两条路径）',
    (tester) async {
      HttpOverrides.global = null;
      _step('test start');

      await _loadRealFonts();

      final tmp = Directory.systemTemp.createTempSync('skincraft_cli');
      final cfg = AppConfig(dataDir: tmp.path);
      final bk = File(_cfgBackup);
      if (bk.existsSync()) {
        final j = jsonDecode(bk.readAsStringSync()) as Map<String, dynamic>;
        cfg.engine.apiKey =
            _firstNonEmpty([j['openaiKey'], j['apiKey'], j['imageApiKey']]);
        cfg.engine.baseUrl = _firstNonEmpty(
            [j['openaiBase'], j['baseUrl']], 'https://api.siliconflow.cn/v1');
        cfg.engine.model = _firstNonEmpty([
          j['openaiModel'],
          j['apiModel'],
          j['imageApiExpandModel'],
        ], 'deepseek-ai/DeepSeek-V4.1-Flash');
      }
      _step('cfg key=${cfg.engine.apiKey.length} base=${cfg.engine.baseUrl} '
          'model=${cfg.engine.model}');

      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      _step('before pumpWidget');
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            brightness: Brightness.dark,
            useMaterial3: true,
            fontFamily: 'CliFont',
          ),
          home: Scaffold(
            body: SkinCraftPage(
              cfg: cfg,
              onLog: (_) {},
              onWarn: (_) {},
              onSaved: () {},
            ),
          ),
        ),
      );
      await _pumpFrames(tester, 8);
      _step('pumped, AI 设计标签=${find.text('AI 设计').evaluate().length}');

      await tester.tap(find.text('AI 设计'));
      await _pumpFrames(tester, 8);
      _step('switched to AI 设计');

      final genKey = find.byKey(const Key('skin_direct_generate'));
      _step('直绘按钮=${genKey.evaluate().length}');
      expect(genKey, findsOneWidget, reason: '直绘卡没渲染出来');

      await tester.scrollUntilVisible(
        genKey,
        300,
        scrollable: find.byType(Scrollable).first,
        maxScrolls: 40,
      );
      await _pumpFrames(tester, 6);
      _step('scrolled to 直绘卡');

      // ---- 路径 1：定稿目录（0 token）----
      await tester.enterText(find.byKey(const Key('skin_ai_prompt')), '孙悟空');
      await _pumpFrames(tester, 6);
      final label1 = _buttonLabel(tester);
      _step('悟空按钮=「$label1」');
      expect(label1.contains('0 token'), isTrue, reason: '应走定稿目录');

      await _tapAndWait(tester, genKey, 12);
      await _settleImages(tester);
      final n1 = _countCards();
      _step('悟空候选卡=$n1');
      if (n1 == 0) {
        final all = find
            .byType(Text)
            .evaluate()
            .map((e) => (e.widget as Text).data ?? '')
            .where((s) => s.trim().isNotEmpty)
            .join(' ¶ ');
        _step('页面文本=$all');
      }
      expect(n1, 3, reason: '应有 3 张候选');

      await _alignCardTop(tester, 'AI 直绘 · 本机逐像素');
      await expectLater(
        find.byType(Scaffold).first,
        matchesGoldenFile('../build/cli_ui_catalog.png'),
      );
      _step('png -> build/cli_ui_catalog.png');

      // ---- 路径 2：目录外，让模型写规格 ----
      await tester.scrollUntilVisible(
        find.byKey(const Key('skin_ai_prompt')),
        -300,
        scrollable: find.byType(Scrollable).first,
        maxScrolls: 40,
      );
      await tester.enterText(find.byKey(const Key('skin_ai_prompt')), '关羽');
      await _pumpFrames(tester, 6);
      final label2 = _buttonLabel(tester);
      _step('关羽按钮=「$label2」');
      expect(label2.contains('模型'), isTrue, reason: '目录外应走模型');

      if (cfg.engine.apiKey.isEmpty) {
        _step('skip 模型实跑：没 Key');
      } else {
        await tester.scrollUntilVisible(
          genKey,
          300,
          scrollable: find.byType(Scrollable).first,
          maxScrolls: 40,
        );
        _step('tap 生成（模型写规格）');
        await _tapAndWait(tester, genKey, 12);
        await _settleImages(tester);
        final n2 = _countCards();

        _step('关羽候选卡=$n2 按钮=「${_buttonLabel(tester)}」');
        await _alignCardTop(tester, 'AI 直绘 · 本机逐像素');
        await expectLater(
          find.byType(Scaffold).first,
          matchesGoldenFile('../build/cli_ui_model.png'),
        );
        _step('png -> build/cli_ui_model.png');
      }

      _step('DONE');
    },
    timeout: const Timeout(Duration(minutes: 4)),
  );
}

/// 把直绘卡片的标题行滚到视口顶部附近，截图里就能一次看到
/// 「标题 + 配色 chips + 按钮 + 3 张候选」整块。
Future<void> _alignCardTop(WidgetTester t, String headerText) async {
  final f = find.text(headerText);
  if (f.evaluate().isEmpty) {
    _step('warn: 找不到卡片标题「$headerText」');
    return;
  }
  await Scrollable.ensureVisible(
    t.element(f.first),
    alignment: 0.02,
    // 必须是 0：带时长的滚动会等一个由帧驱动的动画 Future，
    // 在 await 里等它就会死锁（测试区没有帧推进）。
    duration: Duration.zero,
  );
  await _pumpFrames(t, 8);
}

/// 关键点：生成链路里 `rootBundle` 读 IR、`ui.decodeImageFromPixels` 编 PNG 都是
/// **真实异步**（引擎线程回调）。如果在 fake-async 区里触发，回调永远投不进来，
/// 界面就卡在「正在出图…」。所以点击必须放进 `runAsync` 里做，让整条 await 链
/// 跑在真实事件循环上；等真实时间过去后再退回测试区 pump 出画面。
Future<void> _tapAndWait(WidgetTester t, Finder f, int seconds) async {
  await t.ensureVisible(f);
  await _pumpFrames(t, 4);
  await t.runAsync(() async {
    await t.tap(f);
    for (var i = 0; i < seconds * 5; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
  });
  await _pumpFrames(t, 10);
}

int _countCards() {
  var n = 0;
  for (var i = 0; i < 6; i++) {
    if (find.byKey(Key('skin_direct_card_$i')).evaluate().isNotEmpty) n++;
  }
  return n;
}

String _buttonLabel(WidgetTester tester) {
  final f = find.byKey(const Key('skin_direct_generate'));
  if (f.evaluate().isEmpty) return '<no button>';
  final texts = find.descendant(of: f, matching: find.byType(Text));
  return texts
      .evaluate()
      .map((e) => (e.widget as Text).data ?? '')
      .where((s) => s.isNotEmpty)
      .join(' | ');
}








