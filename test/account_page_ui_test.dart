/// 账户与角色独立页（效果图 10）：首页入口进入、返回启动页、保留既有账号设置。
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

  testWidgets('首页账户与角色进入独立页并可返回', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('account_page');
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

    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(home: HomePage(cfg: cfg)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    await tester.tap(find.byKey(const Key('home_account_role')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    expect(find.text('账户与角色'), findsOneWidget);
    expect(find.byKey(const Key('account_back')), findsOneWidget);
    expect(find.byKey(const Key('account_tab_皮肤库')), findsOneWidget);
    expect(find.byKey(const Key('account_tab_皮肤工坊')), findsOneWidget);
    expect(find.text('登录方式'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const Key('account_back')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(const Key('home_launch_game')), findsOneWidget);
  });
}