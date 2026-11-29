/// 皮肤管理全局入口注册回归：tab 25 必须在导航分组与标题表里，且不污染快捷键。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/main.dart';

void main() {
  test('开始导航组包含皮肤管理 tab 25', () {
    final start = kNavGroups.firstWhere((g) => g.label == '开始');
    expect(start.tabs, contains(25));
  });

  test('Ctrl+1~9 快捷键表不含 25（皮肤不占快捷键）', () {
    expect(kShortcutTabs, isNot(contains(25)));
  });

  test('快捷键表所有索引都在标题表范围内', () {
    for (final t in kShortcutTabs) {
      expect(t, lessThan(26));
    }
  });
}
