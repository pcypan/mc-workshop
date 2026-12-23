// 词库试译（纯本地、不联网）回归测试：
// 命中范围与实际汉化一致（内置含 CFPA + 我的词库，忽略集对内置生效），
// 结果只做增量并入，已有用户词条一律不覆盖。
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/glossary_tab.dart';

Future<(AppConfig, Directory)> _cfg({Map<String, String> user = const {}}) async {
  // flutter test 沙箱里 Directory.systemTemp.createTemp 会挂住，用项目内固定目录。
  final dir = Directory('build/glossary_trial_test');
  if (!dir.existsSync()) dir.createSync(recursive: true);
  for (final f in dir.listSync()) {
    f.deleteSync(recursive: true);
  }
  final cfg = AppConfig(dataDir: dir.path);
  cfg.glossary = Map<String, String>.from(user);
  return (cfg, dir);
}

// 词库页含持续动画（滚动/提示），pumpAndSettle 可能永不收敛；固定 pump 轮次。
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 80));
  }
}

Future<void> _pump(WidgetTester tester, AppConfig cfg) async {
  await tester.binding.setSurfaceSize(const Size(1280, 900));
  await tester.pumpWidget(MaterialApp(
    theme: ThemeData(brightness: Brightness.dark),
    home: Scaffold(
      body: SizedBox.expand(child: GlossaryTab(cfg: cfg, onLog: (_) {})),
    ),
  ));
  await _settle(tester);
}

Future<void> _trial(WidgetTester tester, String text) async {
  await tester.enterText(find.byKey(const Key('glossary_trial_input')), text);
  await _settle(tester);
  await tester.tap(find.byKey(const Key('glossary_trial_button')));
  await _settle(tester);
}

void main() {
  testWidgets('内置词精确命中可一键加入我的词库', (tester) async {
    final (cfg, dir) = await _cfg();
    addTearDown(() {
      dir.deleteSync(recursive: true);
      tester.binding.setSurfaceSize(null);
    });
    await _pump(tester, cfg);

    // Iron Ingot 是内置词库条目，用户词库此刻为空。
    await _trial(tester, 'Iron Ingot');
    expect(find.byKey(const Key('glossary_trial_result')), findsOneWidget);
    expect(find.textContaining('精确命中：铁锭'), findsOneWidget);

    await tester.tap(find.byKey(const Key('glossary_trial_add_button')));
    await _settle(tester);
    expect(cfg.glossary['Iron Ingot'], '铁锭');
    expect(tester.takeException(), isNull);
  });

  testWidgets('我的词库优先于内置，且已有词条不被覆盖', (tester) async {
    final (cfg, dir) = await _cfg(user: {'Iron Ingot': '铁铤'});
    addTearDown(() {
      dir.deleteSync(recursive: true);
      tester.binding.setSurfaceSize(null);
    });
    await _pump(tester, cfg);

    await _trial(tester, 'Iron Ingot');
    expect(find.textContaining('精确命中：铁铤'), findsOneWidget);

    await tester.tap(find.byKey(const Key('glossary_trial_add_button')));
    await _settle(tester);
    expect(cfg.glossary['Iron Ingot'], '铁铤');
  });

  testWidgets('未命中时给出明确提示且加入按钮禁用', (tester) async {
    final (cfg, dir) = await _cfg();
    addTearDown(() {
      dir.deleteSync(recursive: true);
      tester.binding.setSurfaceSize(null);
    });
    await _pump(tester, cfg);

    await _trial(tester, 'zzz_no_such_term_zzz');
    expect(
      find.textContaining('词库未命中：可改用在线翻译，或手动新增词条'),
      findsOneWidget,
    );
    final add = tester.widget<OutlinedButton>(
      find.byKey(const Key('glossary_trial_add_button')),
    );
    expect(add.onPressed, isNull);
    expect(cfg.glossary, isEmpty);
  });

  testWidgets('已是中文的输入原样提示，不写进我的词库', (tester) async {
    final (cfg, dir) = await _cfg();
    addTearDown(() {
      dir.deleteSync(recursive: true);
      tester.binding.setSurfaceSize(null);
    });
    await _pump(tester, cfg);

    await _trial(tester, '铁锭');
    expect(find.textContaining('输入已是中文，无需试译'), findsOneWidget);
    final add = tester.widget<OutlinedButton>(
      find.byKey(const Key('glossary_trial_add_button')),
    );
    expect(add.onPressed, isNull);
    expect(cfg.glossary, isEmpty);
  });
}
