/// 「资源获取下载 → 整合包汉化 → 游戏中心安装」三段联动的 UI 回归。
/// 独立文件：widget binding 会拦截 HttpClient，不与真实下载测试混放。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/download_center_panel.dart';
import 'package:mc_localizer_flutter/launcher/launcher_store.dart';
import 'package:mc_localizer_flutter/launcher_panels.dart';
import 'package:mc_localizer_flutter/modpack_tab.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';

void main() {
  testWidgets('整合包下载完成弹窗：去汉化 / 稍后再说', (tester) async {
    bool? goResult;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (ctx) => ElevatedButton(
            onPressed: () async {
              goResult = await showGoLocalizeAfterDownloadDialog(
                ctx,
                fileName: 'demo.mrpack',
                path: r'D:\packs\demo.mrpack',
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    ));

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('整合包下载完成'), findsOneWidget);
    expect(find.textContaining('demo.mrpack'), findsWidgets);
    expect(find.text('去汉化'), findsOneWidget);
    expect(find.text('稍后再说'), findsOneWidget);

    await tester.tap(find.text('稍后再说'));
    await tester.pumpAndSettle();
    expect(goResult, isFalse);

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('去汉化'));
    await tester.pumpAndSettle();
    expect(goResult, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('清单型整合包（无 mods 文件夹）提示先安装，按钮为去安装', (tester) async {
    bool? goResult;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (ctx) => ElevatedButton(
            onPressed: () async {
              goResult = await showGoLocalizeAfterDownloadDialog(
                ctx,
                fileName: 'pack.mrpack',
                path: r'D:\packs\pack.mrpack',
                hasModsFolder: false,
              );
            },
            child: const Text('open-no-mods'),
          ),
        ),
      ),
    ));

    await tester.tap(find.text('open-no-mods'));
    await tester.pumpAndSettle();
    expect(find.text('整合包下载完成'), findsOneWidget);
    expect(find.textContaining('本包不包含 mod 文件夹'), findsOneWidget);
    expect(find.textContaining('需要先安装后才能汉化'), findsOneWidget);
    expect(find.text('去安装'), findsOneWidget);
    expect(find.text('去汉化'), findsNothing);

    await tester.tap(find.text('去安装'));
    await tester.pumpAndSettle();
    expect(goResult, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('自带 mod 文件夹的整合提示去汉化（显式 true）', (tester) async {
    bool? goResult;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (ctx) => ElevatedButton(
            onPressed: () async {
              goResult = await showGoLocalizeAfterDownloadDialog(
                ctx,
                fileName: 'lazy.zip',
                path: r'D:\packs\lazy.zip',
                hasModsFolder: true,
              );
            },
            child: const Text('open-with-mods'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open-with-mods'));
    await tester.pumpAndSettle();
    expect(find.textContaining('本包自带 mod 文件夹'), findsOneWidget);
    expect(find.text('去汉化'), findsOneWidget);
    expect(find.text('去安装'), findsNothing);
    await tester.tap(find.text('去汉化'));
    await tester.pumpAndSettle();
    expect(goResult, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('带入下载包路径后，整合包汉化页出现去游戏中心安装按钮', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('link_modpack');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final pack = File('${tmp.path}${Platform.pathSeparator}demo.mrpack')
      ..writeAsBytesSync([1, 2, 3]);
    await tester.binding.setSurfaceSize(const Size(1400, 2200));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    String? installed;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox.expand(
            child: ModpackTab(
              cfg: AppConfig(dataDir: tmp.path),
              onLog: (_) {},
              onWarn: (_) {},
              pendingPackPath: pack.path,
              onInstallInLauncher: (p) => installed = p,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 下载完成带入的包被自动识别，并可作为待安装产物。
    expect(find.textContaining('已带入刚下载的整合包'), findsOneWidget);
    expect(find.text('去游戏中心安装整合包'), findsOneWidget);
    expect(find.textContaining('待安装：demo.mrpack'), findsOneWidget);

    await tester.tap(find.text('去游戏中心安装整合包'));
    await tester.pumpAndSettle();
    expect(installed, pack.path);
    expect(tester.takeException(), isNull);
  });

  testWidgets('游戏中心安装面板显示汉化整合包待安装卡片', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('link_install');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final pack = File('${tmp.path}${Platform.pathSeparator}demo.mrpack')
      ..writeAsBytesSync([1, 2, 3]);
    await tester.binding.setSurfaceSize(const Size(1200, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: buildMcTheme(Brightness.dark),
        home: Scaffold(
          body: Builder(
            builder: (ctx) => SizedBox.expand(
              child: InstallPanel(
                c: McColors.of(ctx),
                store: LauncherStore.load(tmp.path),
                dataDir: tmp.path,
                cfg: AppConfig(dataDir: tmp.path),
                instance: null,
                javas: const [],
                onLog: (_) {},
                onWarn: (_) {},
                onInstalled: () {},
                onJavaInstalled: () {},
                pendingModpackPath: pack.path,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 常驻整合包安装区：标题、安装目录行、选文件按钮始终在。
    expect(find.text('整合包安装'), findsOneWidget);
    expect(find.textContaining('安装目录：'), findsOneWidget);
    expect(find.text('更改'), findsOneWidget);
    expect(find.text('选择整合包文件…'), findsOneWidget);
    // 从整合包汉化带入的产物由常驻「安装整合包」按钮直接安装。
    expect(find.text('安装整合包'), findsOneWidget);
    expect(find.textContaining('demo.mrpack'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('游戏中心安装面板无待装产物时仍显示整合包安装按钮和目录按钮',
      (tester) async {
    final tmp = Directory.systemTemp.createTempSync('link_install_empty');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1200, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: buildMcTheme(Brightness.dark),
        home: Scaffold(
          body: Builder(
            builder: (ctx) => SizedBox.expand(
              child: InstallPanel(
                c: McColors.of(ctx),
                store: LauncherStore.load(tmp.path),
                dataDir: tmp.path,
                cfg: AppConfig(dataDir: tmp.path),
                instance: null,
                javas: const [],
                onLog: (_) {},
                onWarn: (_) {},
                onInstalled: () {},
                onJavaInstalled: () {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('整合包安装'), findsOneWidget);
    expect(find.text('选择整合包文件…'), findsOneWidget);
    expect(find.text('更改'), findsOneWidget);
    expect(find.text('安装整合包'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
