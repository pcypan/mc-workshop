# MC 模组工坊

> 一个窗口，从装游戏到汉化好直接开玩。

**启动 · 下载 · 整合包 · 汉化 一站式**。面向中文 Minecraft 玩家的 Windows 桌面工具：管理游戏实例与 Java、下载 Mod/整合包、把模组与整合包汉化成中文，出问题还能一键导出诊断包。

- 当前版本：**v1.7.12**（2026-12-04）
- 支持系统：Windows 10 / 11（x64）
- 形态：安装包 + 免安装便携版，开箱即用
- 项目主页：<https://pcypan.github.io/mc-workshop-site/>

## 下载

**首选** [GitHub Releases](https://github.com/pcypan/mc-workshop/releases/latest)（无需登录，直接下载）：

- `MCWorkshop_Setup_v1.7.12.exe` —— 安装版
- `MCWorkshop_Portable_v1.7.12.zip` —— 解压即用，数据随文件夹走

备用：[夸克网盘分享页](https://pan.quark.cn/s/4fd6c99d415d)（文件名带中文，功能相同）。

> 软件内置官方更新地址，启动后可一键检查新版本；「设置 → 校验安装包」可核对下载完整性。
>
> **关于 SHA256**：当前版本的 GitHub Release 附件、夸克网盘与软件内显示的校验值
> 是同一份文件，哈希完全一致（v1.6.10 已实测五渠道一致，v1.7.2 / v1.7.3 / v1.7.5 / v1.7.10 / v1.7.11 / v1.7.12 沿用同一发布链）。任一下载渠道都可以用
> 「设置 → 校验安装包」核对完整性；若哈希不符请重新下载，不要安装。

## 能做什么

**游戏中心**：扫描本机游戏实例，管理 Java 运行环境、内存与窗口参数，一键启动。

**资源获取**：按中文关键词检索并下载 Mod、资源包、光影、数据包、整合包；支持购物车批量安装与依赖前置补齐。

**汉化工坊**：单文件 / 批量 / 整合包汉化，支持增量、跳过、强制重译三种模式；翻译记忆跨会话复用、术语优先、多 API Key 轮询、暂停续译与断点恢复。

**深度汉化**：FTB 任务书、Patchouli 手册、硬编码文本、光影语言文件，逐项处理且自动备份。

**配套工具**：术语表（内置 CFPA 标准译名 + 用户词库）、存档备份还原、实例配置备份、Mod 健康诊断、完整更新日志与一键诊断包。

**皮肤管理**：内置 114 张离线皮肤（含 14 张披风），按分类筛选、英文名搜索、一键启用；可用图片裁剪生成皮肤，或写描述让 AI 出配方、本地逐像素绘制 64×64 皮肤，无需账号即可通过离线皮肤通道换肤。

**一键联机**：把异地玩家放进同一个虚拟局域网，房主生成 `ET1.` 房间码发给好友即可加入世界，也兼容陶瓦 / HMCL / PCL CE 的 `U/` 通用房间码；无需公网 IP 或服务器。EasyTier 组件已内置在安装包/便携版中，首次联机不用联网下载；虚拟网卡首次启动需管理员授权。

**实例打包**：版本管理右键「打包成整合包」，可导出标准 mrpack（给其它启动器安装）或含 assets / libraries 的完整包（解压即玩），自动排除日志、截图与账号文件。

## 快速开始

1. 下载并安装（或解压便携版），首次启动按引导完成四步速览。
2. 在「游戏中心」选择游戏实例；Java 会自动探测，也可手动指定。
3. 按需要在「资源下载」装 Mod，或直接用「汉化工坊」汉化已有 jar。
4. 在「设置」填入翻译 API Key（OpenAI / DeepL / 百度 / Ollama 等，也可用免费通道）。
5. 汉化完成后回到游戏中心一键启动验证。

## 翻译引擎与 API Key

支持 OpenAI 兼容接口、Ollama、百度、DeepL，以及 Edge / Google / MyMemory 免费通道。

- API Key 存放在 **Windows 系统凭据库**，`config.json` 不落明文；配置备份自动脱敏，可安全同步。
- 目标语言可配置（简体中文 / 繁体中文 / 日文 / 英文），贯通所有内置引擎。
- 术语表优先级：用户词库 > 内置 CFPA 标准词库 > 基础内置词库；`ignore` 列表对内置词库同样生效。

## 隐私与数据

- 全部处理在本机完成，翻译文本仅发送给用户自己配置的翻译服务。
- 配置备份、诊断包**均已脱敏**，不含明文 API Key，可放心分享用于反馈。
- 换机恢复备份后，需要在设置页重新填写 API Key（凭据库不可跨机迁移）。
- 一键诊断包会附带最近的脱敏日志、失败清单、崩溃日志与实例信息，便于排查问题。

## 第三方数据署名

内置 CFPA 简体中文标准译名词库，来自 [CFPAOrg/Minecraft-Mod-Language-Package](https://github.com/CFPAOrg/Minecraft-Mod-Language-Package)，采用 **CC BY-NC-SA 4.0** 协议。本软件为免费非商业工具，按相同方式共享并保留署名。详见 [THIRD_PARTY_DATA.md](THIRD_PARTY_DATA.md)。

## 开发

```bash
flutter pub get
flutter analyze
flutter test          # 1900 项测试（2026-12-03，全部通过）
flutter build windows --release
```

Windows 构建会调用 `scripts/patch_secure_storage_atl.py` 打 ATL 兼容补丁；打包脚本见 `build_installer.iss` 与 `scripts/build_portable.py`。

## 许可

软件本体为免费非商业工具。内置 CFPA 词库数据按 CC BY-NC-SA 4.0 共享，商用前须移除该数据或另获授权；详见 [THIRD_PARTY_DATA.md](THIRD_PARTY_DATA.md)。
