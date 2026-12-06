## MC 模组工坊 v1.7.26

修复一键汉化后的 CF 格式整合包在第三方启动器里「汉化全丢」的问题。

### 问题

CurseForge 格式的一键汉化重打包产物此前把 `config` / `kubejs` / `tacz` / `customnpcs` 全摊在压缩包**根目录**，而 `manifest.json` 的 `overrides` 字段虽仍写着 `"overrides"`，包里却根本没有那个目录。

PrismLauncher、CF 客户端、HMCL 的 `CurseModpackProvider` 一律只从 manifest 声明的目录提取内容 —— 从这种包里**能取到 0 个文件**，装出来的实例只有清单里联网下载的原版 Mod，**6198 个汉化成果文件全部丢失**。

工坊自己装反而正常：安装端为兼容早期展平包加了 `flattened` 特判。所以这个缺陷只在「把汉化包分享给朋友、用第三方启动器装」时才暴露 —— 而这正是汉化包的核心用途。

规范依据：CurseForge 官方要求 `manifest.json` 里 `overrides` 字段声明的目录必须存在、内容放在该目录下。官方原版 `DeceasedCraft_Beta-5.10.17.zip` 的 **6447 个条目全在 `overrides/` 下**，工坊产物是 **0 个**。

### 改动

- `packModpack` 新增 `curseforge` 模式 —— 内容落进 `overrides/`，清单（`manifest.json` / `modlist.html`）留在包根
- Modrinth 格式（`mrpack`）与完整包（`zip`）行为不变
- 一键汉化的 CF 包改用 `curseforge` 模式重打包

### 真实实例验证（DeceasedCraft_Beta 汉化工作目录）

| 目录 | 源目录 | 第三方规则装完 |
|---|---|---|
| config | 706 | 706 |
| kubejs | 163 | 163 |
| defaultconfigs | 28 | 28 |
| customnpcs | 193 | 193 |
| tacz | 4786 | 4786 |
| mods | 316 | 316 |
| resourcepacks / shaderpacks | 4 / 2 | 4 / 2 |

全部一致；118 个汉化 jar 全部落位。重打包后 **6201 个文件全在 `overrides/` 下**（修复前第三方能取到 0 个）。

### 补齐真实安装与启动验证

新增 `tool/e2e_install_launch_verify.dart`：打包 → 工坊**真实安装器** `installSelfContainedModpack` 安装 → **真实启动**到 DeceasedCraft 自定义主菜单。

- 主菜单就绪信号：FancyMenu 渲染纹理 + KubeJS「Client resource reload complete!」
- 307 个 Mod 全部加载成功，无崩溃报告
- 判定口径修正：MC 1.20.1 离线启动时 `Sound engine started` / `Backend library:` 不进 stdout
- 环境要求：DeceasedCraft 需 **Java 17 + 至少 8GB 堆**（Java 21 + 4GB 会起 Mod 但起不到主菜单）

### 测试

新增 `test/modpack_overrides_conformance_test.dart`（5 项，覆盖 CF / mrpack / zip 三种模式），全量 **2264 / 2264** 通过。

### 安装包 SHA-256

`ecdd8b2b482484421d4251924bef953a64adcf401d8f9cd6607145b5509e9538`
