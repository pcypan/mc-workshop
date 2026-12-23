/// 下载中心「有数据」多状态渲染回归：覆盖搜索结果行、版本列表、
/// 失败项卡片、各种状态文字下的图标与布局。独立文件：widget binding 拦截 HttpClient。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/download_center_panel.dart';
import 'package:mc_localizer_flutter/launcher/download_diagnostics.dart';
import 'package:mc_localizer_flutter/launcher/mod_center.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';

Widget _buildPanel(
  DownloadCenterSeed seed, {
  void Function(String)? onLocalize,
}) {
  return MaterialApp(
    theme: buildMcTheme(Brightness.dark),
    home: Scaffold(
      body: Builder(
        builder: (ctx) => SizedBox.expand(
          child: DownloadCenterPanel(
            c: McColors.of(ctx),
            mcDir: Directory.systemTemp.path,
            modsDir: '${Directory.systemTemp.path}${Platform.pathSeparator}mods',
            gameVersion: '1.21.1',
            loader: 'forge',
            onLog: (_) {},
            onWarn: (_) {},
            onInstalled: () {},
            onLocalizeAfterDownload: onLocalize,
            seed: seed,
          ),
        ),
      ),
    ),
  );
}

CenterItem _item(String platform, String title) => CenterItem(
      platform: platform,
      id: title,
      title: title,
      description: '一个描述比较长的模组条目，用来验证副标题在窄宽度下的截断表现',
      author: 'author',
      downloads: 12345,
      loaders: const ['forge'],
      gameVersions: const ['1.21.1', '1.20.1'],
      gameCategories: const ['科技', '冒险'],
    );

CenterFile _file(String version, String release) => CenterFile(
      name: 'some-mod-$version.jar',
      url: 'https://example.invalid/file.jar',
      size: 2048576,
      version: version,
      releaseType: release,
      gameVersions: const ['1.21.1'],
      loaders: const ['forge'],
    );

DownloadFailure _failure(DownloadFailureKind kind) => DownloadFailure(
      kind: kind,
      reason: '这是一个比较长的失败原因文本，用于验证卡片内的换行与可读性',
      suggestion: '这是建议文本，同样比较长，验证不会撑坏布局',
      raw: 'Exception: some very long raw error message for layout testing',
      worthRetry: kind != DownloadFailureKind.notFound,
    );

