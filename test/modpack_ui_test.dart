/// 整合包中心 UI 渲染回归。独立文件：widget binding 会拦截 HttpClient，
/// 不能和真实本地 HTTP 下载测试放在同一个 test 文件里。
library;

import 'dart:io';

import 'package:archive/archive.dart';
import 'package:material_ui/material_ui.dart';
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
    // 选择整合包 → 一键汉化 → 去资源下载页安装整合包 → 其他，顺序由 build 保证。
    expect(find.text('一键汉化'), findsWidgets);
    // 放入即一键汉化：单按钮流水线入口，未选包时禁用但文案可见。
    expect(find.textContaining('一键汉化并打包'), findsWidgets);
    expect(find.text('游戏中心安装'), findsOneWidget);
    expect(find.text('去资源下载页安装整合包'), findsOneWidget);
    // 就地安装与游戏中心安装重复，已合并为唯一安装入口；目录设置并入分享面板。
    expect(find.text('安装到游戏实例'), findsNothing);
    expect(find.text('当前实例目录'), findsOneWidget);
    // 手动三步卡片已被一键汉化取代，不应再出现。
    expect(find.textContaining('解析目录'), findsNothing);
    expect(find.textContaining('一键重打包'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('选中整合包后可用清除按钮回到未选择状态', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('pack_clear');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final zipPath = '${tmp.path}${Platform.pathSeparator}demo.zip';
    final archive = Archive()
      ..addFile(ArchiveFile('mods/a.jar', 3, [1, 2, 3]));
    File(zipPath).writeAsBytesSync(ZipEncoder().encode(archive));

    final key = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox.expand(
            child: ModpackTab(
              key: key,
              cfg: AppConfig(dataDir: tmp.path),
              onLog: (_) {},
              onWarn: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('清除'), findsNothing);

    (key.currentState as dynamic).acceptPackPath(zipPath);
    await tester.pumpAndSettle();
    expect(find.text('清除'), findsOneWidget);
    // 选中包后才有补下 / 完整包入口（未选包时按钮不渲染）。
    expect(find.text('补充为完整包'), findsOneWidget);
    expect(find.text('仅补下（不汉化）'), findsOneWidget);

    await tester.tap(find.text('清除'));
    await tester.pumpAndSettle();
    expect(find.text('清除'), findsNothing);
    expect(find.text('补充为完整包'), findsNothing);
    expect(find.textContaining('支持 Modrinth .mrpack'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('翻译阶段 Mod 与手册类显示两条并列进度条', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox.expand(
            child: TranslateProgressCard(
              modProgress: 0.5,
              modStage: '词条 5/10',
              manualProgress: 0.25,
              manualStage: '手册类词条 1/4',
              bookCount: 1,
              ftbFiles: 1,
              textCount: 4,
              running: true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('翻译进度'), findsOneWidget);
    expect(find.text('Mod 词条翻译'), findsOneWidget);
    expect(find.text('手册类翻译'), findsOneWidget);
    expect(find.textContaining('Patchouli 1 本'), findsOneWidget);
    expect(find.textContaining('FTB 任务 1 份'), findsOneWidget);
    // 两条进度条上下并列：各自有 LinearProgressIndicator。
    expect(find.byType(LinearProgressIndicator), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });
}
