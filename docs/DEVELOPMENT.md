# 开发约定

新接手先看这份：本项目是 Flutter Windows 桌面应用，版本号以 `pubspec.yaml` 与 `build_installer.iss` 为准，当前 1.6.2。

## 模块划分

- `lib/core/`：引擎层，纯逻辑优先。翻译后端与缓存（`engines.dart`、`openai_translate.dart`、`translation_memory.dart`）、JAR 改写（`jar_rewrite.dart`、`jar_utils.dart`）、词库（`glossary.dart`、`cfpa_builtin_glossary.dart`）、配置与凭据（`app_config.dart`、`api_key_store.dart`）、配置备份（`config_backup.dart`）、更新检查（`update_checker.dart`）、任务中心（`task_registry.dart`）、安全工具（`zip_path_guard.dart`、`web_launcher.dart`）等。
- `lib/*_tab.dart`：功能页（游戏中心、资源下载、汉化工坊、失败队列、术语表、设置等）；`lib/launcher/` 为启动器子模块，`lib/ui/` 为通用 UI 组件与主题（`McColors` 在 `lib/ui/theme.dart`，`widgets.dart` 不传递导出，需单独 import）。
- `scripts/`：打包与发布辅助。`build_portable.py`（`--version` / `--skip-build` / `--no-patch`）、`patch_secure_storage_atl.py`（Windows 构建时打 ATL 兼容补丁）、`setup_update_repo.py`（写线上 `version.json`，token 只从环境变量 `GITHUB_TOKEN` 读）、`publish_site.py`（发布门面站）。
- `test/`：与 `lib/` 大致对应。`*_test.dart` 为单元/逻辑测试，`*_ui_test.dart` 为 Widget 测试，`test/integration/` 为集成测试，`test/fixtures/` 放样本数据。设置页是长 `ListView`，UI 测试需先循环拖拽滚动再查找控件。

## 配置与数据

- `config.json`：运行时用户配置（含本机路径），**不入库**。API Key 只写占位符 `@secure-store`（常量在 `lib/core/api_key_placeholder.dart`）。
- `glossary.json` / `glossary.backup.json`：用户词库与备份，**不入库**；`glossary.snap.*` 为词库变更快照，照常提交。
- 内置词库分三层：基础 `lib/core/builtin_glossary.dart` → CFPA 标准词库 `lib/core/cfpa_builtin_glossary.dart`（99,664 条，来自 CFPAOrg/Minecraft-Mod-Language-Package commit `80ab947d`）→ 用户词库；`ignore` 列表对前两层同样生效。CFPA 数据按 **CC BY-NC-SA 4.0** 共享，软件必须保持免费非商业并保留署名（见 `THIRD_PARTY_DATA.md`）；商用前须移除该文件或另获授权。
- 版本产物全部在 `Output/`，**不入库、不删除**：不同版本号并存保留，只有同版本重建才覆盖同名文件。

## 常用命令

```bash
flutter pub get
flutter analyze
flutter test
flutter build windows --release
```

- Windows Release 构建会调用 `scripts/patch_secure_storage_atl.py`；Inno Setup 打包用 `E:\InnoSetup\ISCC.exe build_installer.iss`，产物在 `Output/McWorkshop_Setup.exe`，需手动重命名为 `MC模组工坊_Setup_v<版本>.exe`。
- 便携版：`python scripts/build_portable.py --version <版本>`（复用现有 Release 产物加 `--skip-build`）。
- 发新版只需更新线上 `version.json`（模板 `docs/version.template.json`，`sha256` 必须实测安装包），无需重新打包；方法见 `docs/UPDATE_HOSTING.md`。
- Git：`.github/workflows/quality.yml` 在 push / PR 时跑 `flutter analyze` + `flutter test`。

## 安全约定

- **API Key 存 Windows 凭据库**（`flutter_secure_storage`，见 `lib/core/api_key_store.dart`）。配置层默认用 Memory 实现便于纯 Dart 测试，`main()` 切 Secure 实现。保存时必须三槽位严格写入并回读确认，成功后才写 `config.json`；换机恢复备份后需在设置页重填 Key。
- **配置备份与诊断包一律脱敏**，不含明文 Key，可安全分享或同步；备份导入采用全量校验 → 留 `.before_import_*` → 原子写入，失败回滚。
- 打开外部网页走 `ShellExecuteW` 结构化传参，禁止把 URL 拼进 `cmd`。
