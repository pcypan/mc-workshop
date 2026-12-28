/// 实例工作台诊断页（效果图 08 / 09）：Mod 体检 / 游戏日志 / 崩溃分析三页签。
library;

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('window_manager'),
      (call) async {
        if (call.method == 'isMaximized') return false;
        if (call.method == 'getBounds') {
          return {
            'left': 0.0,
            'top': 0.0,
            'width': 1280.0,
            'height': 800.0,
          };
        }
        return null;
      },
    );
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('window_manager'), null);
  });

  testWidgets('诊断三页签可切换并渲染体检与日志卡片', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('workspace_diag');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final cfg = AppConfig(dataDir: tmp.path)..hasSeenWelcome = true;
    final mc = Directory('${tmp.path}${Platform.pathSeparator}.minecraft')
      ..createSync();
    const id = '1.20.1';
    final ver = Directory(
        '${mc.path}${Platform.pathSeparator}versions${Platform.pathSeparator}$id')
      ..createSync(recursive: true);
    File('${ver.path}${Platform.pathSeparator}$id.json').writeAsStringSync(
      jsonEncode({
        'id': id,
        'type': 'release',
        'mainClass': 'net.minecraft.client.main.Main',
        'arguments': {'jvm': <String>[], 'game': <String>[]},
      }),
    );
    File('${tmp.path}${Platform.pathSeparator}launcher.json').writeAsStringSync(
      jsonEncode({
        'minecraftDir': mc.path,
        'mcRootMigrated': true,
        'legacyVersionsMerged': true,
      }),
    );

    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(home: HomePage(cfg: cfg)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 900)));
    await tester.pump();

    await tester.tap(find.byKey(const Key('home_instance_settings')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    await tester.tap(find.byKey(const Key('workspace_tab_2')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 1200)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const Key('workspace_diag_health')), findsOneWidget);
    expect(find.byKey(const Key('workspace_diag_rescan')), findsOneWidget);
    expect(find.byKey(const Key('workspace_diag_open_mods')), findsOneWidget);
    expect(find.text('Mod 体检'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const Key('workspace_diag_log')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('启动结论'), findsOneWidget);
    expect(find.byKey(const Key('workspace_log_rerun')), findsOneWidget);
    expect(find.byKey(const Key('workspace_diag_import_log')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const Key('workspace_diag_crash')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('还没有崩溃记录'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}