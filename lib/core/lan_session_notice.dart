/// 联机会话的「最后一次结果」跨页通知。
///
/// 加入世界是在「联机」子页点的，游戏启动却在「启动」子页完成 —— 两个子页
/// 互不可见。启动失败原先只写进启动页的运行日志，用户停在联机页时只会看到
/// 「点了没反应」，误以为联机坏了。这里用一个全局单例把结果送回联机页顶部。
///
/// 只保留一条最新消息：联机尝试是串行的，旧消息没有保留价值。
library;

import 'package:flutter/foundation.dart';

class LanSessionNotice extends ChangeNotifier {
  LanSessionNotice._();

  static final LanSessionNotice instance = LanSessionNotice._();

  String? _message;
  bool _isError = true;

  /// 为 null 表示当前没有待展示的消息。
  String? get message => _message;

  /// true = 失败/异常（红），false = 一般提示（黄）。
  bool get isError => _isError;

  /// 写入一条消息并通知联机页刷新。空白消息直接忽略。
  void report(String message, {bool isError = true}) {
    final text = message.trim();
    if (text.isEmpty) return;
    _message = text;
    _isError = isError;
    notifyListeners();
  }

  /// 收起消息条。用户点关闭、或发起新一次联机尝试时调用。
  void clear() {
    if (_message == null) return;
    _message = null;
    _isError = true;
    notifyListeners();
  }
}
