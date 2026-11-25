/// 全局快捷键映射测试：Ctrl+1~9 对应侧栏主入口，键位数量一一对应。
library;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/main.dart'
    show kDigitKeys, kNavGroups, kShortcutTabs;

void main() {
  test('Ctrl+1~9 的页签与键位一一对应', () {
    expect(kShortcutTabs.length, 9);
    expect(kDigitKeys.length, kShortcutTabs.length);
    const expected = <LogicalKeyboardKey>[
      LogicalKeyboardKey.digit1,
      LogicalKeyboardKey.digit2,
      LogicalKeyboardKey.digit3,
      LogicalKeyboardKey.digit4,
      LogicalKeyboardKey.digit5,
      LogicalKeyboardKey.digit6,
      LogicalKeyboardKey.digit7,
      LogicalKeyboardKey.digit8,
      LogicalKeyboardKey.digit9,
    ];
    for (var i = 0; i < 9; i++) {
      expect(kDigitKeys[i], expected[i], reason: '第 ${i + 1} 个键位应为数字 ${i + 1}');
    }
  });

  test('快捷页签互不重复且覆盖主要入口', () {
    final tabs = kShortcutTabs;
    expect(tabs.toSet().length, tabs.length, reason: '不应有重复页签');
    expect(tabs, contains(9), reason: '应包含游戏中心');
    expect(tabs, contains(3), reason: '应包含资源下载');
    expect(tabs, contains(7), reason: '应包含设置');
    expect(tabs, contains(8), reason: '应包含日志');
  });

  test('抽屉导航分组：4 组覆盖全部页签、组内无重复、快捷键入口都在组内', () {
    expect(kNavGroups.length, 4, reason: '迷你栏应有 4 个分组');
    final all = <int>{};
    for (final g in kNavGroups) {
      expect(g.label.isNotEmpty, isTrue);
      expect(g.tabs.isNotEmpty, isTrue, reason: '${g.label} 组不应为空');
      for (final t in g.tabs) {
        expect(all.add(t), isTrue, reason: '页签 $t 被多个分组重复登记');
      }
    }
    // 所有快捷键对应的页签都必须能从某个抽屉分组里找到。
    for (final t in kShortcutTabs) {
      expect(all.contains(t), isTrue, reason: '快捷键页签 $t 不在任何抽屉分组');
    }
  });
}
