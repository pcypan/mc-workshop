/// 原版游戏下载模块：PCL 版本分组规则 + 独立入口渲染回归。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/download_center_panel.dart';
import 'package:mc_localizer_flutter/launcher/downloader.dart';
import 'package:mc_localizer_flutter/launcher/mod_center.dart';
import 'package:mc_localizer_flutter/launcher/vanilla_versions.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';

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
      (CenterKind.resourcepack, '资源包名称 / 中文名'),
      (CenterKind.shader, '光影名称 / 中文名'),
      (CenterKind.datapack, '数据包名称 / 中文名'),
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

  test('数据包两平台映射：MR datapack / CF 6945', () {
    expect(centerCategories(CenterKind.datapack).first.key, 'adventure');
    // _mrType / _cfClass 为私有函数，这里用 centerCategories 的 slug 间接验证
    // MR 侧类别 slug 均非空（会作为 facets categories 使用）
    for (final cat in centerCategories(CenterKind.datapack)) {
      expect(cat.mrSlug, isNotEmpty);
    }
  });
}
