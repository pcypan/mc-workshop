/// 下载中心检索分类筛选 + 整合包独立下载入口的渲染回归。
/// 独立文件：widget binding 会拦截 HttpClient。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/download_center_panel.dart';
import 'package:mc_localizer_flutter/launcher/mod_center.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';

Widget _buildPanel({
  DownloadCenterSeed? seed,
  CenterKind? initialKind,
  bool withModpackCenter = true,
  String gameVersion = '1.21.1',
  String loader = 'forge',
}) {
  return MaterialApp(
    theme: buildMcTheme(Brightness.dark),
    home: Scaffold(
      body: Builder(
        builder: (ctx) => SizedBox.expand(
          child: DownloadCenterPanel(
            key: initialKind == null ? null : ValueKey(initialKind.name),
            c: McColors.of(ctx),
            mcDir: Directory.systemTemp.path,
            modsDir: '${Directory.systemTemp.path}${Platform.pathSeparator}mods',
            gameVersion: gameVersion,
            loader: loader,
            onLog: (_) {},
            onWarn: (_) {},
            onInstalled: () {},
            browseOnStart: false, // 离线渲染：不自动拉热门
            onOpenModpackCenter: withModpackCenter ? () {} : null,
            seed: seed,
            initialKind: initialKind,
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('四个检索筛选下拉渲染，且默认无重置按钮', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    // 放一条结果，避免命中新增的"空状态引导"面板（那里也有重置筛选按钮）。
    await tester.pumpWidget(_buildPanel(seed: DownloadCenterSeed(results: [
      CenterItem(platform: 'modrinth', id: 'jei', title: 'JEI'),
    ])));
    await tester.pumpAndSettle();

    // 类别 / 版本 / 加载器 / 排序 四个筛选标签
    expect(find.text('类别'), findsOneWidget);
    expect(find.text('版本'), findsOneWidget);
    expect(find.text('加载器'), findsOneWidget);
    expect(find.text('排序'), findsOneWidget);
    // 默认值文字
    expect(find.text('全部类别'), findsOneWidget);
    expect(find.text('相关度'), findsOneWidget);
    // 未改动筛选时不显示重置
    expect(find.text('重置筛选'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('无搜索结果时显示可操作的空状态引导', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(_buildPanel(seed: const DownloadCenterSeed()));
    await tester.pumpAndSettle();

    expect(find.textContaining('输入名称或中文名开始搜索'), findsOneWidget);
    expect(find.text('重置筛选'), findsOneWidget);
    expect(find.text('切换到双平台'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('整合包分类下：下载按钮变为「下载整合包」且有目录选择', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(_buildPanel(seed: DownloadCenterSeed(
      kind: CenterKind.modpack,
      results: [
        CenterItem(
          platform: 'modrinth',
          id: 'pack-1',
          title: '测试整合包',
          description: '一个整合包',
          gameCategories: const ['科技', '魔法'],
          gameVersions: const ['1.21.1'],
          downloads: 50000,
        ),
      ],
      selectedIndex: 0,
      files: [
        CenterFile(
          name: 'pack-1.0.0.mrpack',
          url: 'https://example.invalid/pack.mrpack',
          version: '1.0.0',
          gameVersions: const ['1.21.1'],
        ),
      ],
      pickedIndex: 0,
      status: '已选 1.0.0',
    )));
    await tester.pumpAndSettle();

    expect(find.text('下载整合包'), findsOneWidget);
    expect(find.text('下载安装'), findsNothing);
    expect(find.textContaining('下载目录：'), findsWidgets);
    expect(find.text('前往整合包汉化'), findsOneWidget);
    // 整合包结果行显示游戏类别（科技/魔法），版本行显示模组数量占位。
    expect(
        find.text('【科技/魔法】 · MC 1.21.1 · 5.0万次下载'), findsOneWidget);
    expect(find.textContaining('模组数'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('资源获取栏各独立入口按分类显示对应标题', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    for (final (kind, title) in <(CenterKind, String)>[
      (CenterKind.mod, 'Mod 下载'),
      (CenterKind.modpack, '整合包下载'),
      (CenterKind.resourcepack, '资源包下载'),
      (CenterKind.shader, '光影包下载'),
      (CenterKind.datapack, '数据包下载'),
    ]) {
      await tester.pumpWidget(_buildPanel(initialKind: kind));
      await tester.pumpAndSettle();
      expect(find.text(title), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('来源下拉含 MC百科(中文) 选项', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(_buildPanel(seed: const DownloadCenterSeed()));
    await tester.pumpAndSettle();

    // 打开来源下拉
    final dropdown = find.widgetWithText(
      DropdownButtonFormField<CenterPlatform>,
      '双平台',
    );
    expect(dropdown, findsOneWidget);
    await tester.tap(dropdown);
    await tester.pumpAndSettle();
    expect(find.text('MC百科(中文)'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('MC百科结果行显示中文平台标签与跳转说明', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(_buildPanel(seed: DownloadCenterSeed(
      results: [
        CenterItem(
          platform: 'mcmod',
          id: '459',
          title: '[JEI] JEI物品管理器',
          description: '用于查看物品及配方的模组',
          downloads: 0,
          pageUrl: 'https://www.mcmod.cn/class/459.html',
        ),
      ],
      status: '找到 1 个 MC百科中文结果（点行尾下载展开）',
    )));
    await tester.pumpAndSettle();

    expect(find.text('[JEI] JEI物品管理器'), findsOneWidget);
    expect(find.text('MC百科'), findsWidgets);
    expect(find.textContaining('点行尾下载展开'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('无整合包中心接入时只保留下载目录（安装已收进弹窗）', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(_buildPanel(
      seed: const DownloadCenterSeed(kind: CenterKind.modpack),
      withModpackCenter: false,
    ));
    await tester.pumpAndSettle();

    expect(find.textContaining('下载目录：'), findsWidgets);
    // 安装入口已收进「游戏中心 → 安装整合包」弹窗：本页只负责下载，
    // 不再有安装目录、选包按钮与可选 Mod 勾选。
    expect(find.textContaining('安装目录：'), findsNothing);
    expect(find.text('选择整合包文件…'), findsNothing);
    expect(find.text('同时安装可选 Mod（optional / required=false，默认不装）'),
        findsNothing);
    // 只剩下载目录的一个「更改」。
    expect(find.text('更改'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('分类栏含「更多」按钮，点击弹出整合包链接页', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(_buildPanel());
    await tester.pumpAndSettle();

    expect(find.text('更多'), findsOneWidget);
    await tester.tap(find.text('更多'));
    await tester.pump();
    // 弹窗出现（内部会真实爬取，这里只验证入口，不等待网络）。
    expect(find.text('更多整合包'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
