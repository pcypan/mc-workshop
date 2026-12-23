/// 驾驶舱方案（方案 B）主界面：仪表盘首页 + 可折叠侧栏。
library;

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/glossary.dart';
import 'package:mc_localizer_flutter/main.dart';

/// 与 DashboardTab._formatCount 同款千分位显示。
String _withCommas(int n) {
  final s = n.toString();
  final buf = StringBuffer();
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) buf.write(',');
    buf.write(s[i]);
  }
  return buf.toString();
}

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

  Future<void> pumpHome(WidgetTester tester, AppConfig cfg) async {
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(brightness: Brightness.dark),
      home: HomePage(cfg: cfg),
    ));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  }

  testWidgets('默认页是工作台，四项指标接真实数据', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final tmp = Directory.systemTemp.createTempSync('cockpit_dashboard');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final cfg = await cfgIn(tmp);
    cfg.glossary['test.key'] = '测试词条';
    await pumpHome(tester, cfg);

    expect(tester.takeException(), isNull);
    expect(find.text('工作台'), findsWidgets, reason: '标题栏与仪表盘标题');
    expect(find.text('欢迎回来，继续上次的工作'), findsOneWidget);

    // 指标用真实值：内置词条走编译期常量，我的词条走 cfg.glossary。
    expect(find.byKey(const Key('dashboard_metric_内置词条')), findsOneWidget);
    // 用编译期常量动态生成，避免内置词库扩充后测试写死数字而误报。
    final builtinLabel = _withCommas(kBuiltinEffectiveGlossaryCount);
    expect(find.text(builtinLabel), findsOneWidget);
    expect(find.byKey(const Key('dashboard_metric_我的词条')), findsOneWidget);
    expect(find.text('1'), findsWidgets);
    expect(find.byKey(const Key('dashboard_metric_后台任务')), findsOneWidget);
    expect(find.byKey(const Key('dashboard_metric_Java 环境')), findsOneWidget);
    expect(find.text('进入游戏中心检测'), findsOneWidget,
        reason: '游戏中心页未访问过时不伪造 Java 数量');
  });

  testWidgets('快速开始六项齐备，点击跳转到对应功能页', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final tmp = Directory.systemTemp.createTempSync('cockpit_quick');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final cfg = await cfgIn(tmp);
    await pumpHome(tester, cfg);

    for (final tab in [9, 10, 15, 2, 16, 17]) {
      expect(find.byKey(Key('dashboard_quick_$tab')), findsOneWidget);
    }

    // 图标放大：快速开始卡片的图标尺寸不小于 24（旧版 19 偏小不美观）。
    final quickIcons = find.descendant(
      of: find.byKey(const Key('dashboard_quick_9')),
      matching: find.byType(Icon),
    );
    final icon = tester.widget<Icon>(quickIcons.first);
    expect(icon.size, greaterThanOrEqualTo(24),
        reason: '快速开始图标应足够大、清晰美观');

    await tester.tap(find.byKey(const Key('dashboard_quick_16')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.takeException(), isNull);
    expect(find.text('存档管理'), findsWidgets);
  });

  testWidgets('侧栏可折叠到 56px，折叠态点分组图标可重新展开', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final tmp = Directory.systemTemp.createTempSync('cockpit_collapse');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final cfg = await cfgIn(tmp);
    await pumpHome(tester, cfg);

    // 默认展开：入口在树里。
    expect(find.byKey(const Key('cockpit_nav_10')), findsOneWidget);
    await tester.tap(find.byKey(const Key('cockpit_sidebar_toggle')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // 折叠态：只剩分组图标，入口文字移除。
    // 「展开侧栏」tooltip 现在有两处（侧栏内汉堡 + 标题栏左上角抽屉按钮）。
    expect(find.byTooltip('展开侧栏'), findsNWidgets(2));
    expect(find.byKey(const Key('cockpit_nav_10')), findsNothing);
    for (final label in ['开始', '汉化', '游戏工具', '系统']) {
      expect(find.byTooltip(label), findsOneWidget);
    }

    await tester.tap(find.byTooltip('汉化'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('cockpit_sidebar_toggle')), findsWidgets);
    expect(find.byKey(const Key('cockpit_nav_10')), findsOneWidget);
  });

  testWidgets('标题栏左上角抽屉按钮可切换侧栏展开/收起', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final tmp = Directory.systemTemp.createTempSync('cockpit_drawer');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final cfg = await cfgIn(tmp);
    await pumpHome(tester, cfg);

    // 左上角抽屉按钮存在（与侧栏顶部汉堡键不同）。
    final drawer = find.byKey(const Key('cockpit_drawer_toggle'));
    expect(drawer, findsOneWidget);
    expect(find.byTooltip('收起侧栏'), findsWidgets);
    expect(find.byKey(const Key('cockpit_nav_10')), findsOneWidget);

    // 点左上角按钮 → 侧栏收起。
    await tester.tap(drawer);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('cockpit_nav_10')), findsNothing);

    // 再点一次 → 侧栏展开回来。
    await tester.tap(drawer);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byKey(const Key('cockpit_nav_10')), findsOneWidget);
  });

  testWidgets('壁纸在任何透明度下都不再加毛玻璃滤镜', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final tmp = Directory.systemTemp.createTempSync('cockpit_wallpaper');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final cfg = await cfgIn(tmp);
    // 最小 1x1 透明 PNG，仅用于让 hasWallpaper 通过文件存在检查。
    final png = File('${tmp.path}${Platform.pathSeparator}bg.png');
    png.writeAsBytesSync(Uint8List.fromList([
      0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, //
      0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, //
      0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, //
      0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, //
      0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41, //
      0x54, 0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0xF0, //
      0x1F, 0x00, 0x05, 0x00, 0x01, 0xFF, 0x9E, 0xDB, //
      0xEE, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, //
      0x44, 0xAE, 0x42, 0x60, 0x82, //
    ]));
    cfg.wallpaperPath = png.path;

    // 毛玻璃已移除：任何透明度下壁纸都直接铺图，不加滤镜层。
    for (final opacity in [0.18, 0.9]) {
      cfg.wallpaperOpacity = opacity;
      await pumpHome(tester, cfg);
      expect(find.byType(ImageFiltered), findsNothing,
          reason: '透明度 $opacity 下不应再加模糊');
      expect(find.byType(Image), findsWidgets,
          reason: '透明度 $opacity 下壁纸仍应正常显示');
    }
  });
}
