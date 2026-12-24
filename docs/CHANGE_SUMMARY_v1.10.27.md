# MC 汉化启动器 · v1.10.27 变更说明

> 版本：**v1.10.27**（2026-12-24）
> 一句话：**升级 Flutter 3.50.4，把汉化与安装的主线程重活移到后台，修掉整合包解包被占用时的安装阻塞。**

## 一、框架与兼容性

- Flutter **3.47.9 → 3.50.4**（Dart 3.14.4）。新 SDK 将 Material / Cupertino 拆分为独立包：
  - `pubspec.yaml` 新增 `material_ui: ^1.14.0`、`cupertino_ui: ^1.1.8`；
  - `lib/` 与 `test/` 的界面层导入全部迁移（`flutter/material.dart` → `material_ui/material_ui.dart`，`flutter/cupertino.dart` → `cupertino_ui/cupertino_ui.dart`）；
  - `.github/workflows/quality.yml`、`release.yml` 的 `flutter-version` 均钉为 `3.50.4`。

## 二、汉化链路：去掉主线程反复重算与落盘卡顿

| 问题 | 修复 |
|---|---|
| 生效词库每次访问都重新合并内置 46 万 + 用户 18 万条并重建模糊索引，切页/扫描/翻译反复冻结 1~2 秒 | 启动后由 `AppConfig.prewarmEffectiveGlossary()` 在后台 isolate 预热并按内容指纹缓存，用户改词库立即失效；异步入口 `effectiveGlossaryAsync()` 覆盖工坊、批量、单文件、一键汉化、FTB / Patchouli / 硬编码页与预览；失败队列重试保留同步读取（启动已预热缓存），点击后按钮即时恢复 |
| 模糊索引按首字符分桶，大桶（`S` 开头约 4.5 万条）逐条比前缀，耗时随词库膨胀 | `_FuzzyIndex` 改为词尾边界定位 + 词表哈希直查，耗时只与文本长度相关；语义（长词优先、词边界、大小写短语回退、格式符保护）不变 |
| 工坊扫描同步解压/解析每个 jar，大量 Mod 时界面无响应 | `scanWorkshopDirectory` 改调 `prepareLocalizationsInIsolate` 后台 worker：词库只传一次、模糊索引只建一次，结果按输入顺序回传、坏包只影响自己，新增 `progressCb` 逐包进度 |
| 单文件/批量解析、应用资源包、安装收口接管同步执行 | 新增 `prepareLocalizationInIsolate`、`prepareLocalizationsProgressively`（可取消、可 onStart）、`applyWorkshopPackInIsolate`、`applyWorkshopPackAsFolderInIsolate`，相关调用点改走异步入口 |
| 会话保存/恢复、翻译缓存、翻译记忆、用户词库写盘同步编码 JSON 卡住收尾 | 会话保存改后台 isolate + 快照拷贝 + 串行链；`loadWorkshopSessionAsync` 整体在 isolate 读盘解析与重算质检；`TranslateCache.scheduleSave()/saveAsync()` 合并+排队写；`TranslationMemory.saveAsync()`、`persistGlossaryInBackground()` 排队后台写 |

## 三、安装与整合包阻塞修复

- `lib/modpack_tab.dart`：两处解包改调 `unpackModpackWithRetry`（`retryUnpack` 共尝试 5 次：首次失败后最多重试 4 次，间隔 2/4/6/8 秒递增；成功判定为返回非「解压失败」且消息非空）；流水线通过 `onRetry` 实时更新「第 N 次重试」阶段提示。重试仍失败时交由原有 `catch` 展示错误，不再一次遇到文件占用就卡住安装。
- `lib/launcher/mod_center.dart`：`slimPackInIsolate` 在后台同一遍扫描中同时回传 `SlimPackInfo`（精简字节 + 清单 entry/prefix/kind/manifestJson），主线程不再对几十 MB 的 overrides 整包 `decodeBytes`；本地 Mod 索引扫描、复用 jar 批量复制、mrpack / CurseForge / MCBBS overrides 解压、`_installContentOnlyBytes` 解压全部放后台 isolate；本地复用复制失败维持旧口径回退为下载。
- `lib/modpack_install_card.dart`：安装收口时包内自带汉化包的接管改用 `applyWorkshopPackAsFolderInIsolate` 并 `await`，不冻结界面。

## 四、验收

- `flutter analyze`：0 issues。
- `flutter test`：全量通过（含新增生效词库缓存与失效、后台扫描 worker 顺序与进度、模糊匹配语义、后台会话加载等用例）。
- `flutter build windows --release`：Flutter 3.50.4 下本地构建成功。
- 版本四处同步：`pubspec.yaml`（1.10.27+22）、`lib/core/app_config.dart`、`build_installer.iss`、`docs/version.template.json`、`lib/core/about_info.dart` 的 `kChangelog` 首条均为 1.10.27。