void main() {
  testWidgets('搜索结果行：图片加载失败时按分类显示兜底图标且不溢出', (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final items = [
      _item('modrinth', 'JEI 物品管理'),
      _item('curseforge', '一个标题非常非常非常非常长的模组名称用于测试截断'),
    ];
    await tester.pumpWidget(_buildPanel(DownloadCenterSeed(
      results: items,
      status: '找到 ${items.length} 个结果',
    )));
    await tester.pumpAndSettle();

    expect(find.text('JEI 物品管理'), findsOneWidget);
    expect(find.textContaining('找到 2 个结果'), findsOneWidget);
    // 无 iconUrl 时两个结果都显示分类兜底图标（extension = 模组）
    expect(find.byIcon(Icons.extension_outlined), findsWidgets);
    // 结果行直接显示游戏类别 + MC版本 + 加载器 + 下载量，无需展开。
    expect(
        find.text('【科技/冒险】 · MC 1.21.1/1.20.1 · Forge · 1.2万次下载'),
        findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('版本列表：正式版/测试版图标着色且不溢出', (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final files = [
      _file('1.0.0', 'release'),
      _file('2.0.0-beta.1', 'beta'),
      _file('3.0.0-alpha.2', 'alpha'),
      _file('4.0.0+snapshot', 'snapshot'),
    ];
    await tester.pumpWidget(_buildPanel(DownloadCenterSeed(
      results: [_item('modrinth', '测试模组')],
      selectedIndex: 0,
      files: files,
      pickedIndex: 1,
      status: '已选 2.0.0-beta.1（beta）',
    )));
    await tester.pumpAndSettle();

    expect(find.textContaining('1.0.0'), findsWidgets);
    expect(find.byIcon(Icons.verified_outlined), findsOneWidget);
    expect(find.byIcon(Icons.science_outlined), findsOneWidget);
    expect(find.byIcon(Icons.bug_report_outlined), findsOneWidget);
    expect(find.text('下载安装'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('行尾「下载」按钮始终可见，不依赖 hover', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    // 未选中、无 hover 时也必须能看到下载按钮，避免桌面端被误判为失效。
    await tester.pumpWidget(_buildPanel(DownloadCenterSeed(
      results: [_item('modrinth', 'JEI')],
    )));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextButton, '下载'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('版本列表为空的选中项也展开面板并给出反馈', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(_buildPanel(DownloadCenterSeed(
      results: [_item('modrinth', 'JEI')],
      selectedIndex: 0,
      files: const [],
      status: '没有可用版本',
    )));
    await tester.pumpAndSettle();

    expect(find.text('选择版本 · JEI（0）'), findsOneWidget);
    // 状态栏 + 空面板各显示一次反馈文字。
    expect(find.text('没有可用版本'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('结果行显示中文名对照，MC百科按钮在展开列表下方', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final item = _item('modrinth', 'JEI');
    await tester.pumpWidget(_buildPanel(DownloadCenterSeed(
      results: [CenterItem(
        platform: item.platform,
        id: item.id,
        slug: item.slug,
        title: item.title,
        description: item.description,
        zhName: 'JEI物品管理器',
      )],
      selectedIndex: 0,
      files: [_file('1.0.0', 'release')],
      pickedIndex: 0,
    )));
    await tester.pumpAndSettle();

    expect(find.text('JEI物品管理器'), findsOneWidget);
    expect(find.text('原名：JEI'), findsOneWidget);
    expect(find.text('中文：JEI物品管理器'), findsNothing);
    expect(find.text('在 MC百科查看 ↗'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('MC百科结果点下载只展开网页下载面板，不直接跳转', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(_buildPanel(DownloadCenterSeed(
      results: [CenterItem(
        platform: 'mcmod',
        id: '459',
        title: '[JEI] JEI物品管理器',
        description: '用于查看物品及配方的模组',
        pageUrl: 'https://www.mcmod.cn/class/459.html',
      )],
    )));
    await tester.pumpAndSettle();

    expect(find.text('打开 MC百科下载 ↗'), findsNothing);
    await tester.tap(find.byType(ListTile).first);
    await tester.pumpAndSettle();

    // 点下载是就地展开面板，MC百科跳转变成面板里的显式按钮。
    expect(find.text('打开 MC百科下载 ↗'), findsOneWidget);
    expect(find.textContaining('MC百科是中文资料站'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('直接点行尾「下载」按钮立即展开面板', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    // 用 MC百科来源避免网络；验证点行尾「网页」按钮（而非行本体）也能展开。
    await tester.pumpWidget(_buildPanel(DownloadCenterSeed(
      results: [CenterItem(
        platform: 'mcmod',
        id: '459',
        title: '[JEI] JEI物品管理器',
        pageUrl: 'https://www.mcmod.cn/class/459.html',
      )],
    )));
    await tester.pumpAndSettle();

    expect(find.text('打开 MC百科下载 ↗'), findsNothing);
    await tester.tap(find.widgetWithText(TextButton, '网页'));
    await tester.pumpAndSettle();

    expect(find.text('打开 MC百科下载 ↗'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('行尾「下载」按钮可就地收起已展开的版本列表', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(_buildPanel(DownloadCenterSeed(
      results: [_item('modrinth', 'JEI')],
      selectedIndex: 0,
      files: [_file('1.0.0', 'release')],
      pickedIndex: 0,
    )));
    await tester.pumpAndSettle();

    // 版本列表就地嵌在结果行下方，而非页面底部的独立面板。
    expect(find.textContaining('1.0.0'), findsWidgets);
    expect(find.text('下载安装'), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, '下载'));
    await tester.pumpAndSettle();
    expect(find.textContaining('1.0.0'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('失败项卡片：8 类失败图标渲染且不溢出', (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final kinds = DownloadFailureKind.values;
    final failures = kinds
        .map((k) => (_file('1.0.0', 'release'), '/tmp/mods', _failure(k)))
        .toList();
    await tester.pumpWidget(_buildPanel(DownloadCenterSeed(
      failures: failures,
      status: '下载失败：网络错误',
    )));
    await tester.pumpAndSettle();

    expect(find.textContaining('失败项 ${kinds.length}'), findsOneWidget);
    expect(find.text('仅重试失败项'), findsOneWidget);
    expect(find.byIcon(Icons.link_off), findsOneWidget);
    expect(find.byIcon(Icons.wifi_off), findsOneWidget);
    expect(find.byIcon(Icons.cloud_off_outlined), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('成功状态文字：勾选图标显示', (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_buildPanel(const DownloadCenterSeed(
      status: '已安装：some-mod.jar',
    )));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.check_circle_outline), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('失败状态文字：错误图标显示', (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_buildPanel(const DownloadCenterSeed(
      status: '下载失败：连接被拒绝',
    )));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.error_outline), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Mod 版本列表：提供一键回调时出现「下载并汉化」按钮', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_buildPanel(
      DownloadCenterSeed(
        results: [_item('modrinth', 'JEI')],
        selectedIndex: 0,
        files: [_file('1.0.0', 'release')],
        pickedIndex: 0,
      ),
      onLocalize: (_) {},
    ));
    await tester.pumpAndSettle();

    expect(find.text('下载安装'), findsOneWidget);
    expect(find.widgetWithText(OutlinedButton, '下载并汉化'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('未提供一键回调时不出现「下载并汉化」按钮（默认行为不变）', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_buildPanel(DownloadCenterSeed(
      results: [_item('modrinth', 'JEI')],
      selectedIndex: 0,
      files: [_file('1.0.0', 'release')],
      pickedIndex: 0,
    )));
    await tester.pumpAndSettle();

    expect(find.text('下载安装'), findsOneWidget);
    expect(find.text('下载并汉化'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('MC百科来源即便提供回调也不显示「下载并汉化」（无直下文件）', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_buildPanel(
      DownloadCenterSeed(
        results: [_item('mcmod', '某 Mod')],
        selectedIndex: 0,
        files: const [],
      ),
      onLocalize: (_) {},
    ));
    await tester.pumpAndSettle();

    expect(find.text('下载并汉化'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('结果行按钮：可直下资源显示「下载」，MC百科显示「网页」', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_buildPanel(DownloadCenterSeed(
      results: [
        _item('modrinth', 'JEI 物品管理'),
        _item('mcmod', '机械动力资料'),
      ],
      status: '找到 2 个结果',
    )));
    await tester.pumpAndSettle();

    // 一条可直下 + 一条 MC百科：两个按钮各自明确标识。
    expect(find.text('下载'), findsOneWidget);
    expect(find.text('网页'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('MC百科结果展开为网页面板而非版本列表', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_buildPanel(DownloadCenterSeed(
      results: [_item('mcmod', '机械动力资料')],
      status: '找到 1 个 MC百科中文结果',
    )));
    await tester.pumpAndSettle();

    // 点「网页」按钮展开，应出现 MC百科网页面板，而非「选择版本」列表。
    await tester.tap(find.text('网页'));
    await tester.pumpAndSettle();
    expect(find.textContaining('打开 MC百科下载'), findsOneWidget);
    expect(find.textContaining('选择版本'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('购物车：勾选出现清单，MC百科不可勾选，清空后消失', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(_buildPanel(DownloadCenterSeed(
      results: [
        _item('modrinth', 'JEI'),
        _item('curseforge', '暮色森林'),
        _item('mcmod', '机械动力资料'),
      ],
      status: '找到 3 个结果',
    )));
    await tester.pumpAndSettle();

    // 3 条结果里只有 2 条可直下有勾选框，MC百科那条没有。
    // 整合包安装区已移到「游戏中心 → 安装整合包」弹窗，本页不再多一个
    // 「同时安装可选 Mod」开关。
    expect(find.byType(Checkbox), findsNWidgets(2));
    expect(find.text('一键安装全部'), findsNothing);

    // 勾选两个可直下 Mod。
    final boxes = find.byType(Checkbox);
    await tester.tap(boxes.at(0));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Checkbox).at(1));
    await tester.pumpAndSettle();

    expect(find.textContaining('购物车 · 2 个 Mod'), findsOneWidget);
    expect(find.textContaining('JEI'), findsWidgets);
    expect(find.textContaining('暮色森林'), findsWidgets);
    expect(find.text('一键安装全部'), findsOneWidget);

    // 清空后购物车栏消失。
    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();
    expect(find.text('一键安装全部'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('两套下载落点：游戏中心进实例目录，其他入口进系统设置目录',
      (tester) async {
    final tmp = Directory.systemTemp.createTempSync('dc_scope');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1100, 820));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final sep = Platform.pathSeparator;
    final mc = '$tmp${sep}mc';
    final instanceDir = '$mc${sep}versions${sep}fps';
    final modsDir = '$mc${sep}mods';
    final customRoot = '$tmp${sep}my-downloads';

    DownloadCenterSeed seed(CenterKind kind) => DownloadCenterSeed(
          results: [_item('modrinth', '演示资源')],
          files: [_file('1.21.1', 'release')],
          selectedIndex: 0,
          pickedIndex: 0,
          kind: kind,
        );

    Widget scopedPanel({
      required String tag,
      required DownloadCenterSeed s,
      required String scope,
      AppConfig? cfg,
    }) =>
        MaterialApp(
          key: ValueKey(tag),
          theme: buildMcTheme(Brightness.dark),
          home: Scaffold(
            body: Builder(
              builder: (ctx) => SizedBox.expand(
                child: DownloadCenterPanel(
                  c: McColors.of(ctx),
                  mcDir: mc,
                  modsDir: modsDir,
                  gameVersion: '1.21.1',
                  loader: 'forge',
                  onLog: (_) {},
                  onWarn: (_) {},
                  onInstalled: () {},
                  downloadScope: scope,
                  gameInstanceDir: instanceDir,
                  gameInstanceIsolated: true,
                  cfg: cfg,
                  seed: s,
                ),
              ),
            ),
          ),
        );

    // 1) 游戏中心 + 资源包：隔离实例下的对应文件夹。
    await tester.pumpWidget(scopedPanel(
      tag: 'game-rp',
      s: seed(CenterKind.resourcepack),
      scope: 'game',
    ));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('将装到：$instanceDir${sep}resourcepacks/'),
      findsOneWidget,
    );

    // 2) 游戏中心 + Mod：必须对齐模组页实际扫描目录。
    await tester.pumpWidget(scopedPanel(
      tag: 'game-mod',
      s: seed(CenterKind.mod),
      scope: 'game',
    ));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('将装到：$modsDir/'),
      findsOneWidget,
    );

    // 3) 其他入口：按系统设置里的资源下载目录。
    await tester.pumpWidget(scopedPanel(
      tag: 'resource-rp',
      s: seed(CenterKind.resourcepack),
      scope: 'resource',
      cfg: AppConfig(dataDir: tmp.path)..resourceDownloadDir = customRoot,
    ));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('将装到：$customRoot${sep}resourcepacks/'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
