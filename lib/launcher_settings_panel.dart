/// split file
library;

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart'
    show
        Clipboard,
        ClipboardData,
        FilteringTextInputFormatter,
        LengthLimitingTextInputFormatter,
        TextInputFormatter;

import 'core/web_launcher.dart' show openWebUrl;
import 'launcher/skin_service.dart' show CharacterGender, CharacterGenderX;

import 'launcher/byte_token_bucket.dart' show DownloadLimiter;
import 'launcher/instance.dart';
import 'launcher/java_installer.dart';
import 'launcher/java_runtime.dart';
import 'launcher/launcher_store.dart';
import 'launcher/launch_plan.dart'
    show kAccountMicrosoft, kAccountOffline, offlineUuid;
import 'launcher/memory_recommend.dart';
import 'launcher/msa_auth.dart';
import 'launcher/player_identity.dart' show formatPlayerUuid;
import 'launcher/msa_token_store.dart';
import 'launcher/version_components.dart';
import 'ui/launcher_common.dart';
import 'ui/msa_skin_dialog.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

/// 离线用户名的输入限制：1–16 字符，且不含路径 / 控制类非法字符。
///
/// 与 UI 提示「离线模式用户名（1–16 字符）」对齐——此前只有提示没有校验，
/// 超长或带 `\ / : * ? " < > |` 的名字会写进 launcher.json，导致换名后
part 'launcher_settings_component_dialog.dart';
part 'launcher_settings_panel_view.dart';
part 'launcher_settings_panel_helpers.dart';
part 'launcher_settings_account.dart';
part 'launcher_settings_account_ui.dart';

/// 存档身份错乱、皮肤同步路径越界。用 inputFormatters 从源头拦住。
List<TextInputFormatter> offlineUsernameFormatters() => [
  LengthLimitingTextInputFormatter(16),
  FilteringTextInputFormatter.deny(RegExp(r'[\\/:*?"<>|\r\n\t]')),
];
