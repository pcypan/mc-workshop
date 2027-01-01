/// 定稿主外壳：四区顶栏 + PCL 风格启动首页。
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

  Future<AppConfig> cfgIn(Directory tmp) async {
    final cfg = AppConfig(dataDir: tmp.path)..hasSeenWelcome = true;
    final mc = Directory('${tmp.path}${Platform.pathSeparator}.minecraft')
      ..createSync();
    File('${tmp.path}${Platform.pathSeparator}launcher.json')
        .writeAsStringSync(jsonEncode({'minecraftDir': mc.path}));
    return cfg;
  }

  Future<void> pumpHome(
    WidgetTester tester,
    AppConfig cfg, {
    double textScale = 1.0,
  }) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    await tester.pumpWidget(MaterialApp(
      builder: textScale == 1.0
          ? null
          : (ctx, child) => MediaQuery(
                data: MediaQuery.of(ctx)
                    .copyWith(textScaler: TextScaler.linear(textScale)),
                child: child!,
              ),
      home: HomePage(cfg: cfg),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
  }

  testWidgets('默认是真实启动首页，旧的常驻侧栏与工作台快捷卡不再出现', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final tmp = Directory.systemTemp.createTempSync('redesign_home');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await pumpHome(tester, await cfgIn(tmp));

    expect(tester.takeException(), isNull);
    for (final area in ['launch', 'multiplayer', 'download', 'localize', 'tools']) {
      expect(find.byKey(Key('top_area_$area')), findsOneWidget);
    }
    // 五区主导航：联机提升为顶栏独立入口，不再占实例工作台页签。
    expect(find.byKey(const Key('top_area_multiplayer')), findsOneWidget);
    expect(find.byKey(const Key('home_launch_game')), findsOneWidget);
    expect(find.byKey(const Key('home_version_select')), findsOneWidget);
    expect(find.byKey(const Key('home_instance_settings')), findsOneWidget);
    expect(find.byKey(const Key('home_skin_library')), findsOneWidget);
    expect(find.byKey(const Key('home_skin_edit')), findsOneWidget);
    expect(find.byKey(const Key('home_skin_craft')), findsOneWidget);
    expect(find.byKey(const Key('cockpit_sidebar_toggle')), findsNothing);
    expect(find.byKey(const Key('dashboard_start_translate')), findsNothing);
  });

  testWidgets('首页版本选择打开右侧版本与实例抽屉', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final tmp = Directory.systemTemp.createTempSync('redesign_version_drawer');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await pumpHome(tester, await cfgIn(tmp));
    await tester.tap(find.byKey(const Key('home_version_select')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('version_drawer_search')), findsOneWidget);
    expect(find.text('版本与实例'), findsOneWidget);
    await tester.tap(find.byKey(const Key('version_drawer_close')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('version_drawer_search')), findsNothing);
  });

  testWidgets('版本与实例抽屉可打开安装整合包窗口', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final tmp = Directory.systemTemp.createTempSync('redesign_drawer_modpack');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await pumpHome(tester, await cfgIn(tmp));
    await tester.tap(find.byKey(const Key('home_version_select')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    final btn = find.byKey(const Key('version_drawer_install_modpack'));
    expect(btn, findsOneWidget);
    await tester.tap(btn);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('version_drawer_search')), findsNothing);
    expect(find.text('整合包安装'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('版本与实例抽屉底部在 1.3 倍字号下自动换行不溢出', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final tmp = Directory.systemTemp.createTempSync('redesign_drawer_scale');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await pumpHome(tester, await cfgIn(tmp), textScale: 1.3);
    await tester.tap(find.byKey(const Key('home_version_select')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('version_drawer_install_modpack')), findsOneWidget);
    expect(find.byKey(const Key('version_drawer_settings')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('设置与帮助固定在顶栏，不再和侧栏重复', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final tmp = Directory.systemTemp.createTempSync('redesign_top_tools');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await pumpHome(tester, await cfgIn(tmp));
    expect(find.byKey(const Key('top_settings')), findsOneWidget);
    expect(find.byKey(const Key('top_help')), findsOneWidget);
    expect(find.byTooltip('切换到深色主题'), findsNothing);
    expect(find.byTooltip('收起侧栏'), findsNothing);
  });
}
