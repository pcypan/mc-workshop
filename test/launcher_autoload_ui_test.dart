/// 「点进去就有内容」：原版游戏页进入即自动取版本清单。
///
/// 之前是空白引导，要手动点「获取版本清单」才出列表；改为进入即自动加载
/// 后，这里用注入的取数函数（不联网）验证首屏直接渲染版本。
library;

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/launcher/downloader.dart';
import 'package:mc_localizer_flutter/vanilla_download_tab.dart';

RemoteVersion _v(String id) =>
    RemoteVersion(id, 'release', '', DateTime(2024, 6, 1));

void main() {
  testWidgets('原版游戏页进入即自动列出可选版本', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('autoload_vanilla');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VanillaDownloadTab(
            cfg: AppConfig(dataDir: tmp.path),
            onLog: (_) {},
            onWarn: (_) {},
            onInstalled: () {},
            versionFetcher: (source) async {
              calls++;
              return [_v('1.21.1'), _v('1.20.6')];
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(calls, 1);
    expect(find.text('1.21.1'), findsWidgets);
    expect(find.text('刷新'), findsOneWidget);
  });

  testWidgets('原版下载默认落在软件安装目录，不跟随游戏中心目录', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('vanilla_default_dir');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    // 游戏中心指向 PCL 的整合包实例：原版下载不该被它带偏。
    File('${tmp.path}${Platform.pathSeparator}launcher.json').writeAsStringSync(
      jsonEncode({
        'minecraftDir': 'D:${Platform.pathSeparator}other${Platform.pathSeparator}.minecraft',
      }),
    );
    await tester.binding.setSurfaceSize(const Size(1400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VanillaDownloadTab(
            cfg: AppConfig(dataDir: tmp.path),
            onLog: (_) {},
            onWarn: (_) {},
            onInstalled: () {},
            versionFetcher: (source) async => [_v('1.21.1')],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 默认 = 安装目录下的 .minecraft（版本落在其下 versions/），
    // 不跟随 launcher.json 里游戏中心指向的目录。
    // 新 UI 的目录行显示 "<游戏根>/versions"（默认 = 软件安装目录下 .minecraft），
    // 不跟随 launcher.json 里游戏中心指向的目录。
    expect(
      find.textContaining(
        '${AppConfig.defaultMinecraftRoot()}${Platform.pathSeparator}versions',
      ),
      findsOneWidget,
    );
  });
}
