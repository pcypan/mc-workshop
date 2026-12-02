# TEST.md — mcworkshop harness

## Test Inventory Plan

- `tests/test_core.py`：单元测试（已实现，19 项），覆盖 runtime / diagnostics / ui / baseline / localize / tour / probe install 关键纯函数
- 真机 E2E：首选 `verify` 一键编排（status → probe → capture → baseline → ui templates → launch → report），也可由 `launch-smoke`、`capture-ui`、`ui`、`batch`、`localize` 单独执行

## Unit Test Plan

- `core/runtime.py::status`：检查项在路径存在/不存在时的 `ok` 值与聚合逻辑
- `core/runtime.py::launch_smoke`：fake `subprocess.run` 验证命令拼装与 `已进入主菜单` / `LWJGL` / `诊断` / `401` 解析
- `core/runtime.py::capture_ui`：命令透传、截图路径解析、文件存在性与大小校验
- `core/probes.py`：三段 Dart 输出的解析（翻译案例判定、拼装频次、实例/Java/ready）
- `core/diagnostics.py`：401 / Log4j / 无实例 / 缺文件 / 超时归因优先级；Markdown 报告归档
- `core/localize.py`：`parse_localize_stdout` 对 PHASE/RESULT/ERROR/WARN 行的解析、值类型转换、同名阶段取最新、`classify_overall` 纳入汉化结果
- `core/tour.py`：`parse_tour_stdout` 对 WINDOW/DPI_SCALE/SCREEN_VISIBLE/TAB/RESULT 行的解析、锁屏诊断
- `core/probes.py`：`probe_install` 命令拼装（dry-run/no-deps/include-optional）、退出码与 `result.ok` 的成功判定
- `core/ui.py`：模板清单、YAML 生成、macrocli JSON 输出解析
- `core/baseline.py`：相同截图 diff=0；尺寸不一致判失败；save/compare/update 流程

## E2E Test Plan

### Workflow 1: 真实启动 Minecraft

- 前置：指定 `.minecraft` 含 `versions/<id>/<id>.json`
- 操作：`launch-smoke --json --mc-dir ... --instance ...`
- 验证：`exit_code == 0`、`reached_menu == true`、`saw_backend == true`

### Workflow 2: 已安装 exe 截图

- 前置：`D:\MC 模组工坊\mc_localizer_flutter.exe` 存在
- 操作：`capture-ui --json`
- 验证：至少 2 张截图存在且非空，`window_title` 包含“模组工坊”

### Workflow 3: 真机 UI 自动化

- 前置：macrocli 与 visual 依赖可用，模组工坊窗口在前台
- 操作：`ui templates --json` → `ui click --template <name> --dry-run` → 去掉 `--dry-run` 真点
- 验证：macrocli 返回 `success == true`；点击后目标界面出现（可用 `ui wait` 或再次截图确认）

### Workflow 4: 报告与归档

- 操作：`report --json --launch-json ... --capture-json ...`
- 验证：`diagnosis.category` 与日志一致；`report.md`、`results.json` 与截图副本存在

### Workflow 5: 批量与基线

- 操作：`batch launch --dry-run` 预览矩阵；`baseline save` 后 `baseline compare`
- 验证：干跑列出正确实例清单；相同截图 `diff_ratio == 0` 且 `passed == true`

### Workflow 6: 一键 verify（`verify` 命令）

- 操作：`verify --json --exe <exe> --mc-dir <dir> --instance <id> --baseline main170`
- 验证：`passed == true`；`failed_stages` 为空；`artifacts` 目录下各阶段 JSON 与统一 `report.md` 存在
- 快速模式：`--skip-launch` 跳过游戏启动（账号认证失效时只验软件界面）；`optional_failed_stages` 不判整体失败
- 环境自愈：默认自动关闭残留旧实例（`stale_check`），`screen_visible == false` 表示锁屏、UI 自动化不可用

### Workflow 7: 整合包汉化实机（`localize` 命令）

- 操作：`localize --json --pack <zip> --data-dir <dir>`（真实解包 + 补下 610MB + 翻译 API + 重打包）
- 快速：`--work-dir <已解包目录> --skip-fetch` 复用已补下目录，只跑翻译 + 打包
- 验证：`success == true` 需要 `exit_code == 0` 且 `result.ok == true`；`phase_summary` 覆盖 unpack/fetch/localize/repack 四阶段；`result.appliedKeys > 0`；`packed_path` 存在且 `packed_bytes > 0`
- Key：不传 `--api-key` 时从 `%APPDATA%/mc_localizer_flutter/flutter_secure_storage.dat` 经 DPAPI 解密 `openai_api_key`，无需临时明文文件
- verify 集成：`verify --localize-pack <zip> --localize-skip-fetch` 把汉化作为可选阶段并入综合判定；`report --localize-json <file>` 在报告里加「整合包汉化」段

### Workflow 8: 页签导航冒烟（`ui tour` 命令）

- 前置：已安装 exe；桌面解锁且窗口在前台（锁屏时全屏抓图只有壁纸，点击不可用）
- 操作：`ui tour --json --exe <exe> --settle-ms 500`
- 验证：`passed == total(23)`；`tabs[].status` 全为 `ok`；`blank`/`stuck` 为 0；`screenshots_dir` 下有 23 张逐页截图
- 环境失败：`screen_visible == false`、`exit_code == 3` 表示锁屏，5 秒内快速失败，不算产品 bug
- 原理：启动窗口后折叠 4 个侧栏分组，按固定布局坐标逐组展开并点击各页签；PrintWindow 截图 + 灰度标准差判白屏 + 相邻帧差判卡死

### Workflow 9: 整合包安装补下探针（`probe install` 命令）

- 操作：`probe install --json --pack <zip>`（真跑解包+补下）；`--work-dir <已解包目录> --dry-run` 只识别+分析+解析直链
- 验证：`success == true` 需要 `exit_code == 0` 且 `result.ok == true`；`phase_summary` 覆盖 detect/unpack/fetch；`result.downloadTasks` > 0；`failed == 0`
- 非致命项：`unresolved > 0` 表示 CF 直链解析失败（已知镜像 404），记入 `diagnosis` 但不判失败；`warnings` 中给出可点的 CurseForge 文件页链接，`result.manualUrls` 为结构化链接列表
- Key 回退：默认内置社区公开 Key，镜像 404 时零配置回退官方 API；`--cf-api-key <key>` 或环境变量 `CURSEFORGE_API_KEY` 可覆盖为自己的 Key（统计归属自己）；报告 `command` 中 Key 固定脱敏为 `***`
- 复用 `localize` 的 PCL 式补下逻辑（analyzeModpackResources + resolveCfModLink + CfLinkCache + DownloadManager），不翻译不打包，不依赖 UI 点击

## Realistic Workflow Scenarios

- **打包后冒烟**：打包同步 → `capture-ui` → `baseline compare` → `launch-smoke` → `report`
- **失败归因**：launch 失败时先把 `--json` 结果喂给 `report`，按 `suggestions` 修复应用/实例配置，而不是改 harness
- **Agent 驱动**：Agent 读取结构化 JSON 自动判断重打包、回滚或继续
