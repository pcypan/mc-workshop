import 'dart:ui' show Size;

import 'package:window_manager/window_manager.dart';

/// 切换主窗口最大化 / 还原。
///
/// Windows 在窗口最大化时会改写窗口的「还原位置」。如果配置保存时把最大化
/// 后的全屏尺寸误当成普通尺寸写回，下次启动再最大化后，系统记录的还原尺寸
/// 就与最大化尺寸相同——点击「向下还原」窗口看起来完全没反应。
/// 这里检测到还原前后尺寸没有变化时，强制回到一个居中的默认窗口尺寸。
Future<void> toggleWindowMaximize() async {
  if (!await windowManager.isMaximized()) {
    await windowManager.maximize();
    return;
  }
  final before = await windowManager.getBounds();
  await windowManager.unmaximize();
  await Future<void>.delayed(const Duration(milliseconds: 140));
  if (await windowManager.isMaximized()) return;
  final after = await windowManager.getBounds();
  final unchanged =
      (after.width - before.width).abs() <= 2 &&
      (after.height - before.height).abs() <= 2;
  if (unchanged) {
    await windowManager.setSize(const Size(1280, 820));
    await windowManager.center();
  }
}
