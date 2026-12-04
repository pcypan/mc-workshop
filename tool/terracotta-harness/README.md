# terracotta-harness

PCL.Proto（陶瓦）的实机测试 harness。

和 `cli-anything-mcworkshop` 分工：**陶瓦侧只做「房主」这半边的可观测性**——进程、窗口、MC 日志、LAN 端口。陶瓦建房是纯 GUI 流程（房间码随机、无法脚本化），所以这里不试图点界面，而是把「房主到底开没开 LAN、端口多少、世界难度是什么」变成可查询的事实，让工坊侧的 `mp join` 有个确定的靶子。

## 安装

```bash
cd E:\mc_localizer_flutter\tool\terracotta-harness
D:\python\python.exe -m pip install -e .
```

不装也能用：`D:\python\python.exe -m terracotta_harness.cli <命令>`。

## 默认位置

| 项 | 路径 |
| --- | --- |
| 启动器 | `Output\terracotta_test\pclproto\PCL.Proto_0.11.3_windows_x64\PCL.Proto.exe` |
| 游戏 | 同目录 `.minecraft`，默认实例 `26.3` |
| 存档 | `.minecraft\versions\26.3\saves\New World` |

用 `--root` 或环境变量 `TERRACOTTA_ROOT` 覆盖。

## 命令

| 命令 | 作用 |
| --- | --- |
| `status` | 根目录 / 启动器 / 实例列表 / 存档 / 进程 / 窗口 |
| `launch` | 启动 PCL.Proto，等窗口出现（`--wait` 秒，`--keep` 不重复启动） |
| `stop` | 结束 PCL.Proto |
| `windows` | 列出可见窗口，确认标题关键字 |
| `capture` | 窗口截图（PrintWindow，不依赖前台/锁屏状态） |
| `log` | 读 MC `latest.log` 尾部 |
| `lan` | 最近一次 LAN 发布端口（其后若有 Stopping server 视为失效） |
| `conn` | 进服次数 / 被踢原因 |
| `check` | 房主侧自检：进程 + 窗口 + 世界难度 + LAN |

全部支持 `--json`（写在子命令前后都行）。

## 示例

```bash
terracotta-harness status --json
terracotta-harness check --json
terracotta-harness launch --wait 30
terracotta-harness capture --out E:\tmp\taowa.png
terracotta-harness lan --json
terracotta-harness log --lines 60
terracotta-harness stop
```

## 判定口径

- **LAN 端口**：从 `Published LAN server on port N` 抓，之后出现 `Stopping server` 就算失效。MC 26.x 的 LAN 是运行时状态，存档不持久化，每次进世界都要在 `World Options → Multiplayer → Lan: ON` 重新开。
- **难度**：`level.dat` 是 gzip + NBT，这里按明文子串找 `peaceful / easy / normal / hard`。`normal` 以上会让挂机的房主反复死亡掉线，自检会标红。
- **被踢**：`Invalid signature for profile public key`、`Failed to verify Services signature`、`lost connection`、`Invalid session` 任一命中即判失败，并把原始行带出来。

## 已知边界

- 截图用 `PrintWindow`，依次尝试 `PW_RENDERFULLCONTENT(2) / (0) / (1)`，并做空白检测（灰度标准差 < 2 判为空板）。锁屏/远程会话下仍能读到窗口内容；返回 `blank: true` 说明该窗口用硬件合成层，**内容无法直取**，此时截图没有诊断价值。
- **点击注入不可用**（本机 foreground hwnd 为 None），所以没有做 click 类命令。
- 沙箱环境会拦截 `reg.exe`（安全中心程序黑名单），PCL.Proto 启动后读注册表失败会自行退出。`launch` 能等到窗口，但进程可能随后消失；这是环境限制，不是 harness 缺陷。
- 陶瓦的房间码无法脚本生成，跨机联机必须人工建房后把码喂给 `cli-anything-mcworkshop mp join --room <码>`。
- 单机无法完成真正的「房客加入」：同机会共用 `10.126.126.0/24` 且 `11010/11012` 端口冲突，需要第二台设备或虚拟机。
