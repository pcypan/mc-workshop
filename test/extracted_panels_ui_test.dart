/// 从 download_center_panel 提取的两个纯展示面板的独立渲染测试。
/// 验证提取后 UI 与回调行为保持一致（无回归）。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/mod_dependencies.dart';
import 'package:mc_localizer_flutter/launcher/mod_center.dart' show CenterItem;
import 'package:mc_localizer_flutter/ui/download_dependencies_panel.dart';
import 'package:mc_localizer_flutter/ui/download_mcmod_panel.dart';
import 'package:mc_localizer_flutter/ui/theme.dart' show McAccent, McColors, buildMcTheme;

void main() {
  late McColors c;
  setUp(() {
    c = McColors.forAccent(Brightness.light, McAccent.grass);
  });

  Widget wrap(Widget child) => MaterialApp(
        theme: buildMcTheme(Brightness.light),
        home: Scaffold(body: SingleChildScrollView(child: child)),
      );

  testWidgets('MC百科面板渲染文案与按钮，收起/打开回调可触发', (tester) async {
    var collapsed = 0;
    final opened = <String>[];
    final item = CenterItem(
      platform: 'mcmod',
      id: '459',
      slug: '459',
      title: 'JEI物品管理器',
      description: '',
      iconUrl: null,
      pageUrl: 'https://www.mcmod.cn/class/459.html',
    );
    await tester.pumpWidget(wrap(McmodDownloadPanel(
      c: c,
      item: item,
      onCollapse: () => collapsed++,
      onOpenBrowser: opened.add,
    )));

    expect(find.textContaining('MC百科 · JEI物品管理器'), findsOneWidget);
    expect(find.textContaining('MC百科是中文资料站'), findsOneWidget);
    expect(find.text('打开 MC百科下载 ↗'), findsOneWidget);

    await tester.tap(find.text('收起'));
    expect(collapsed, 1);
    await tester.tap(find.text('打开 MC百科下载 ↗'));
    expect(opened, ['https://www.mcmod.cn/class/459.html']);
  });

  testWidgets('依赖面板：无依赖时显示说明', (tester) async {
    await tester.pumpWidget(wrap(DependenciesPreviewPanel(
      c: c,
      loading: false,
      deps: const ModDependencyResult(),
      busy: false,
      onInstallDependency: (_) {},
      onInstallAll: () {},
    )));
    expect(find.text('依赖 / 前置'), findsOneWidget);
    expect(find.text('无额外前置依赖'), findsOneWidget);
  });

  testWidgets('依赖面板：有必需前置时显示安装与一键补齐，busy 时禁用', (tester) async {
    final installed = <String>[];
    var all = 0;
    const deps = ModDependencyResult(
      items: [
        ModDependency(
          id: 'jei',
          title: 'JEI',
          type: 'required',
          platform: 'modrinth',
        ),
      ],
    );
    await tester.pumpWidget(wrap(DependenciesPreviewPanel(
      c: c,
      loading: false,
      deps: deps,
      busy: false,
      onInstallDependency: (d) => installed.add(d.id),
      onInstallAll: () => all++,
    )));
    expect(find.textContaining('必需前置：JEI'), findsOneWidget);
    expect(find.text('一键补齐前置'), findsOneWidget);

    await tester.tap(find.text('安装'));
    expect(installed, ['jei']);
    await tester.tap(find.text('一键补齐前置'));
    expect(all, 1);

    // busy 时按钮禁用，再点不应触发回调
    await tester.pumpWidget(wrap(DependenciesPreviewPanel(
      c: c,
      loading: false,
      deps: deps,
      busy: true,
      onInstallDependency: (d) => installed.add(d.id),
      onInstallAll: () => all++,
    )));
    await tester.tap(find.text('安装'));
    await tester.tap(find.text('一键补齐前置'));
    expect(installed, ['jei']);
    expect(all, 1);
  });

  testWidgets('依赖面板：加载中显示查询提示', (tester) async {
    await tester.pumpWidget(wrap(DependenciesPreviewPanel(
      c: c,
      loading: true,
      deps: const ModDependencyResult(),
      busy: false,
      onInstallDependency: (_) {},
      onInstallAll: () {},
    )));
    expect(find.text('正在查询依赖…'), findsOneWidget);
  });
}
