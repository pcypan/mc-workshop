/// Frameless 窗口下 push 出来的全屏子页专用标题栏。
///
/// 主窗口用 `TitleBarStyle.hidden` 隐藏了系统标题栏，唯一的拖动入口是
/// `main.dart` 自绘 `_titleBar` 里的 `windowManager.startDragging()`。
/// 但皮肤生成器 / 皮肤编辑器 / 手动绘制页都是 `Navigator.push` 的独立
/// Scaffold + 标准 AppBar，会把自绘标题栏盖住——如果 AppBar 自己不处理，
/// 用户进到这些页面后就再也拖不动窗口。
///
/// 用法：把 Scaffold 的 `appBar` 从 `AppBar(...)` 换成
/// `DraggableAppBar(title: Text('...'), actions: [...])`。
/// 整条标题栏（含中间空白）都可拖动、双击最大化，右侧按钮点击不受影响。
library;

import 'package:material_ui/material_ui.dart';
import 'package:window_manager/window_manager.dart';

class DraggableAppBar extends StatelessWidget implements PreferredSizeWidget {
  const DraggableAppBar({
    super.key,
    required this.title,
    this.actions,
    this.leading,
    this.backgroundColor,
  });

  final Widget title;
  final List<Widget>? actions;
  final Widget? leading;
  final Color? backgroundColor;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  Future<void> _toggleMaximize() async {
    if (await windowManager.isMaximized()) {
      await windowManager.unmaximize();
    } else {
      await windowManager.maximize();
    }
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onPanStart: (_) => windowManager.startDragging(),
      onDoubleTap: _toggleMaximize,
      // 用 Stack 把可拖动的手势层铺满整条 AppBar，包括标题两侧的空白区；
      // 按钮仍在手势层之上，onTap 正常生效。
      child: AppBar(
        leading: leading,
        title: title,
        actions: actions,
        backgroundColor: backgroundColor,
      ),
    );
  }
}
