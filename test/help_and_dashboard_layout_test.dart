// 帮助库检索 + 工作台布局：纯数据层（无 Flutter 依赖）。
import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/dashboard_layout.dart';
import 'package:mc_localizer_flutter/core/help_entries.dart';
import 'package:test/test.dart';

void main() {
  group('帮助库', () {
    test('内置条目覆盖教程与 FAQ，分类齐全', () {
      expect(kHelpEntries.length, greaterThanOrEqualTo(12));
      final ids = kHelpEntries.map((e) => e.id).toSet();
      expect(ids.length, kHelpEntries.length, reason: 'id 不应重复');
      expect(
        HelpCategory.values.every(
          (c) => kHelpEntries.any((e) => e.category == c),
        ),
        isTrue,
      );
      expect(kHelpEntries.every((e) => isKnownHelpIcon(e.icon)), isTrue);
    });

    test('检索：空查询返回全部，标题命中优先于正文', () {
      expect(searchHelpEntries('').length, kHelpEntries.length);
      final r = searchHelpEntries('快捷键');
      expect(r.first.id, 'shortcuts');
      expect(searchHelpEntries('API').first.id, 'faq-api-key');
    });

    test('检索：按分类过滤', () {
      final r = searchHelpEntries('', category: HelpCategory.faq);
      expect(r.isNotEmpty, isTrue);
      expect(
        r.every((e) => e.category == HelpCategory.faq),
        isTrue,
      );
    });

    test('跳转元数据：navTab 与 navLabel 成对出现且索引合法', () {
      final withNav = kHelpEntries.where((e) => e.navTab != null).toList();
      expect(withNav, isNotEmpty, reason: '帮助中心应有可跳转条目');
      for (final e in withNav) {
        expect(e.navLabel, isNotNull, reason: '${e.id} 缺跳转文案');
        expect(e.navLabel, isNotEmpty, reason: '${e.id} 跳转文案为空');
        expect(e.navTab, greaterThanOrEqualTo(0), reason: '${e.id} 索引非法');
        expect(e.navTab, lessThanOrEqualTo(24), reason: '${e.id} 超出页签范围');
      }
      // 无 navTab 的条目不应残留 navLabel。
      expect(
        kHelpEntries.where((e) => e.navTab == null)
            .every((e) => e.navLabel == null),
        isTrue,
      );
    });
  });

  group('工作台布局', () {
    test('默认布局包含全部卡片，显隐与排序不影响原始数据', () {
      final l = DashboardLayout.defaults();
      expect(l.order, kDashboardCardIds);
      expect(l.visibleCards, kDashboardCardIds);

      final hidden = l.toggle('panel_games');
      expect(hidden.isVisible('panel_games'), isFalse);
      expect(l.isVisible('panel_games'), isTrue, reason: '原布局不可变');

      final moved = l.move('panel_games', -1);
      expect(moved.order.indexOf('panel_games'),
          kDashboardCardIds.indexOf('panel_games') - 1);
    });

    test('容错：未知卡片被忽略，缺项补齐', () {
      final l = DashboardLayout(
        order: ['ghost', 'panel_games'],
        hidden: ['unknown'],
      );
      expect(l.order.contains('ghost'), isFalse);
      expect(l.order.length, kDashboardCardIds.length);
      expect(l.hidden, isEmpty);
    });

    test('序列化往返', () {
      final l = DashboardLayout.defaults()
          .toggle('metric_java')
          .move('metric_java', -2);
      final restored = DashboardLayout.fromJson(
        Map<String, dynamic>.from(jsonDecode(jsonEncode(l.toJson())) as Map),
      );
      expect(restored.order, l.order);
      expect(restored.hidden, l.hidden);
    });

    test('内置预设：全览 / 汉化优先 / 游戏优先', () {
      final presets = builtinDashboardPresets();
      expect(presets.map((p) => p.name), containsAll([
            '全览',
            '汉化优先',
            '游戏优先',
          ]));
      final gaming = presets.firstWhere((p) => p.name == '游戏优先');
      expect(gaming.layout.isVisible('panel_games'), isTrue);
      expect(gaming.layout.isVisible('metric_builtin'), isFalse);
    });

    test('AppConfig 持久化：布局与自定义预设随 config.json 往返', () {
      final dir = Directory.systemTemp.createTempSync('dash_cfg_test_');
      try {
        final cfg = AppConfig(dataDir: dir.path);
        cfg.dashboardLayout = DashboardLayout.defaults().toggle('quick_start');
        cfg.dashboardPresets = [
          DashboardPreset(
            name: '我的布局',
            layout: DashboardLayout.defaults().toggle('panel_games'),
          ),
        ];
        expect(cfg.saveConfig(), isTrue);

        final loaded = AppConfig.loadFrom(dir.path);
        expect(loaded.dashboardLayout.isVisible('quick_start'), isFalse);
        expect(loaded.dashboardPresets.single.name, '我的布局');
        expect(loaded.dashboardPresets.single.layout.isVisible('panel_games'),
            isFalse);

        loaded.applyDashboardPreset('汉化优先');
        expect(loaded.dashboardLayout.isVisible('panel_games'), isFalse);
      } finally {
        dir.deleteSync(recursive: true);
      }
    });
  });
}
