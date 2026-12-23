/// IndexedStack 懒加载回归测试：防止日后被改回「启动即全量构建 20 页」。
/// 纯函数测试，widget binding 无需初始化。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/ui/lazy_pages.dart';

void main() {
  List<Widget> pages(int n) => List.generate(
        n,
        (i) => SizedBox(key: ValueKey('page_$i')),
      );

  test('只挂载已访问页，其余为占位且索引一一对应', () {
    final real = pages(20);
    final out = lazyBuildPages(real, {9});
    expect(out.length, 20);
    for (var i = 0; i < 20; i++) {
      if (i == 9) {
        // 已访问：原 widget（带 key）原样挂载。
        expect((out[i] as SizedBox).key, const ValueKey('page_9'));
      } else {
        // 未访问：SizedBox.shrink() 占位，无 key。
        expect((out[i] as SizedBox).key, isNull);
      }
    }
  });

  test('首次访问某页后挂载真实 widget，已访问页实例不变', () {
    final real = pages(20);
    final first = lazyBuildPages(real, {9});
    final second = lazyBuildPages(real, {9, 3, 17});

    // 新增访问的两页现在挂真实 widget。
    expect((second[3] as SizedBox).key, const ValueKey('page_3'));
    expect((second[17] as SizedBox).key, const ValueKey('page_17'));
    // 仍有一堆未访问占位。
    expect((second[0] as SizedBox).key, isNull);
    // 已访问页在两次构建里是同一实例 → State 常驻、数据不丢。
    expect(identical(first[9], second[9]), isTrue);
    expect(identical(second[3], real[3]), isTrue);
  });

  test('空集合时全部占位，长度仍与输入一致', () {
    final out = lazyBuildPages(pages(5), const {});
    expect(out.length, 5);
    expect(out.every((w) => (w as SizedBox).key == null), isTrue);
  });
}
