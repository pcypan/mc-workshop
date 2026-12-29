/// 四区主导航与轻量二级导航：旧功能仍可达，但不再平铺 25 个同级入口。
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
        .setMockMethodCallHandler(const MethodChannel('window_manager'), (
          call,
        ) async {
          if (call.method == 'isMaximized') return false;
          if (call.method == 'getBounds') {
            return {'left': 0.0, 'top': 0.0, 'width': 1280.0, 'height': 800.0};
          }
          return null;
        });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(const MethodChannel('window_manager'), null);
  });

  testWidgets('工具与汉化使用二级入口，旧页面不再回到常驻侧栏', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('redesign_nav');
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

    await tester.tap(find.byKey(const Key('top_area_tools')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(const Key('subnav_activity')), findsOneWidget);
    expect(find.byKey(const Key('subnav_saves')), findsOneWidget);
    expect(find.byKey(const Key('subnav_diagnostics')), findsOneWidget);

    await tester.tap(find.byKey(const Key('top_area_localize')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(const Key('subnav_localize_instance')), findsOneWidget);
    expect(find.byKey(const Key('subnav_localize_current')), findsNothing);
    expect(find.byKey(const Key('subnav_localize_single')), findsOneWidget);
    expect(find.byKey(const Key('subnav_localize_batch')), findsOneWidget);
    expect(find.byKey(const Key('subnav_localize_advanced')), findsOneWidget);
    expect(find.byKey(const Key('cockpit_nav_10')), findsNothing);

    // 实例汉化页与 JAR / 批量 / 整合包并列，点击可进入页面。
    await tester.tap(find.byKey(const Key('subnav_localize_instance')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(const Key('instance_panel')), findsOneWidget);

    // 实例工作台只保留「模组 / 诊断 / 实例设置」三页签，联机不再占用工作台页签。
    await tester.tap(find.byKey(const Key('top_area_launch')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    await tester.tap(find.byKey(const Key('home_instance_settings')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const Key('workspace_tab_0')), findsOneWidget);
    expect(find.byKey(const Key('workspace_tab_2')), findsOneWidget);
    expect(find.byKey(const Key('workspace_tab_3')), findsNothing);
    expect(find.byKey(const Key('workspace_instance_chip')), findsOneWidget);

    // 联机已提升为顶栏独立入口：直接点击顶栏「联机」进入，不再先切工作台页签。
    await tester.tap(find.byKey(const Key('top_area_multiplayer')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byKey(const ValueKey('standalone_multiplayer')), findsOneWidget);
    // 临时用户数据目录没有联机组件，首次进入会按原逻辑弹安装确认。
    final later = find.text('稍后');
    if (later.evaluate().isNotEmpty) {
      await tester.tap(later);
      await tester.pump(const Duration(milliseconds: 250));
    }
    await tester.tap(find.text('异地房间'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('easytier_embedded_log')), findsOneWidget);

    await tester.tap(find.byKey(const Key('top_area_localize')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));

    await tester.tap(find.byKey(const Key('subnav_localize_single')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('subnav_localize_single')), findsOneWidget);

    await tester.tap(find.byKey(const Key('top_area_launch')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(const Key('home_launch_game')), findsOneWidget);
  });
}
