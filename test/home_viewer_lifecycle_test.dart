/// 首页 WebView2 生命周期：失焦/最小化或游戏运行时释放，恢复时再按需重建。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/ui/launch_home.dart';
import 'package:webview_flutter_windows/webview_flutter_windows.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('首页舞台只在已挂载且未暂停时持有 WebView', () {
    expect(homeViewerShouldRun(mounted: false, suspended: false), isFalse);
    expect(homeViewerShouldRun(mounted: false, suspended: true), isFalse);
    expect(homeViewerShouldRun(mounted: true, suspended: true), isFalse);
    expect(homeViewerShouldRun(mounted: true, suspended: false), isTrue);
  });

  testWidgets('游戏启动准备态不创建首页 WebView，并显示可恢复占位', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 820));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final tempDir = Directory.systemTemp.createTempSync('home_viewer_gate_');
    addTearDown(() {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });

    var snapshot = const LaunchHomeSnapshot(
      username: '验收员',
      instanceName: 'DeceasedCraft',
      instanceMeta: 'Forge 1.20.1',
      ready: true,
      running: false,
      preparing: true,
      preparationMessage: '正在启动游戏…',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LaunchHomePage(
            cfg: AppConfig(dataDir: tempDir.path),
            snapshotProvider: () => snapshot,
            onLaunch: () async {},
            onStop: () async {},
            onVersionSelect: () {},
            onInstanceSettings: () {},
            onAccount: () {},
            onOpenSkinLibrary: () {},
            onOpenSkinEdit: () {},
            onOpenSkinCraft: () {},
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const Key('home_viewer_suspended')), findsOneWidget);
    expect(find.text('游戏运行中，3D 舞台已暂停'), findsOneWidget);
    expect(find.byType(Webview), findsNothing);

    // 游戏真正运行期间仍然卸载；不会因准备态结束而提前重建。
    snapshot = const LaunchHomeSnapshot(
      username: '验收员',
      instanceName: 'DeceasedCraft',
      instanceMeta: 'Forge 1.20.1',
      ready: true,
      running: true,
      preparing: false,
      preparationMessage: '',
    );
    await tester.pump(const Duration(milliseconds: 750));
    expect(find.byKey(const Key('home_viewer_suspended')), findsOneWidget);
    expect(find.text('游戏运行中，3D 舞台已暂停'), findsOneWidget);
    expect(find.byType(Webview), findsNothing);
  });

  testWidgets('窗口最小化事件切到暂停占位，恢复事件重新请求舞台', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1280, 820));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final tempDir = Directory.systemTemp.createTempSync('home_viewer_min_');
    addTearDown(() {
      try {
        tempDir.deleteSync(recursive: true);
      } catch (_) {}
    });
    final snapshot = const LaunchHomeSnapshot(
      username: '验收员',
      instanceName: 'DeceasedCraft',
      instanceMeta: 'Forge 1.20.1',
      ready: true,
      running: false,
      preparing: false,
      preparationMessage: '',
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: LaunchHomePage(
            cfg: AppConfig(dataDir: tempDir.path),
            snapshotProvider: () => snapshot,
            onLaunch: () async {},
            onStop: () async {},
            onVersionSelect: () {},
            onInstanceSettings: () {},
            onAccount: () {},
            onOpenSkinLibrary: () {},
            onOpenSkinEdit: () {},
            onOpenSkinCraft: () {},
          ),
        ),
      ),
    );
    await tester.pump();
    final state = tester.state<LaunchHomeState>(find.byType(LaunchHomePage));

    state.onWindowMinimize();
    await tester.pump();
    expect(find.byKey(const Key('home_viewer_suspended')), findsOneWidget);
    expect(find.text('窗口已最小化，3D 舞台已暂停'), findsOneWidget);
    expect(find.byType(Webview), findsNothing);

    state.onWindowRestore();
    await tester.pump();
    // 恢复会重新走初始化；测试宿主没有原生 WebView2，因此最终应落到原错误态，
    // 而不是永远停在“已暂停”占位。
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      if (find.text('3D 预览不可用').evaluate().isNotEmpty) break;
    }
    expect(find.byKey(const Key('home_viewer_suspended')), findsNothing);
    expect(find.text('3D 预览不可用'), findsOneWidget);
  });
}
