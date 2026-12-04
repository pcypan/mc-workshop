# cli-anything-mcworkshop

MC 模组工坊（`mc_localizer_flutter`）的 CLI-Anything 风格实机测试 harness。

它不重写测试逻辑，而是把项目已有的真实脚本与 macrocli 后端包装成 Agent 可调用的结构化命令。

## 命令总览

| 命令 | 包装对象 | 作用 |
| --- | --- | --- |
| `verify` | 全流程编排 | **一键测试**：status → 启动预检 → 截图 → 基线 → UI 模板 → 启动冒烟 →（可选汉化）→ 报告归档，统一 PASS/FAIL |
| `localize` | `tool/localize_smoke.dart` | **整合包汉化实机**：识别 → 解包 → 补下（依赖+Mod）→ 翻译 → 重打包；真实下载与 API 调用，DPAPI 读 Key |
| `status` | 环境探测 | dart / Python / Pillow / 已安装 exe / `.minecraft` / macrocli |
| `launch-smoke` | `tool/launch_smoke.dart` | 真实启动 Minecraft，检测进入主菜单后自动结束 |
| `capture-ui` | `tool/capture_app_ui.py` | 启动已安装 exe 并截取主窗口 |
| `ui tour` | `tool/ui_tour.py` | **页签导航冒烟**：真机逐个打开 23 个页签、逐页截图、检测白屏/卡死 |
| `probe install` | `tool/install_probe.dart` | **整合包安装补下**：识别 → 解包 → PCL 式补下（依赖+Mod），支持 `--dry-run`；CF 镜像 404 时默认用内置社区 Key 零配置回退官方 API（`--cf-api-key`/环境变量可覆盖），失败警告直出可点的手动下载页 |
| `probe launch-plan` | `tool/launch_plan_probe.dart` | 不启动游戏，扫描实例/Java/启动计划 |
| `probe translation` | `tool/probe_translation.dart` | 翻译错误形态探针，统计漏进译文的样例 |
| `probe compose` | `tool/probe_compose.dart` | 模糊拼装质量探针 |
| `report` | 诊断后端 | 401 / Log4j / 缺文件 / 超时归因，生成 Markdown 报告并归档日志与截图 |
| `ui click/wait/type/hotkey/run/replay` | macrocli | 真机 UI 自动化（视觉锚点点击、坐标宏回放） |
| `baseline save/list/compare` | Pillow | 截图基线保存与 UI 回归差异检测 |
| `batch launch` | `launch-smoke` | 多实例批量冒烟（支持 `--dry-run` 预览矩阵） |
| `mp` | `tool/mp_cli.dart` | **联机测试**：`check` 组件/网卡自检、`peers` 节点列表、`lan` 嗅 LAN 端口、`join` 入网发现联机中心、`host` 起联机中心、`stop` 停 core |

所有命令都支持 `--json`，也可以不带参数进入 REPL。

## 安装

```bash
cd E:\mc_localizer_flutter\tool\cli-anything-mcworkshop
D:\python\python.exe -m pip install -e .
```

真机 UI 自动化需要 macrocli（已装则跳过）：

```bash
D:\python\python.exe -m pip install -e "<CLI-Anything 仓库>\macrocli\agent-harness[visual]"
```

### UI 自动化环境说明

- 本机 `D:\python` 是 Python 3.14 alpha，numpy C 扩展会崩溃；harness 自带 `.venv-macrocli`（Python 3.12），`ui` 命令自动优先使用该 venv 中的 macrocli。
- macrocli 的 `visual_anchor._find_template` 已改为 FFT + 积分图向量化实现（原逐像素循环在 2560×1440 屏幕上需数分钟），单次匹配约 1 秒。
- 当前桌面会话中，模组工坊窗口存在但全屏抓图只能得到壁纸，因此真机点击尚未验证；`ui click --dry-run` 已通过。使用前请确保目标窗口在主显示器上可见。
- `ui tour` 不依赖 macrocli：按侧栏固定坐标折叠分组后逐个点击，用 PrintWindow 截图。锁屏时会在 5 秒内报 `screen_visible == false` 并退出（不会干等超时），初始截图保存在 `<out-dir>/tour_initial.png`；需解锁桌面后复测。

