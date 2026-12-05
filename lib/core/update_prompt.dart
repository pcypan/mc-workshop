/// 启动期「发现新版」弹窗的判定逻辑，纯 Dart，便于单测。
///
/// 网络异常由调用方静默处理（不打扰启动）；本文件只负责：
/// 1. 是否允许自动检查（用户开关）；
/// 2. 检查到的版本是否值得提示（比当前新、且未被用户标记忽略）；
/// 3. 「不再提醒此版本」记录与清除。
library;

import 'update_checker.dart' show UpdateInfo, isNewer;

class UpdatePromptDecision {
  const UpdatePromptDecision._(this.shouldPrompt, this.reason);

  final bool shouldPrompt;

  /// 便于日志/测试判断为何不提示。
  final String reason;

  static const disabled = UpdatePromptDecision._(
    false,
    '用户已关闭启动自动检查',
  );
  static const noInfo = UpdatePromptDecision._(false, '已是最新版本');
  static const ignored = UpdatePromptDecision._(false, '用户已选择不再提醒该版本');
  static const prompt = UpdatePromptDecision._(true, '发现新版本');
}

/// 判定是否应该为 [info] 弹更新提示。
///
/// [currentVersion] 本机版本；[ignoredVersion] 用户点过「不再提醒」的版本。
UpdatePromptDecision decideStartupUpdatePrompt({
  required bool autoCheckEnabled,
  required String currentVersion,
  required String ignoredVersion,
  required UpdateInfo? info,
}) {
  if (!autoCheckEnabled) return UpdatePromptDecision.disabled;
  if (info == null) return UpdatePromptDecision.noInfo;
  if (!isNewer(currentVersion, info.version)) {
    return UpdatePromptDecision.noInfo;
  }
  final ignored = ignoredVersion.trim().replaceFirst(RegExp(r'^v'), '');
  final found = info.version.trim().replaceFirst(RegExp(r'^v'), '');
  if (ignored.isNotEmpty && ignored == found) {
    return UpdatePromptDecision.ignored;
  }
  return UpdatePromptDecision.prompt;
}
