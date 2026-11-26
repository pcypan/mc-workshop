# MC模组工坊 · 代码架构与功能域地图

本文把 `lib/` 下的 141 个 Dart 源文件按功能域归类，作为逐块持续优化的共同地图。
只描述「现状」，不规定重构方案；优化优先级见文末。

## 总体结构

项目是「汉化器 + 启动器」双核共存的 Windows 桌面应用，`lib/main.dart` 是两套体系的装配点。

| 目录 | 文件数 | 定位 |
|---|---|---|
| `lib/`（根） | 30 | 应用入口、各功能 Tab UI、面板与对话框 |
| `lib/core/` | 79 | 业务核心：翻译引擎、词库、JAR 处理、备份诊断等 |
| `lib/launcher/` | 23 | 启动器：实例/Java/版本/下载中心/联机 |
| `lib/ui/` | 9 | 主题、通用组件、侧栏、从大文件抽出的纯展示组件 |

## 13 个功能域

### 1. 入口与全局骨架（8）
`main.dart`、`core/app_config.dart`、`core/api_key_store.dart`、`core/api_key_placeholder.dart`、
`core/instance_guard.dart`、`core/about_info.dart`、`ui/lazy_pages.dart`、`ui/win32_window.dart`。
启动、窗口管理、抽屉导航与 20 页懒加载、全局配置、API Key 凭据库迁移、单实例守卫、品牌口径。

### 2. UI 主题与通用组件（7）
`ui/theme.dart`、`ui/widgets.dart`、`ui/cockpit_sidebar.dart`、`ui/workshop_advanced_options.dart`、
`ui/workshop_entry_row.dart`、`ui/download_dependencies_panel.dart`、`ui/download_mcmod_panel.dart`。
MC 风格主题、5 套强调色、30+ 通用组件；后 4 个是从大 UI 文件抽出的纯展示组件（状态回调交回父 State）。

### 3. 汉化功能页签 UI（16）
`workshop_tab.dart`、`glossary_tab.dart`、`settings_tab.dart`、`batch_tab.dart`、
`single_file_tab.dart`、`modpack_tab.dart`、`hardcoded_tab.dart`、`ftb_quests_tab.dart`、
`patchouli_tab.dart`、`shader_tab.dart`、`saves_tab.dart`、`mod_health_tab.dart`、
`failure_queue_tab.dart`、`log_tab.dart`、`stats_tab.dart`、`dashboard_tab.dart`。
产品主要交互面，每个 Tab 对应一类汉化/管理作业。

### 4. 下载与游戏中心 UI（8）
`download_center_panel.dart`、`download_tab.dart`、`vanilla_download_tab.dart`、
`game_library_panel.dart`、`multiplayer_panel.dart`、`launcher_panels.dart`、
`launcher_tab.dart`、`task_center_panel.dart`。

### 5. 对话框 UI（5）
`preview_dialog.dart`、`qc_review_dialog.dart`、`welcome_dialog.dart`、
`untranslated_report_dialog.dart`、`restore_batch_dialog.dart`。

### 6. 翻译引擎与后端（18）
`core/engines.dart`（抽象引擎 + 8 个实现）、`core/openai_translate.dart`、
`core/backend_factory.dart`、`core/api_presets.dart`、`core/target_language.dart`、
`core/token_batching.dart`、`core/context_prompt.dart`、`core/dual_verify.dart`、
`core/translate_dedupe.dart`、`core/translation_memory.dart`、`core/translation_preflight.dart`、
`core/mixed_lang.dart`、`core/quality.dart`、`core/batch_workers.dart`、`core/pause_gate.dart`、
`core/cancellable_isolate.dart`、`core/cancel_tasks.dart`、`core/offline.dart`。
另 `core/task_registry.dart` 为全局任务中心（归在域 13）。

### 7. 词库与译名表（12）
`core/glossary.dart`、`core/builtin_glossary.dart`、`core/cfpa_builtin_glossary.dart`、
`core/cfpa_glossary.dart`、`core/glossary_audit.dart`、`core/term_display.dart`、
`core/zh_converter.dart`、`core/mod_names.dart`、`core/zh_name_store.dart`、
`core/wiki_entries_builtin.dart`、`core/resource_names_builtin.dart`、`core/pcl_fuzzy_search.dart`。
术语合并（基础内置→CFPA→用户词库，用户优先）、繁简转换、静态/动态/在线三张名称表、PCL 风格模糊搜索。

> 命名约定：`core/translatable_text.dart` 判定「哪些字段是可翻译的展示文本」（硬编码扫描用），
> `core/term_display.dart` 只决定词条在界面上如何渲染、绝不写回词库。两者职责不同，勿混用。