## 常用示例

```bash
# 一键实机测试（推荐：替代原来手敲多条命令的流程）
cli-anything-mcworkshop verify --json \
  --exe "E:\mc_localizer_flutter\Output\portable\MC模组工坊_便携版_v1.7.0\mc_localizer_flutter.exe" \
  --mc-dir "D:\PCL2\蛊真人\电脑端 蛊真人 1.21.1(服务器+懒人包+解压既玩)\.minecraft" \
  --instance 1.20.1 --baseline main170
# 快速模式：跳过游戏启动，只验证软件界面（账号没登录时用）
cli-anything-mcworkshop verify --json --skip-launch --baseline main170

# 整合包汉化实机（真实下载 + 真实翻译 API；Key 从系统凭据库 DPAPI 读取）
cli-anything-mcworkshop localize --json \
  --pack "D:\xwechat_files\...\终焉决斗NW-客户端-0.9.2-fix..zip" \
  --data-dir "D:\MC 模组工坊\userdata"
# 复用已补下的工作目录，只跑翻译+打包（不重复下 610MB）
cli-anything-mcworkshop localize --json --pack <zip> \
  --work-dir "D:\MC 模组工坊\userdata\modpack_work\终焉决斗NW-客户端" --skip-fetch

# 一键测试同时带汉化（可选阶段，失败不判整体失败）
cli-anything-mcworkshop verify --json --skip-launch --localize-pack <zip> --localize-skip-fetch

# 环境检查
cli-anything-mcworkshop status --json

# 真实启动 Minecraft（会弹出游戏窗口；--mc-dir 必须含 versions/<id>/<id>.json）
cli-anything-mcworkshop launch-smoke --json \
  --mc-dir "D:\PCL2\蛊真人\电脑端 蛊真人 1.21.1(服务器+懒人包+解压既玩)\.minecraft" \
  --instance "1.20.1" --timeout 240

# 启动已安装模组工坊并截图
cli-anything-mcworkshop capture-ui --json

# 不启动游戏，先看实例/Java/启动计划是否健康
cli-anything-mcworkshop probe launch-plan --json \
  --mc-dir "D:\PCL2\蛊真人\电脑端 蛊真人 1.21.1(服务器+懒人包+解压既玩)\.minecraft"

# 现场跑一次并自动归因、归档报告
cli-anything-mcworkshop report --json --run --capture \
  --mc-dir "D:\PCL2\蛊真人\电脑端 蛊真人 1.21.1(服务器+懒人包+解压既玩)\.minecraft" \
  --instance "1.20.1" --timeout 240

# 把已有 JSON 结果整理成报告
cli-anything-mcworkshop report --json --launch-json launch.json --capture-json capture.json

# UI 自动化：列出模板 / 从截图裁剪模板 / 点击 / 等待 / 输入
cli-anything-mcworkshop ui templates --json
cli-anything-mcworkshop ui templates --json --add nav_start --source "E:\mc_localizer_flutter\Output\界面截图_主界面.png" --box 35,93,100,32
cli-anything-mcworkshop ui click --json --template nav_start --dry-run
cli-anything-mcworkshop ui wait --json --template nav_modpack
cli-anything-mcworkshop ui type --json --text "Steve"
cli-anything-mcworkshop ui run --json --macro-file macros/generated/click_nav_start.yaml

# 截图基线：保存基线，之后对比是否发生 UI 回归
cli-anything-mcworkshop baseline save --json --name main --source "E:\mc_localizer_flutter\Output\界面截图_主界面.png"
cli-anything-mcworkshop baseline compare --json --name main --source "E:\mc_localizer_flutter\Output\界面截图_主界面.png" --threshold 0.02

# 批量矩阵：先预览，再真跑
cli-anything-mcworkshop batch launch --json --dry-run \
  --mc-dir "D:\PCL2\蛊真人\电脑端 蛊真人 1.21.1(服务器+懒人包+解压既玩)\.minecraft"
cli-anything-mcworkshop batch launch --json --instances "1.20.1,1.21.1" --timeout 240

# 联机测试
cli-anything-mcworkshop mp check --json
cli-anything-mcworkshop mp join --json --room U/PTKB-W281-NWCH-8RX5 --wait 60
cli-anything-mcworkshop mp host --port 52642 --seconds 600
cli-anything-mcworkshop mp peers --json --rpc 127.0.0.1:15888
cli-anything-mcworkshop mp lan --json --mc-dir "D:\MC 模组工坊\.minecraft"
cli-anything-mcworkshop mp stop
```

