// 全局配置模型：路径、后端、引擎、词库开关、主题壁纸。
// 纯 Dart（仅 dart:io/dart:convert + core 模块），与 Flutter 解耦以便单测。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'api_key_placeholder.dart';
import 'async_env.dart';
import 'backend_factory.dart';
import 'dashboard_layout.dart'
    show DashboardLayout, DashboardPreset, builtinDashboardPresets;
import 'engines.dart';
import 'glossary.dart';
import 'glossary_audit.dart';
import 'image_api.dart' show imagePresetById, kT2iModelOptions, T2iModelOption;
import 'jar_utils.dart' show JarBackupMode;
import 'prompt_expander.dart' show ExpandModelOption, kExpandModelOptions;
import 'safe_fs.dart';
import 'target_language.dart';
import 'update_checker.dart'
    show kDefaultDownloadUrl, kDefaultUpdateUrl, isPinnedOfficialInstallerUrl;

part 'app_config_models.dart';
part 'app_config_state.dart';
part 'app_config_paths.dart';
part 'app_config_cache.dart';
part 'app_config_persistence.dart';
part 'app_config_core.dart';
