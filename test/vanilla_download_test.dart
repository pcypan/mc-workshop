/// 原版游戏下载模块：PCL 版本分组规则 + 独立入口渲染回归。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/download_center_panel.dart';
import 'package:mc_localizer_flutter/launcher/downloader.dart';
import 'package:mc_localizer_flutter/launcher/mod_center.dart';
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
      await tester.pumpWidget(MaterialApp(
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
      ));
      await tester.pumpAndSettle();
      expect(find.text(hint), findsOneWidget, reason: '${kind.name} 初始分类未生效');
      // 数据包类别表存在且与 kind 匹配
      expect(centerCategories(kind).isNotEmpty, isTrue);
    }
  });

  testWidgets('原版游戏页有「获取加载器」按钮，点击弹出选择对话框', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('vanilla_loader_btn');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VanillaDownloadTab(
            cfg: AppConfig(dataDir: tmp.path),
            onLog: (_) {},
            onWarn: (_) {},
            onInstalled: () {},
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('获取加载器'), findsOneWidget);
    await tester.tap(find.text('获取加载器'));
    await tester.pump();
    // 对话框弹出后，页面按钮 + 对话框标题共有两个「获取加载器」。
    expect(find.text('获取加载器'), findsNWidgets(2));
    expect(find.text('MC 版本（如 1.20.1）'), findsOneWidget);
    // 四种加载器 + OptiFine 入口都在
    for (final label in [
      'Forge',
      'NeoForge',
      'Fabric',
      'Quilt',
      'OptiFine',
      'OptiFine 官网',
    ]) {
      expect(find.text(label), findsOneWidget);
    }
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