## 联机命令说明

`mp` 全部转发给 `tool/mp_cli.dart`，不重写逻辑，只做路径与 dart 可执行文件的解析。

| 子命令 | 判断依据 |
| --- | --- |
| `check` | 数据目录 / ASCII 运行目录 / 组件版本 / core PID / 虚拟 IP，退出码 0 才算可用 |
| `join` | 入网后轮询 RPC 直到拿到虚拟 IP（DHCP 比 RPC 晚 5~20 秒），再按 `scaffolding-mc-server-*` 找联机中心 |
| `host` | 起 `ScaffoldingServer` + EasyTier，本地用 `ScaffoldingClient` 回连自己的中心校验游戏端口 |
| `peers` | 排除 `cost=Local` 的自身条目，只数远端节点 |

两个易踩的坑：

- EasyTier 组件现在跑在 ASCII 运行目录（`%LOCALAPPDATA%\MCWorkshop`），旧脚本直接 `EasyTierBinaryRepo(dataDir)` 会找不到组件；`mp_cli.dart` 与三个 `mp_harness_*.dart` 都已改为传 `easyTierRunRoot`。
- `RPC 端口可连` 不代表 `已拿到虚拟 IP`。`node.ipv4_addr` 在 TUN 网卡建立后还要等 DHCP，查一次就判「联机不可用」会误报；`join`/`host` 现在最多等 25 秒。

## 输出与退出码

- `--json` 输出统一包含 `success`、`exit_code`、耗时、命令与解析后的结构化字段。
- `launch-smoke` 沿用 `launch_smoke.dart` 退出码：0 成功进主菜单，4 启动失败，5 超时，2 无实例，3 无 Java。
- `capture-ui`：0 成功，非 0 沿用截图脚本/harness 错误码；默认自动关闭残留旧实例（单实例锁会导致误抓），加 `--no-close-stale` 可关闭该行为；JSON 含 `stale_check` 与 `screen_visible`（锁屏时 UI 自动化不可用会明确提示）。
- `localize`：`success == true` 需要 `exit_code == 0` 且 `result.ok == true`；JSON 含 `phase_summary`（各阶段最终进度）、`result`（Mod 数/新译词条/手册统计/产物）、`warnings`（直链解析失败等）与 `packed_path/packed_bytes`。`--skip-fetch` 复用工作目录只跑翻译+打包；退出码 2 识别错误、3 补下失败、4 汉化失败、5 打包失败、6 超时。
- `verify`：`passed == true` 表示所有必需阶段通过；`--skip-launch` 快速模式跳过游戏启动；`--localize-pack` 加汉化（可选阶段）；`optional_failed_stages` 列出可选阶段失败（不判整体失败）；产物落在 `Output/verify/<时间戳>/`，含各阶段 JSON 与统一报告。
- `report` 会写入 `Output/reports/<时间戳>/report.md`、`results.json`、`launch.log` 并复制截图。
- 截图基线位于 `Output/baselines/`；`baseline compare` 差异比例超过 `--threshold` 时返回非 0。
