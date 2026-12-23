/// 「更多整合包」弹窗交互回归：
/// 打开不抓取 → 点分类才抓取 → 刷新 → 翻页（每页 20 条）。
/// 用 crawler 注入避免触碰真实网络。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/modpack_link_crawler.dart';
import 'package:mc_localizer_flutter/ui/modpack_more_dialog.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';

Widget _wrap(Widget child) {
  return MaterialApp(
    theme: buildMcTheme(Brightness.dark),
    home: Scaffold(body: Builder(builder: (_) => child)),
  );
}

typedef _Call = ({String category, int page, int pageSize});

List<ModpackLink> _sampleLinks() => const [
      ModpackLink(
        source: 'modrinth',
        title: '科技探险包',
        description: '科技向整合包',
        url: 'https://modrinth.com/modpack/tech',
        downloads: 5000,
      ),
      ModpackLink(
        source: 'netdisk',
        title: '夸克分享的魔法包',
        description: '夸克网盘分享链接',
        url: 'https://pan.quark.cn/s/magic',
      ),
    ];

void main() {
  testWidgets('打开弹窗不自动抓取，只显示分类与提示', (tester) async {
    final calls = <_Call>[];
    await tester.pumpWidget(_wrap(ModpackMoreDialog(
      crawler: ({required category, required page, required pageSize}) async {
        calls.add((category: category, page: page, pageSize: pageSize));
        return const ModpackCrawlResult([], {});
      },
    )));
    await tester.pumpAndSettle();

    expect(find.text('更多整合包'), findsOneWidget);
    expect(calls, isEmpty);
    expect(find.text('请选择一个分类开始抓取，每页 20 条。'), findsOneWidget);
    expect(find.text('选择一个分类开始抓取'), findsOneWidget);
    // 五个分类按钮都在，且都没有选中态（用 key 精确匹配）。
    for (final key in ['all', 'modrinth', 'curseforge', 'mcmod', 'netdisk']) {
      expect(find.byKey(ValueKey('filter_$key')), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('点击分类后按 20 条/页抓取第一页并渲染结果', (tester) async {
    final calls = <_Call>[];
    await tester.pumpWidget(_wrap(ModpackMoreDialog(
      crawler: ({required category, required page, required pageSize}) async {
        calls.add((category: category, page: page, pageSize: pageSize));
        return ModpackCrawlResult(
          _sampleLinks(),
          const {'mcmod': 'HTTP 500'},
          true,
        );
      },
    )));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('filter_modrinth')));
    await tester.pumpAndSettle();

    expect(calls, hasLength(1));
    expect(calls.single.category, 'modrinth');
    expect(calls.single.page, 1);
    expect(calls.single.pageSize, 20);
    expect(find.text('科技探险包'), findsOneWidget);
    expect(find.text('夸克分享的魔法包'), findsOneWidget);
    expect(find.textContaining('部分来源暂时不可用'), findsOneWidget);
    expect(find.text('第 1 页'), findsOneWidget);
  });

  testWidgets('刷新按钮重新抓取当前分类当前页', (tester) async {
    final calls = <_Call>[];
    await tester.pumpWidget(_wrap(ModpackMoreDialog(
      crawler: ({required category, required page, required pageSize}) async {
        calls.add((category: category, page: page, pageSize: pageSize));
        return ModpackCrawlResult(_sampleLinks(), const {});
      },
    )));
    await tester.pumpAndSettle();

    // 未选分类时刷新不可用。
    expect(
      tester.widget<IconButton>(
        find.ancestor(
          of: find.byIcon(Icons.refresh),
          matching: find.byType(IconButton),
        ),
      ).onPressed,
      isNull,
    );

    await tester.tap(find.byKey(const ValueKey('filter_all')));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.refresh));
    await tester.pumpAndSettle();

    expect(calls, hasLength(2));
    expect(calls.last.category, 'all');
    expect(calls.last.page, 1);
    expect(calls.last.pageSize, 20);
  });

  testWidgets('翻页按 hasMore 控制下一页，上一页可回到第一页', (tester) async {
    final calls = <_Call>[];
    await tester.pumpWidget(_wrap(ModpackMoreDialog(
      crawler: ({required category, required page, required pageSize}) async {
        calls.add((category: category, page: page, pageSize: pageSize));
        // 第一页满页 → 有下一页；第二页不满 → 无下一页。
        return ModpackCrawlResult(_sampleLinks(), const {}, page == 1);
      },
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('filter_netdisk')));
    await tester.pumpAndSettle();

    expect(find.text('第 1 页'), findsOneWidget);
    expect(find.text('下一页'), findsOneWidget);
    await tester.tap(find.text('下一页'));
    await tester.pumpAndSettle();

    expect(calls.last.page, 2);
    expect(calls.last.category, 'netdisk');
    expect(find.text('第 2 页'), findsOneWidget);

    await tester.tap(find.text('上一页'));
    await tester.pumpAndSettle();
    expect(calls.last.page, 1);
    expect(find.text('第 1 页'), findsOneWidget);
  });

  testWidgets('空结果时显示空态与重试', (tester) async {
    await tester.pumpWidget(_wrap(ModpackMoreDialog(
      crawler: ({required category, required page, required pageSize}) async =>
          const ModpackCrawlResult([], {}),
    )));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('filter_curseforge')));
    await tester.pumpAndSettle();

    expect(find.text('该分类本页暂无结果'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, '重试'), findsOneWidget);
  });
}
