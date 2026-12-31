/// 原版游戏下载模块：PCL 版本分组规则 + 独立入口渲染回归。
library;

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/download_center_panel.dart';
import 'package:mc_localizer_flutter/launcher/downloader.dart';
import 'package:mc_localizer_flutter/launcher/mod_center.dart';
import 'package:mc_localizer_flutter/launcher/loader_missing_check.dart';
import 'package:mc_localizer_flutter/launcher/vanilla_versions.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';
import 'package:mc_localizer_flutter/vanilla_download_tab.dart';

RemoteVersion v(String id, String type) =>
    RemoteVersion(id, type, '', DateTime(2024, 6, 1));

void main() {
  group('PCL 版本分组', () {
    test('正式版/快照/远古版正确归类', () {
      expect(vanillaGroupOf(v('1.21.1', 'release')), VanillaGroup.release);
      expect(vanillaGroupOf(v('1.21.1-rc1', 'release')), VanillaGroup.release);
      expect(vanillaGroupOf(v('25w14a', 'snapshot')), VanillaGroup.snapshot);
      expect(vanillaGroupOf(v('1.12.2', 'old_release')), VanillaGroup.ancient);
      expect(vanillaGroupOf(v('b1.8.1', 'old_beta')), VanillaGroup.ancient);
      expect(vanillaGroupOf(v('a1.2.0', 'old_alpha')), VanillaGroup.ancient);
    });

    test('愚人节版按 id 白名单与特征识别，优先于 type', () {
      expect(
        vanillaGroupOf(v('24w14potato', 'snapshot')),
        VanillaGroup.aprilFools,
      );
      expect(
        vanillaGroupOf(v('20w14infinite', 'snapshot')),
        VanillaGroup.aprilFools,
      );
      expect(
        vanillaGroupOf(v('25w14craftmine', 'snapshot')),
        VanillaGroup.aprilFools,
      );
      expect(vanillaGroupOf(v('2.0', 'release')), VanillaGroup.aprilFools);
      // 普通快照不能被误判
      expect(vanillaGroupOf(v('25w10a', 'snapshot')), VanillaGroup.snapshot);
    });

    test('groupVanillaVersions 保持相对顺序且不丢版本', () {
      final list = [
        v('1.21.1', 'release'),
        v('25w14a', 'snapshot'),
        v('1.20.4', 'release'),
        v('24w14potato', 'snapshot'),
        v('1.7.10', 'old_release'),
        v('1.2.5', 'old_release'),
      ];
      final g = groupVanillaVersions(list);
      expect(g[VanillaGroup.release]!.map((e) => e.id), ['1.21.1', '1.20.4']);
      expect(g[VanillaGroup.snapshot]!.map((e) => e.id), ['25w14a']);
      expect(g[VanillaGroup.aprilFools]!.map((e) => e.id), ['24w14potato']);
      expect(g[VanillaGroup.ancient]!.map((e) => e.id), ['1.7.10', '1.2.5']);
      expect(
        g.values.fold<int>(0, (n, l) => n + l.length),
        list.length,
        reason: '所有版本都要归入某一组',
      );
    });

    test('latestReleaseAndSnapshot 取各组最新一条', () {
      final (rel, snap) = latestReleaseAndSnapshot([
        v('25w14a', 'snapshot'),
        v('1.21.1', 'release'),
        v('25w15a', 'snapshot'),
        v('1.21.0', 'release'),
      ]);
      expect(rel!.id, '1.21.1');
      expect(snap!.id, '25w14a', reason: '清单按新到旧，取第一条快照');
    });
  });

  testWidgets('资源包/光影/数据包入口：初始分类正确定位并渲染对应提示', (tester) async {
    for (final (kind, hint) in [
      (CenterKind.resourcepack, '搜资源包名称 / 中文名（留空看热门）'),
      (CenterKind.shader, '搜光影名称 / 中文名（留空看热门）'),
      (CenterKind.datapack, '搜数据包名称 / 中文名（留空看热门）'),
    ]) {
      // 每轮先卸载上一轮的树，避免相同结构下 Flutter 复用 State 导致
      // initState 不再执行（initialKind 是 initState 里应用的）。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        MaterialApp(
          key: ValueKey(kind.name),
          theme: buildMcTheme(Brightness.light),
          home: Scaffold(
            body: Builder(
              builder: (ctx) => SizedBox.expand(
                child: DownloadCenterPanel(
                  c: McColors.of(ctx),
                  mcDir: '',
                  modsDir: '',
                  gameVersion: '',
                  loader: '',
                  onLog: (_) {},
                  onWarn: (_) {},
                  onInstalled: () {},
                  initialKind: kind,
                  browseOnStart: false, // 只校验初始分类，不发网络请求
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text(hint), findsOneWidget, reason: '${kind.name} 初始分类未生效');
      // 数据包类别表存在且与 kind 匹配
      expect(centerCategories(kind).isNotEmpty, isTrue);
    }
  });

  testWidgets('原版游戏页：四组版本卡 + 右侧安装卡（效果图 16）', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('vanilla_pcl_flow');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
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
            versionFetcher: (source) async => [
              v('1.21.1', 'release'),
              v('1.20.6', 'release'),
              v('25w10a', 'snapshot'),
            ],
            loaderVersionsFetcher: (kind, mc) async =>
                kind == ModLoaderKind.fabric
                    ? ['0.16.14', '0.16.13', '0.16.9']
                    : ['47.4.0', '47.2.0'],
            probeLoaders: false, // 不联网解析 Forge/NeoForge 版本
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 四组版本卡 + 右侧安装卡同屏展示
    expect(find.text('安装新游戏'), findsOneWidget);
    for (final label in ['最新正式版', '预览与快照', '经典版本', '历史与愚人节']) {
      expect(find.text(label), findsOneWidget, reason: '缺分组卡 $label');
    }
    expect(find.text('Minecraft 1.21.1 · 最新正式版'), findsOneWidget);
    for (final label in ['Fabric', 'Forge', 'NeoForge', 'OptiFine', '纯原版']) {
      expect(find.text(label), findsOneWidget, reason: '缺加载器 $label');
    }
    expect(find.text('下载并安装 1.21.1'), findsOneWidget);
    expect(find.text('已选择（自动最新）'), findsNothing);

    // 选中 Fabric 后再点一次取消
    await tester.tap(find.text('Fabric'));
    await tester.pumpAndSettle();
    expect(find.text('已选择（自动最新）'), findsOneWidget);
    expect(find.text('下载并安装 1.21.1 · Fabric'), findsOneWidget);

    // 点击加载器版本区域可打开版本选择弹窗并指定版本
    await tester.tap(find.text('加载器版本'));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const Key('vanilla_loader_versions_dialog')),
      findsOneWidget,
    );
    expect(find.byKey(const Key('vanilla_loader_version_auto')), findsOneWidget);
    await tester.tap(find.byKey(const Key('vanilla_loader_version_0.16.14')));
    await tester.pumpAndSettle();
    expect(find.text('Fabric Loader 0.16.14'), findsOneWidget);
    expect(find.text('已选择 · 点击更换'), findsOneWidget);
    expect(find.text('下载并安装 1.21.1 · Fabric'), findsOneWidget);

    // 再次打开可切回自动最新（并验证搜索）
    await tester.tap(find.text('加载器版本'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const Key('vanilla_loader_versions_search')),
      '0.16.9',
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('vanilla_loader_version_0.16.9')), findsOneWidget);
    expect(find.byKey(const Key('vanilla_loader_version_0.16.13')), findsNothing);
    await tester.tap(find.byKey(const Key('vanilla_loader_version_auto')));
    await tester.pumpAndSettle();
    expect(find.text('已选择（自动最新）'), findsOneWidget);

    await tester.tap(find.text('Fabric'));
    await tester.pumpAndSettle();
    expect(find.text('已选择（自动最新）'), findsNothing);
    expect(find.text('下载并安装 1.21.1'), findsOneWidget);

    // 点左侧其它版本，右侧选中版本同步更新
    await tester.tap(find.text('1.20.6'));
    await tester.pumpAndSettle();
    expect(find.text('Minecraft 1.20.6 · 正式版'), findsOneWidget);
    expect(find.text('下载并安装 1.20.6'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('无缓存时先铺固定骨架（最新版本 + 四个分组卡）', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('vanilla_skeleton');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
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
            autoLoad: false, // 不联网：只验证骨架
          ),
        ),
      ),
    );
    await tester.pump();

    // 页面结构固定：四张分组卡和右侧安装卡立刻在，不出现整屏转圈。
    expect(find.text('安装新游戏'), findsOneWidget);
    for (final label in ['最新正式版', '预览与快照', '经典版本', '历史与愚人节']) {
      expect(find.text(label), findsOneWidget, reason: '缺分组卡 $label');
    }
    expect(find.textContaining('正在获取最新正式版'), findsOneWidget);
    expect(find.text('获取中…'), findsNWidgets(4));
    expect(tester.takeException(), isNull);
  });

  testWidgets('有本地缓存时进页面直接显示版本，不必等网络', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('vanilla_cache');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    File('${tmp.path}${Platform.pathSeparator}vanilla_manifest_cache.json')
        .writeAsStringSync(
          jsonEncode({
            'savedAt': '2026-12-01T00:00:00.000',
            'versions': [
              {
                'id': '1.21.1',
                'type': 'release',
                'url': '',
                'releaseTime': '2024-06-01T00:00:00.000',
              },
              {
                'id': '1.20.6',
                'type': 'release',
                'url': '',
                'releaseTime': '2024-04-01T00:00:00.000',
              },
            ],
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
            autoLoad: false,
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('1.21.1'), findsWidgets);
    expect(find.text('1.20.6'), findsWidgets);
    expect(find.textContaining('本地缓存'), findsOneWidget);
    expect(find.text('获取中…'), findsNothing);
  });

  testWidgets('分组卡可打开完整版本清单，支持搜索和选择旧版本', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('vanilla_all_list');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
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
            versionFetcher: (source) async => [
              v('1.21.1', 'release'),
              v('1.20.6', 'release'),
              v('1.20.4', 'release'),
              v('1.20.1', 'release'),
              v('1.19.4', 'release'),
              v('1.19.2', 'release'),
            ],
            probeLoaders: false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 分组卡预览保持精简，但标明总数并提供“查看全部”。
    expect(find.text('6 个'), findsOneWidget);
    expect(find.byKey(const Key('vanilla_group_all_最新正式版')), findsOneWidget);
    expect(find.text('1.20.1'), findsNothing);

    await tester.tap(find.byKey(const Key('vanilla_group_all_最新正式版')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('vanilla_all_versions_dialog')), findsOneWidget);
    expect(find.text('最新正式版 · 共 6 个'), findsOneWidget);
    expect(find.text('1.20.1'), findsOneWidget);
    expect(find.text('1.19.2'), findsOneWidget);

    await tester.enterText(
      find.byKey(const Key('vanilla_all_versions_search')),
      '1.19.2',
    );
    await tester.pumpAndSettle();
    expect(find.text('1.20.1'), findsNothing);
    expect(find.text('1.19.2'), findsWidgets);

    await tester.tap(find.byKey(const Key('vanilla_dialog_version_row_1.19.2')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('vanilla_all_versions_dialog')), findsNothing);
    expect(find.text('Minecraft 1.19.2 · 正式版'), findsOneWidget);
    expect(find.text('下载并安装 1.19.2'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  test('数据包两平台映射：MR datapack / CF 6945', () {
    expect(centerCategories(CenterKind.datapack).first.key, 'adventure');
    // _mrType / _cfClass 为私有函数，这里用 centerCategories 的 slug 间接验证
    // MR 侧类别 slug 均非空（会作为 facets categories 使用）
    for (final cat in centerCategories(CenterKind.datapack)) {
      expect(cat.mrSlug, isNotEmpty);
    }
  });
}
