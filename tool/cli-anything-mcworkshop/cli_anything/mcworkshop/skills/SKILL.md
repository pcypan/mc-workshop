---
name: cli-anything-mcworkshop
description: 对 MC 模组工坊做实机启动、界面截图、UI 自动化、失败归因、截图基线与批量测试；当 Agent 需要验证打包后的 exe 或 Minecraft 启动链路时使用。
---

# CLI-Anything MC Workshop

Agent 可用命令（先安装 `cli-anything-mcworkshop`）：

```bash
# 一键测试（首选）：全流程自动跑完并给统一判定
cli-anything-mcworkshop verify --json --exe <exe> --mc-dir <dir> --instance <id> [--baseline main170] [--skip-launch]
cli-anything-mcworkshop status --json
cli-anything-mcworkshop ui tour --json                  # 23 个页签逐个打开+截图（需解锁桌面）
cli-anything-mcworkshop probe install --json --pack <zip> --dry-run  # 整合包安装补下干跑
cli-anything-mcworkshop probe install --json --pack <zip> --dry-run  # 默认内置社区 Key，镜像未同步时零配置回退官方 API
cli-anything-mcworkshop probe install --json --pack <zip> --cf-api-key <自己的key> --dry-run  # 想用自己的 Key 时覆盖（统计归属自己）
cli-anything-mcworkshop probe launch-plan --json --mc-dir <dir>
cli-anything-mcworkshop launch-smoke --json --mc-dir <dir> --instance <id>
cli-anything-mcworkshop localize --json --pack <zip> --data-dir <dir>   # 整合包汉化实机
cli-anything-mcworkshop localize --json --pack <zip> --work-dir <dir> --skip-fetch  # 复用已补下目录
cli-anything-mcworkshop capture-ui --json
cli-anything-mcworkshop report --json --launch-json <file> --capture-json <file> --localize-json <file>
cli-anything-mcworkshop ui templates --json
cli-anything-mcworkshop ui click --json --template <name> [--dry-run]
cli-anything-mcworkshop baseline compare --json --name main --source <png>
cli-anything-mcworkshop batch launch --json --dry-run --mc-dir <dir>
```

判读规则：

- `verify`：`passed == true` 才是全绿；看 `stages` 逐项结果、`failed_stages`（必需失败）和 `optional_failed_stages`（可选失败，不判整体失败）；`overall.label` 是综合判定。`--skip-launch` 用于账号未登录时只验软件界面。
- `launch-smoke`：`success == true` 需要 `exit_code == 0` 且 `reached_menu == true`。`auth_401 == true` 表示日志有认证 401。
- `localize`：`success == true` 需要 `exit_code == 0` 且 `result.ok == true`；看 `phase_summary` 四阶段（unpack/fetch/localize/repack）、`result.appliedKeys`（新译词条）、`packed_path`（产物）。`warnings` 里是直链解析失败等非致命项。Key 自动从 DPAPI 凭据库读，不必传 `--api-key`；`--skip-fetch` 只跑翻译+打包、`--work-dir` 复用已解包目录。
- `ui tour`：`passed == total` 才算全绿；`tabs[].status` 为 `ok` / `blank`（白屏）/ `stuck`（点击后画面未变）。`screen_visible == false` 表示锁屏、点击不可用（快速失败，不是产品 bug）；解锁桌面后复测。截图在 `screenshots_dir`。
- `probe install`：`success == true` 需要 `exit_code == 0` 且 `result.ok == true`；看 `result.missingMods` / `downloadTasks` / `failed` / `unresolved`。`--dry-run` 只识别+分析+解析直链不下载，用于快速验证补下逻辑；`unresolved` 非致命（已知 CF 镜像 404）。`warnings` 里带 `→ 手动下载: <CF 文件页>`，可直接打开补 jar；`result.manualUrls` 是同一批链接的结构化列表。默认内置社区公开 Key，镜像 404 时零配置回退官方 API；`--cf-api-key` 或环境变量 `CURSEFORGE_API_KEY` 可覆盖为自己的 Key，报告中 Key 一律脱敏为 `***`。
- `capture-ui`：`success == true` 需要 `exit_code == 0` 且至少两张截图存在且非空；默认自动关闭残留旧实例，`screen_visible == false` 表示锁屏、UI 自动化不可用。
- `report`：`overall.label` 是综合判定（纳入截图/基线/探针），`diagnosis.category` 是启动失败归因（auth_401 / log4j / no_instance / missing_files / timeout / crash / ok / not_provided）；按 `suggestions` 修复，不要改 harness。
- `baseline compare`：`passed == true` 需要 `diff_ratio <= threshold`；尺寸不一致直接判失败。
- `batch launch`：先看 `dry_run == true` 的矩阵；真跑时 `passed == count` 才算全绿。
- 真机测试会弹出窗口；`launch-smoke` 自动结束游戏，`capture-ui` 自动结束应用；`ui click` 等 macrocli 操作不会自动关窗口，需要先确保目标窗口在前台。
