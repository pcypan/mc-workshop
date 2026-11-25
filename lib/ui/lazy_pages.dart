// IndexedStack 懒加载辅助：只对「已访问过」的页签挂载真实 widget，
// 其余用等尺寸空白占位。
//
// 背景：IndexedStack 会把所有 children 都 mount 并执行 StatefulWidget 的
// initState/build。主壳有 20 个页面，其中若干页在 initState 里做目录扫描、
// 词库合并、Java 探测等重活——一次性全建会让启动期 CPU 满载、界面卡顿。
// 借鉴 PCL2「页面首次打开才创建」：启动只建当前页，其余首次访问才建，
// 建过的页继续常驻（切回来数据不丢）。
library;

import 'package:flutter/widgets.dart';

/// 按 [built] 集合过滤页面：访问过的原样返回，没访问过的用等尺寸占位。
/// IndexedStack 靠 index 定位子节点，所以占位列表必须与原列表长度、顺序一一对应。
List<Widget> lazyBuildPages(List<Widget> real, Set<int> built) =>
    List<Widget>.generate(
      real.length,
      (i) => built.contains(i) ? real[i] : const SizedBox.shrink(),
    );
