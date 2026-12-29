/// 皮肤站入口回归：可用的站点必须在皮肤管理页常驻可见，
/// 而不是只藏在「批量导入」对话框里（用户反馈过"跳转没接上"）。
///
/// 这里断言的是源码里的接线，不是渲染结果——渲染要靠 widget 测试，
/// 而皮肤页依赖大量状态与异步加载，用源码断言更稳、更快。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/player_skin_lookup.dart';

void main() {
  // 源码相对 test/ 的上一级；皮肤页已拆成 library + 同前缀 part，全部拼起来做接线断言。
  final src = Directory('lib')
      .listSync()
      .whereType<File>()
      .where((f) {
        final name = f.uri.pathSegments.last;
        return name.startsWith('skin_tab') && name.endsWith('.dart');
      })
      .map((f) => f.readAsStringSync())
      .join('\n');

  test('皮肤站常驻栏存在且带独立 Key', () {
    expect(
      src.contains("skin_site_bar_\${site.id}"),
      isTrue,
      reason: '皮肤管理页应有常驻的皮肤站入口（key: skin_site_bar_<id>）',
    );
  });

  test('常驻栏遍历全部 kSkinSites（不是硬编码单个站）', () {
    // 常驻栏与对话框都应使用同一个清单，避免两处不同步。
    final loopCount = 'for (final site in kSkinSites)'.allMatches(src).length;
    expect(
      loopCount,
      greaterThanOrEqualTo(2),
      reason: '常驻栏与批量导入对话框各需一处遍历 kSkinSites',
    );
  });

  test('点击常驻栏按钮真的调 openWebUrl', () {
    expect(
      src.contains('onPressed: () => openWebUrl(site.url)'),
      isTrue,
      reason: '皮肤站按钮必须接到 openWebUrl，否则点了没反应',
    );
    expect(
      src.contains("import 'core/web_launcher.dart' show openWebUrl;"),
      isTrue,
    );
  });

  test('批量导入对话框内容可滚动（防小窗口溢出）', () {
    expect(
      src.contains('SingleChildScrollView'),
      isTrue,
      reason: '对话框内容需可滚动，否则小窗口下皮肤站按钮会被裁掉',
    );
  });

  test('皮肤站清单里每个站都有 https 地址', () {
    for (final s in kSkinSites) {
      expect(s.url, startsWith('https://'), reason: '${s.label}');
    }
  });

  test('已下线的站点不得回到清单', () {
    // NovaSkin / SkinCraft 实际用不了（打不开、拿不到可用链接）。
    // 留着按钮只会让人点了白等，所以下线。这条防回归。
    final ids = kSkinSites.map((s) => s.id).toSet();
    expect(ids.contains('novaskin'), isFalse, reason: 'NovaSkin 已下线');
    expect(ids.contains('skincraft'), isFalse, reason: 'SkinCraft 已下线');
  });

  test('当前皮肤区有预览与 3D 入口', () {
    // 用户反馈：顶部「当前皮肤」只能还原默认，想看正反面或 3D 得去下面
    // 卡片里找同一个皮肤，很绕。这里断言两处入口都在。
    expect(
      src.contains("Key('skin_current_preview')"),
      isTrue,
      reason: '当前皮肤区缺少「预览正反面」按钮',
    );
    expect(
      src.contains("Key('skin_current_3d')"),
      isTrue,
      reason: '当前皮肤区缺少「3D 预览」按钮',
    );
    // 披风标识：当前皮肤带披风时也要显示徽章
    expect(
      src.contains('hasCapeBadge(current.capeFileName)'),
      isTrue,
      reason: '当前皮肤带披风时应显示「披风」徽章',
    );
  });

  test('卡片角标不再用 left 魔法数定位（防与披风徽章重叠）', () {
    // 曾经 3D 按钮写 `left: 24`（内置）/ `left: 28`（本地），想躲开左上角
    // 宽约 40px 的披风徽章，但只躲开一半，两个图标叠在一起。
    // 现在改成「两个操作按钮打包成 Row 贴右」，不该再出现这两个值。
    expect(
      src.contains('left: 24,'),
      isFalse,
      reason: '3D 按钮又回到 left:24 定位，会和披风徽章重叠',
    );
    expect(
      src.contains('left: 28,'),
      isFalse,
      reason: '3D 按钮又回到 left:28 定位，会和披风徽章重叠',
    );
  });

  test('预览舞台撑满卡片宽度，两种卡片都必须走它', () {
    // v1.10.18–v1.10.34：_previewStage 用 SizedBox(width: double.infinity) 撑满，
    // 防止 Column.center 把舞台收缩成 68px 导致角标压在角色身上。
    // 豆包 UI 重构后旧舞台移除，改为 WebView2 的 SkinLiveStage 实时 3D 舞台
    // （顶栏「当前皮肤」卡片内常驻、自动撑满），两种卡片共用同一实现。
    final flat = src.replaceAll(RegExp(r'\s+'), ' ');
    expect(
      RegExp(r'SkinLiveStage\(').hasMatch(flat),
      isTrue,
      reason: '皮肤页预览舞台必须走 SkinLiveStage（实时 3D），不要回退静态贴图',
    );
    expect(
      RegExp(r'_previewStage\(').hasMatch(flat),
      isFalse,
      reason: '旧静态舞台已废弃，不应与新舞台并存',
    );
  });
}
