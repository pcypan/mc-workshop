/// 回归：从导航打开「失败与诊断」（tab 21）不应灰屏。
///
/// 真实崩溃日志：RangeError (length): Invalid value: Not in inclusive range
/// 0..20: 21 — 标题栏 `_titles[_tab]` 没有 tab 21 的标题，一点「查看」即抛异常，
/// release 构建表现为整窗灰屏。
library;

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/diagnostics/translate_diagnostics.dart';
import 'package:mc_localizer_flutter/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('window_manager'), (
          call,
        ) async {
          switch (call.method) {
            case 'isMaximized':
              return false;
            case 'getBounds':
              return {
                'left': 0.0,
                'top': 0.0,
                'width': 1280.0,
                'height': 800.0,
              };
            default:
              return null;
          }
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('window_manager'), null);
  });

  testWidgets('500 条失败时打开失败与诊断页：标题栏不越界、页面不灰屏', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('failure_tab_nav_');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    final cfg = AppConfig(dataDir: tmp.path)..hasSeenWelcome = true;
    final mc = Directory('${tmp.path}${Platform.pathSeparator}.minecraft')
      ..createSync();
    File('${tmp.path}${Platform.pathSeparator}launcher.json')
        .writeAsStringSync(jsonEncode({'minecraftDir': mc.path}));

    // 复现用户现场：免费翻译失败落盘 500 条。
    final queue = FailureQueue(
      '${tmp.path}${Platform.pathSeparator}failed_translations.json',
    );
    for (var i = 0; i < 500; i++) {
      queue.enqueueSimple(
        key: 'mod$i.key',
        source: 'Source $i',
        reason: '全部免费引擎均不可用，已保留英文原文',
        kind: TranslateFailureKind.engine,
      );
    }

    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: Brightness.dark),
        home: HomePage(cfg: cfg),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull, reason: '首帧不应异常');

    // 走新顶栏：先进入「工具」区，再点二级导航「失败与诊断」。
    await tester.tap(find.byKey(const Key('top_area_tools')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final target = find.byKey(const Key('subnav_diagnostics'));
    await tester.ensureVisible(target);
    await tester.pump();
    await tester.tap(target);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(
      tester.takeException(),
      isNull,
      reason: '打开 tab 21 不应抛 RangeError（release 下就是灰屏）',
    );
    expect(find.text('工具'), findsWidgets);
    expect(find.byKey(const Key('subnav_diagnostics')), findsOneWidget);
  });
}
