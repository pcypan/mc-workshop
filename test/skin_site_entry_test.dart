/// 皮肤站入口回归：四个站点必须在皮肤管理页常驻可见，
/// 而不是只藏在「批量导入」对话框里（用户反馈过"跳转没接上"）。
///
/// 这里断言的是源码里的接线，不是渲染结果——渲染要靠 widget 测试，
/// 而皮肤页依赖大量状态与异步加载，用源码断言更稳、更快。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/player_skin_lookup.dart';

void main() {
  // 源码相对 test/ 的上一级。
  final src = File('lib/skin_tab.dart').readAsStringSync();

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
}
