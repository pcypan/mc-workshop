/// 资源下载页「点进去就有内容」的回归：空关键词自动拉热门列表、
/// 满页显示「加载更多」并能追加下一页、失败时可重试。
///
/// 数据源用 [DownloadCenterPanel.browseFetcher] 注入，不发真实网络请求。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/download_center_panel.dart';
import 'package:mc_localizer_flutter/launcher/mod_center.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';

/// 造一条结果；带 zhName 让面板跳过联网补中文名，保证测试确定性。
CenterItem _item(String title, {String platform = 'modrinth'}) => CenterItem(
  platform: platform,
  id: title,
  slug: title,
  title: title,
  author: 'tester',
  downloads: 1000,
  gameVersions: const ['1.21.1'],
  loaders: const ['forge'],
  projectType: 'mod',
  zhName: '中文$title',
);

Widget _buildPanel({
  required CenterBrowseFetcher fetcher,
  String gameVersion = '1.21.1',
  String loader = 'forge',
}) {
  return MaterialApp(
    theme: buildMcTheme(Brightness.dark),
    home: Scaffold(
      body: Builder(
        builder: (ctx) => SizedBox.expand(
          child: DownloadCenterPanel(
            c: McColors.of(ctx),
            mcDir: Directory.systemTemp.path,
            modsDir:
                '${Directory.systemTemp.path}${Platform.pathSeparator}mods',
            gameVersion: gameVersion,
            loader: loader,
            onLog: (_) {},
            onWarn: (_) {},
            onInstalled: () {},
            browseFetcher: fetcher,
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('打开资源下载页即自动展示热门列表（无需输入关键词）', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    var calls = 0;
    await tester.pumpWidget(
      _buildPanel(
        fetcher:
            ({
              required query,
              required kind,
              required platform,
              required sort,
              required category,
              required gameVersion,
              required loader,
              required page,
              required limit,
            }) async {
              calls++;
              // 空关键词浏览必须按下载量排序，否则「热门」名不副实。
              expect(query, isEmpty);
              expect(sort, CenterSort.downloads);
              expect(page, 1);
              return [_item('JEI'), _item('Create'), _item('AppleSkin')];
            },
      ),
    );
    await tester.pumpAndSettle();

    expect(calls, 1);
    expect(find.text('热门Mod'), findsOneWidget);
    expect(find.text('中文JEI'), findsOneWidget);
    expect(find.text('中文Create'), findsOneWidget);
    // 首屏未满页 → 不出现「加载更多」
    expect(find.text('加载更多'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('返回满页时显示「加载更多」，点击后追加下一页', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final pages = <int>[];
    await tester.pumpWidget(
      _buildPanel(
        fetcher:
            ({
              required query,
              required kind,
              required platform,
              required sort,
              required category,
              required gameVersion,
              required loader,
              required page,
              required limit,
            }) async {
              pages.add(page);
              // 第 1 页返回满页，第 2 页只回 2 条（到底）。
              if (page == 1) {
                return [for (var i = 0; i < 20; i++) _item('Mod$i')];
              }
              return [_item('Extra1'), _item('Extra2')];
            },
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('中文Mod0'), findsOneWidget);
    expect(find.text('加载更多'), findsOneWidget);

    // 20 行列表超出一屏，先滚到按钮再点，否则点击落不到可命中区域。
    await tester.ensureVisible(find.text('加载更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('加载更多'));
    await tester.pumpAndSettle();

    expect(pages, [1, 2]);
    expect(find.text('中文Extra1'), findsOneWidget);
    expect(find.text('中文Extra2'), findsOneWidget);
    // 第二页不满页 → 「加载更多」消失
    expect(find.text('加载更多'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('热门加载失败时给出重试入口', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    var calls = 0;
    await tester.pumpWidget(
      _buildPanel(
        fetcher:
            ({
              required query,
              required kind,
              required platform,
              required sort,
              required category,
              required gameVersion,
              required loader,
              required page,
              required limit,
            }) async {
              calls++;
              throw Exception('网络不可用');
            },
      ),
    );
    await tester.pumpAndSettle();

    expect(calls, 1);
    expect(find.textContaining('加载热门'), findsWidgets);
    expect(find.text('重试'), findsOneWidget);

    // 点重试会再次请求
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('整合包分类的热门标题按类别命名', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        theme: buildMcTheme(Brightness.dark),
        home: Scaffold(
          body: Builder(
            builder: (ctx) => SizedBox.expand(
              child: DownloadCenterPanel(
                c: McColors.of(ctx),
                mcDir: Directory.systemTemp.path,
                modsDir:
                    '${Directory.systemTemp.path}${Platform.pathSeparator}mods',
                gameVersion: '1.21.1',
                loader: '',
                onLog: (_) {},
                onWarn: (_) {},
                onInstalled: () {},
                initialKind: CenterKind.modpack,
                browseFetcher:
                    ({
                      required query,
                      required kind,
                      required platform,
                      required sort,
                      required category,
                      required gameVersion,
                      required loader,
                      required page,
                      required limit,
                    }) async {
                      expect(kind, CenterKind.modpack);
                      return [_item('FTB StoneBlock', platform: 'curseforge')];
                    },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('热门整合包'), findsOneWidget);
    expect(find.text('中文FTB StoneBlock'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
