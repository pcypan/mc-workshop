/// 整合包中心 UI 渲染回归。独立文件：widget binding 会拦截 HttpClient，
/// 不能和真实本地 HTTP 下载测试放在同一个 test 文件里。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/modpack_tab.dart';

void main() {
  testWidgets('合并后的整合包中心渲染无布局异常', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('pack_ui');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox.expand(
            child: ModpackTab(
              cfg: AppConfig(dataDir: tmp.path),
              onLog: (_) {},
              onWarn: (_) {},
              onNavigateDownload: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('整合包汉化'), findsOneWidget);
    expect(find.text('安装到游戏实例'), findsOneWidget);
    expect(find.text('一键汉化工作流'), findsOneWidget);
    // 放入即一键汉化：单按钮流水线入口，未选包时禁用但文案可见。
    expect(find.textContaining('一键汉化并打包'), findsWidgets);
    // 手动三步（进阶）保留：解析 / 汉化 / 重打包文案仍可见。
    expect(find.textContaining('解析目录'), findsWidgets);
    expect(find.textContaining('一键汉化'), findsWidgets);
    expect(find.textContaining('一键重打包'), findsWidgets);
    // 保留跳到汉化工坊精细设置的入口（需解包后才显示，这里仅校验无异常）。
    expect(tester.takeException(), isNull);
  });
}
