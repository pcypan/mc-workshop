## MC 模组工坊 v1.7.28

修三件事：打包整合包时把汉化备份和隐私文件一起打了进去；汉化页把 versions 目录当游戏根用；安装与版本库让同一个整合包裂成多个实例。

### 一、打包不再夹带中间产物与隐私文件

一键汉化的工作目录里有两类东西不该进分享包，此前两段流程都没拦：

- **汉化自己留的备份**：`*.bak`（手册 `zh_cn.json.bak`、任务书 `.snbt.bak`、KubeJS 脚本 `.js.bak`）、光影语言文件的 `*.disabled`、jar 改写失败才残留的 `*.tmp_ds`
- **原包自带的游戏痕迹**：`logs/`、`crash-reports/`、`screenshots/`、`saves/`、`usercache.json`、`servers.dat`、`launcher_profiles.json`

后果分三档：`.bak` 不被加载器读取，不影响运行，但接收方解压后会看到成百上千个无用文件；`usercache.json` 带别人的账号 UUID 与名字，`servers.dat` 带服务器地址，`saves` 是别人的存档——这三样属于隐私外泄。

根因是解包与打包两段都不筛：`unpackModpack` 全量展开，`packModpack` 只排除输出包自身。`modpack.dart` 里那份 `skipDirs` 名单有定义、无引用，是死代码，`_copyDir` 上方“跳过 SKIP_DIRS”的注释不成立。

现在 `packModpack` 在收集文件阶段就剔除：

- 顶层目录按完整包导出的同一份名单判定（`kFullPackExcludedDirs` + `saves`）
- 文件名在任意层级按 `isExcludedFullPackFile` + `.bak` / `.disabled` / `.tmp_ds` 判定
- 跳过的数量进进度阶段名与返回消息，不静默

目录判定只在顶层生效：`config/<mod>/local/` 这类正常目录不会被误伤。

### 二、汉化页不再把 versions 目录当游戏根

汉化页的工作目录默认值此前是 `modpackInstallRoot()`，即 `<安装目录>\.minecraft\versions`。补下必要依赖时它被当游戏根传给 `installVanilla` / `installForgeLike`，于是 `assets`、`libraries`、`versions\<mc 版本>` 全被写进 versions 里，留下孤儿目录和假实例。

现在默认依次取当前实例 → 游戏根 → `AppConfig.defaultMinecraftRoot()`；用户手动选中 versions 目录时明确拦下，提示改选 `.minecraft` 本身或某个 `versions/<实例>`。

### 三、自含包安装落点防护 + 版本库折叠

`installSelfContainedModpack` 开头校验安装根：包根（已有 `mods/` 或 `manifest.json`）与版本目录一律拒绝，避免同一次安装生成多个并存的实例版本。

版本库侧栏把同一整合包的多个版本折叠成一行（`整合包 · 包名` + 版本数），点击展开；多版本包收起时直接显示当前实例名，单版本包不套标题。折叠状态只在内存里，不落盘。

### 测试

新增 `test/modpack_publish_exclude_test.dart`（3 项：判定函数、zip 完整包、mrpack）、`test/instance_layout_test.dart`，扩充 `game_scanner_test.dart` 与 `selfcontained_modpack_test.dart`。全量 **2360 / 2360** 通过，`flutter analyze` 无告警。

### 安装包 SHA-256

`31999a37c4208444dad28dde8811e5a8cb814555f5ea22742b48c08c98b42573`

便携版：`98df2f6eff49fa3bef55d697f23ceb1cfad9620db51e67faa209b8eca2e3e9d0`
