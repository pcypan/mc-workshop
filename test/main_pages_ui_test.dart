/// 主界面（启动页）+ 设置页渲染冒烟测试：检测布局溢出与关键控件存在。
/// 独立文件：widget binding 会拦截 HttpClient。
library;

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/launcher_tab.dart';
import 'package:mc_localizer_flutter/settings_tab.dart';

AppConfig _cfg(String dir) => AppConfig(dataDir: dir);

Widget _wrap(Widget child) => MaterialApp(
      theme: ThemeData(brightness: Brightness.dark),
      home: Scaffold(body: SizedBox.expand(child: child)),
    );

void main() {
  for (final (label, size) in <(String, Size)>[
    ('宽屏', const Size(1280, 800)),
    ('窄屏', const Size(760, 620)),
  ]) {
    testWidgets('版本管理栏安装整合包按钮触发宿主弹窗（$label）', (tester) async {
      final tmp = Directory.systemTemp.createTempSync('launch_pack_ui');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final fakeMc = Directory('${tmp.path}${Platform.pathSeparator}.minecraft')
        ..createSync();
      File('${tmp.path}${Platform.pathSeparator}launcher.json').writeAsStringSync(
        jsonEncode({'minecraftDir': fakeMc.path}),
      );
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final calls = <String>[];
      await tester.pumpWidget(_wrap(LauncherTab(
        cfg: _cfg(tmp.path),
        onLog: (_) {},
        onWarn: (_) {},
        onModpackInstall: calls.add,
      )));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final btn = find.widgetWithText(FilledButton, '安装整合包');
      expect(btn, findsOneWidget);
      await tester.tap(btn);
      expect(calls, ['']);
      expect(tester.takeException(), isNull);
    });
    testWidgets('启动页渲染无布局异常（$label）', (tester) async {
      final tmp = Directory.systemTemp.createTempSync('launch_ui');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      // 隔离测试机真实游戏目录：指定一个空的 .minecraft，
      // 否则 _bootstrap 会扫到真实 mods 并启动 isolate，导致 pumpAndSettle 超时。
      final fakeMc = Directory('${tmp.path}${Platform.pathSeparator}.minecraft')
        ..createSync();
      File('${tmp.path}${Platform.pathSeparator}launcher.json').writeAsStringSync(
        jsonEncode({'minecraftDir': fakeMc.path}),
      );
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(_wrap(LauncherTab(
        cfg: _cfg(tmp.path),
        onLog: (_) {},
        onWarn: (_) {},
      )));
      // 启动页 initState 会真实扫盘 + 查注册表探测 Java（慢），且探测期间
      // _probingJava 的 CircularProgressIndicator 是无限动画，pumpAndSettle
      // 永远等不到稳定帧。这里只验证首帧布局，用有限次 pump 即可。
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      // 启动页作为主界面，至少有启动相关文案
      final hasLaunchText = find.textContaining('启动').evaluate().isNotEmpty ||
          find.textContaining('游戏').evaluate().isNotEmpty;
      expect(hasLaunchText, isTrue);
      // 三张指标卡 + 下划线页签（设置/模组/日志/崩溃）；
      // 联机已提升为顶栏独立入口，不再在游戏中心重复占页签。
      expect(find.text('已装模组'), findsOneWidget);
      expect(find.text('内存分配'), findsOneWidget);
      expect(find.text('Java 版本'), findsOneWidget);
      expect(find.text('崩溃'), findsOneWidget);
      expect(find.text('联机'), findsNothing);
      expect(find.text('下载中心'), findsNothing);
      // 速赢项 1：PCL2 一键迁移入口
      expect(find.text('导入 PCL'), findsOneWidget);
      // 本轮：左侧板块变成版本管理，顶部改为「选择扫描目录」，
      // Java 扫把按钮紧贴「Java 版本」指标卡。
      expect(find.text('版本管理'), findsWidgets);
      expect(find.text('选择扫描目录'), findsOneWidget);
      // 顶部快捷区：「安装游戏」与扫描/刷新/导入 PCL 并排，跳到原版游戏页；
      // 「安装整合包」跳到资源下载 → 整合包页（顶部常驻整合包安装卡）。
      expect(find.byIcon(Icons.install_desktop), findsOneWidget);
      expect(find.text('安装整合包'), findsOneWidget);
      // 扫把按钮在探测中显示进度圈、探测完显示扫把图标，两者皆表明入口存在。
      // 修复 isolate 后探测会真实运行，首帧 300ms 时可能仍处 probing 状态。
      expect(
        find.byIcon(Icons.cleaning_services_outlined).evaluate().isNotEmpty ||
            find.byType(CircularProgressIndicator).evaluate().isNotEmpty,
        isTrue,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('设置页渲染无布局异常（$label）', (tester) async {
      final tmp = Directory.systemTemp.createTempSync('settings_ui');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(_wrap(SettingsTab(
        cfg: _cfg(tmp.path),
        onLog: (_) {},
      )));
      await tester.pumpAndSettle();

      // 新设置导航按分组懒渲染：先点左侧「关于与更新」分组，再断言关于区块。
      await tester.tap(find.byKey(const Key('settings_nav_about')));
      await tester.pumpAndSettle();
      expect(find.text('MC 汉化启动器'), findsWidgets);
      expect(find.textContaining('一站式').evaluate().isNotEmpty, isTrue);
      expect(find.textContaining('最后更新').evaluate().isNotEmpty, isTrue);
      expect(find.text('更新日志'), findsOneWidget);
      // 设置页包含「检查更新」区块（位于关于与引导下方，窄屏需滚动到可见）。
      for (var i = 0; i < 20; i++) {
        if (find.textContaining('检查更新').evaluate().isNotEmpty) break;
        await tester.drag(find.byType(ListView).first, const Offset(0, -220));
        await tester.pumpAndSettle();
      }
      expect(
        find.textContaining('检查更新').evaluate().isNotEmpty,
        isTrue,
      );
      // 便携版下载入口在更新区块，需继续滚动到可见后再断言。
      for (var i = 0; i < 20; i++) {
        if (find.byKey(const Key('settings_download_portable')).evaluate().isNotEmpty) {
          break;
        }
        await tester.drag(find.byType(ListView).first, const Offset(0, -220));
        await tester.pumpAndSettle();
      }
      expect(
        find.byKey(const Key('settings_download_portable')),
        findsOneWidget,
        reason: '设置更新页应有「下载便携版」按钮',
      );
      expect(find.text('下载便携版'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('左侧版本管理栏空态与扫描入口', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('launch_lib');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final fakeMc = Directory('${tmp.path}${Platform.pathSeparator}.minecraft')
      ..createSync();
    File('${tmp.path}${Platform.pathSeparator}launcher.json').writeAsStringSync(
      jsonEncode({'minecraftDir': fakeMc.path}),
    );
    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(_wrap(LauncherTab(
      cfg: _cfg(tmp.path),
      onLog: (_) {},
      onWarn: (_) {},
    )));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // 左侧栏默认空态：引导用户去顶部选扫描目录。
    expect(find.textContaining('还没有扫描到游戏'), findsOneWidget);
    expect(find.text('指定游戏目录'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
