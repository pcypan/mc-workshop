/// 下载中心 UI 渲染回归：验证新增的分类/来源/状态/失败项图标
/// 不会引起布局溢出或异常。独立文件：widget binding 会拦截 HttpClient。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/download_center_panel.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';

void main() {
  testWidgets('下载中心渲染无布局异常且分类图标齐全', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('dc_ui');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late McColors c;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildMcTheme(Brightness.dark),
        home: Scaffold(
          body: Builder(
            builder: (ctx) {
              c = McColors.of(ctx);
              return SizedBox.expand(
                child: DownloadCenterPanel(
                  c: c,
                  mcDir: tmp.path,
                  modsDir: '${tmp.path}${Platform.pathSeparator}mods',
                  gameVersion: '1.21.1',
                  loader: 'forge',
                  onLog: (_) {},
                  onWarn: (_) {},
                  onInstalled: () {},
                  browseOnStart: false, // 离线渲染：不自动拉热门
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 四个分类标签文字仍在
    expect(find.text('模组'), findsOneWidget);
    expect(find.text('资源包'), findsOneWidget);
    expect(find.text('光影'), findsOneWidget);
    expect(find.text('整合包'), findsWidgets);
    // 分类前置图标存在
    expect(find.byIcon(Icons.extension_outlined), findsWidgets);
    expect(find.byIcon(Icons.wallpaper_outlined), findsWidgets);
    expect(find.byIcon(Icons.brightness_7_outlined), findsWidgets);
    expect(find.byIcon(Icons.inventory_2_outlined), findsWidgets);
    // 来源筛选图标与搜索图标
    expect(find.byIcon(Icons.filter_alt_outlined), findsOneWidget);
    expect(find.byIcon(Icons.search), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
