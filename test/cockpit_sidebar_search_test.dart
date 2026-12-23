/// 驾驶舱侧栏的跨组搜索：入口分 4 组后，低频功能靠搜索直达。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/ui/cockpit_sidebar.dart';

List<CockpitNavGroup> _groups() => [
      CockpitNavGroup(
        label: '开始',
        icon: Icons.grid_view_outlined,
        items: const [
          CockpitNavItem(
            label: '工作台',
            tab: 22,
            icon: Icons.dashboard_outlined,
            keywords: ['dashboard'],
          ),
          CockpitNavItem(
            label: '皮肤管理',
            tab: 25,
            icon: Icons.checkroom_outlined,
            keywords: ['skin'],
          ),
        ],
      ),
      CockpitNavGroup(
        label: '汉化',
        icon: Icons.translate_outlined,
        items: const [
          CockpitNavItem(
            label: '光影包汉化',
            tab: 20,
            icon: Icons.auto_awesome_outlined,
            keywords: ['shader'],
          ),
          CockpitNavItem(
            label: '术语表',
            tab: 2,
            icon: Icons.language_outlined,
          ),
        ],
      ),
    ];

Future<void> _pump(
  WidgetTester tester, {
  required void Function(int tab) onNavigate,
  int currentTab = 22,
  bool collapsed = false,
}) async {
  await tester.binding.setSurfaceSize(const Size(400, 700));
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: Row(
        children: [
          CockpitSidebar(
            groups: _groups(),
            currentTab: currentTab,
            collapsed: collapsed,
            onToggleCollapse: () {},
            onNavigate: onNavigate,
            expandedGroups: const {0, 1},
            onToggleGroup: (_) {},
            footerLine: 'v1.7.28',
            isDark: true,
            onToggleTheme: () {},
          ),
        ],
      ),
    ),
  ));
  await tester.pump();
}

void main() {
  testWidgets('展开态默认显示全部分组与入口', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pump(tester, onNavigate: (_) {});

    expect(find.byKey(const Key('cockpit_group_开始')), findsOneWidget);
    expect(find.text('工作台'), findsOneWidget);
    expect(find.text('光影包汉化'), findsOneWidget);
    // 未搜索时不该出现「结果」提示。
    expect(find.textContaining('个结果'), findsNothing);
  });

  testWidgets('搜索中文名跨组命中，并标出所属分组', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pump(tester, onNavigate: (_) {});

    await tester.enterText(find.byKey(const Key('cockpit_search')), '光影');
    await tester.pump();

    expect(find.text('光影包汉化'), findsOneWidget);
    expect(find.text('工作台'), findsNothing);
    expect(find.text('汉化'), findsOneWidget); // 结果行右侧的分组名
    expect(find.textContaining('1 个结果'), findsOneWidget);
  });

  testWidgets('搜索英文关键词同样命中（keywords 别名）', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pump(tester, onNavigate: (_) {});

    await tester.enterText(find.byKey(const Key('cockpit_search')), 'shader');
    await tester.pump();

    expect(find.text('光影包汉化'), findsOneWidget);
    expect(find.text('工作台'), findsNothing);
  });

  testWidgets('点击结果跳转并清空搜索', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final nav = <int>[];
    await _pump(tester, onNavigate: nav.add);

    await tester.enterText(find.byKey(const Key('cockpit_search')), 'skin');
    await tester.pump();
    await tester.tap(find.byKey(const Key('cockpit_nav_25')));
    await tester.pump();

    expect(nav, [25]);
    // 跳转后回到分组视图：搜索框清空、其它入口重新出现。
    expect(find.text('工作台'), findsOneWidget);
    expect(find.textContaining('个结果'), findsNothing);
  });

  testWidgets('无匹配时给出空态提示', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pump(tester, onNavigate: (_) {});

    await tester.enterText(find.byKey(const Key('cockpit_search')), 'zzzz');
    await tester.pump();

    expect(find.text('没有匹配的功能'), findsOneWidget);
    expect(find.textContaining('个结果'), findsNothing);
  });

  testWidgets('清空按钮恢复分组视图', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pump(tester, onNavigate: (_) {});

    await tester.enterText(find.byKey(const Key('cockpit_search')), '术语');
    await tester.pump();
    expect(find.text('工作台'), findsNothing);

    await tester.tap(find.byKey(const Key('cockpit_search_clear')));
    await tester.pump();
    expect(find.text('工作台'), findsOneWidget);
  });

  testWidgets('折叠态不显示搜索框，只留分组图标', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pump(tester, onNavigate: (_) {}, collapsed: true);

    expect(find.byKey(const Key('cockpit_search')), findsNothing);
    expect(find.byKey(const Key('cockpit_group_开始')), findsOneWidget);
    expect(find.text('工作台'), findsNothing);
  });
}