### 8. JAR 处理与汉化编排（14）
`core/jar_utils.dart`、`core/lang_parser.dart`、`core/json_spans.dart`、`core/jar_rewrite.dart`、
`core/jar_collect.dart`、`core/class_utf8.dart`、`core/placeholders.dart`、`core/localizer.dart`、
`core/batch_localizer.dart`、`core/resource_pack_export.dart`、`core/workshop_apply.dart`、
`core/one_click_flow.dart`、`core/workshop_localizer.dart`、`core/workshop_session.dart`。
语言文件扫描/解析/按字符区间精确回写、占位符保护、单 JAR / 工坊 / 一键三条汉化流程编排。

### 9. 硬编码扫描与特殊格式（6）
`core/hardcoded_scan.dart`、`core/deep_scan.dart`（遗留兼容层，已委托前者）、
`core/display_text.dart` 现为 `core/translatable_text.dart`、`core/ftb_quests.dart`、
`core/patchouli_books.dart`、`core/shader_localizer.dart`。

### 10. 整合包处理（3）
`core/modpack.dart`、`core/modpack_probe.dart`、`core/modpack_share.dart`。
mrpack/CurseForge zip/目录识别、解包、扫描、缺失检测、重打包与增量差异分享。

### 11. 游戏实例与启动器核心（17）
`launcher/instance.dart`、`launcher/launcher_store.dart`、`launcher/version_meta.dart`、
`launcher/launch_plan.dart`、`launcher/game_process.dart`、`launcher/game_scanner.dart`、
`launcher/java_runtime.dart`、`launcher/java_installer.dart`、`launcher/java_env_dialog.dart`、
`launcher/pcl_import.dart`、`launcher/modpack_registry.dart`、`launcher/prereq_components.dart`、
`launcher/crash_analyzer.dart`、`launcher/multiplayer.dart`、`launcher/mod_manager.dart`、
`core/mod_health.dart`、`core/mod_dependencies.dart`。

### 12. 下载网络与数据源（15）
`core/download.dart`、`launcher/net_engine.dart`、`launcher/downloader.dart`、
`launcher/mod_center.dart`、`launcher/mcmod_center.dart`、`launcher/center_zh_names.dart`、
`launcher/download_diagnostics.dart`、`launcher/vanilla_versions.dart`、
`launcher/selfcontained_modpack.dart`、`core/http_client.dart`、`core/web_launcher.dart`、
`core/data_source.dart`、`core/modrinth_hash_lookup.dart`、`core/mod_identity_service.dart`、
`core/zip_path_guard.dart`。
Modrinth/CurseForge 搜索下载、PCL 多源竞争 + SHA1/MD5 校验 + 分块续传、MC百科中文检索、
Mod 身份哈希锁定、zip-slip 防护。

### 13. 设置、更新、诊断、备份与统计（12）
`core/update_checker.dart`、`core/wallpaper_blur.dart`、`core/task_registry.dart`（全局任务中心）。

- 诊断子目录 `core/diagnostics/`：`translate_diagnostics.dart`（翻译失败队列）、
  `crash_logger.dart`（崩溃落盘）、`diagnostic_bundle.dart`（脱敏诊断包）。
  另 `launcher/crash_analyzer.dart`（崩溃归因）、`launcher/download_diagnostics.dart`（下载失败归类）
  属启动器域，保留在 `launcher/`。
- 备份子目录 `core/backup/`：`config_backup.dart`、`instance_backup.dart`、
  `saves_manager.dart`、`snapshot_manager.dart`（词库滚动快照）。
  `zip_path_guard.dart` 仍是 core 根目录的公共 zip-slip 防线。
- 统计子目录 `core/stats/`：`stats.dart`（会话统计）、`usage_stats.dart`（匿名设备计数）。
  UI 层 `stats_tab.dart` 保留在 lib 根目录。

## 优化难度阶梯（由易到难）

1. **文档与命名订正** — 重命名易混淆文件、补本文档、清理残留。零代码风险。
2. **死代码核实清理** — 先验证无引用再删；遗留兼容层标记 deprecated。
3. **命名空间归拢** — 诊断/备份/统计各散 4–5 处，收进统一子目录；机械改 import。
4. **测试盲区补齐** — `single_file_tab`(1026 行)、`dashboard_tab` 无专属测试；FTB/Patchouli/Shader 仅 4 个测试。
5. **巨型 UI 组件化** — `download_center_panel`(2584)、`settings_tab`(2270)、`launcher_tab`(2146)、
   `glossary_tab`(2117) 照 `ui/` 样板逐块拆。
6. **重复实现合并** — 下载四套、取消机制三套、OpenAI 翻译两链路，需先判断行为是否等价。
7. **热点枢纽改动** — `theme.dart`(被 import 35 次)、`widgets.dart`(25)、`placeholders.dart`(15)、
   `app_config.dart`/`jar_utils.dart`/`glossary.dart`(10+)。任何改动必须跑全量测试。

## 两条硬约束

- `core/cfpa_builtin_glossary.dart`（99682 行）与 `core/zh_converter.dart`（2911 行）是脚本生成的静态数据表，
  不纳入常规重构范围。
- 任何涉及域 1、2 或热点枢纽的改动，必须跑 `flutter analyze` + 全量 `flutter test`（当前 1149 项）。
