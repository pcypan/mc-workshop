# 第三方数据授权与致谢

## 本软件的使用条件（总述）

**MC 模组工坊（MC 汉化启动器）免费使用，不收取任何费用，不允许商业用途。**

整体授权 **CC BY-NC-SA 4.0**（见根目录 `LICENSE`）：署名、非商业、相同方式共享。
本文档所列各项第三方数据**同样受此约束**，且其中多项本身另有限制（见各节「合规声明」）。
**转商业用途前，必须逐项处理本文档标记为「需移除」的内容。**

### v1.7.48 的状态变化（一句话版）

内置皮肤库已于 v1.7.48 清零第三方皮肤（100 张 NameMC 全部移除，由 150 张自研补位到 250 张）。
**但部件池 `skin_part_pool.json` 仍是 NameMC 衍生数据，本次未替换**——所以
「第三方衍生数据」没有归零，只是从「100 张皮肤 + 1 个部件池」缩到「1 个部件池」。
商业分发前仍需处理它，见第二节。

---

## ✅ NameMC 用户投稿皮肤（已移除，v1.7.48）

**这一节现在记录的是历史，不是现状。** 内置皮肤库已不含任何 NameMC 皮肤。

- **曾经存在**：v1.7.46 ~ v1.7.47 期间，内置库有 100 张来自 NameMC 全时热搜榜的玩家投稿皮肤，
  清单 `category: community-picks`，存为 `assets/builtin_skins/hot-<hash>.png`。
- **移除时间**：**v1.7.48**（2026-12-13）。100 张 `hot-*.png` 全部移出仓库，
  配方清单 `tools/community_picks.json` 一并归档到仓外 `Output/backup_namemc_skins/`（`.gitignore` 内，不随包分发）。
- **补位方式**：**不是空缺，而是补齐**——新增 100 张自研替换皮肤（`tools/replacement_recipes.json`）+
  50 张日常题材角色（`tools/daily_recipes.json`），内置库 200 → **250 张，全部自研**。
- **验证**：`test/builtin_skin_test.dart` 硬断言 `source` 全为 `MC 汉化启动器`、
  `NameMC` 与 `community-picks` 计数必须为 0、未知分类必须为零；`python tools/build_skin_manifest.py`
  重建清单为 250 条 / 8 分类 / 88 披风。

### 当初的冲突（保留记录，作为教训）

当初采集违反 NameMC 服务条款第 6 条「Scraping and automated access」：

> You may not use any robot, spider, scraper, crawler or other automated means to access the Service
> or to copy, extract or collect data from it, and you may not reproduce, republish or redistribute
> any substantial portion of the data available on the Service.

该条仅豁免「其公开 API（按文档与限额使用）」与「按 robots.txt 索引公开页面的通用搜索引擎」。
当时的采集脚本直连图片域名并伪造 `User-Agent` 与 `Referer`，**不属于任一豁免**。

**保留这一段是因为它解释了部件池为什么仍有问题**（见下一节）——同一套采集、同一次取舍，
只清掉了皮肤、没清掉衍生池。不要因为皮肤已删就以为这件事完全过去了。

---

## ⚠️ 部件池 `skin_part_pool.json`（**当前唯一的第三方衍生数据**）

**这是 v1.7.48 之后整份文档里唯一还需要在商业分发前处理的一项。**

- **文件**：`assets/skin_part_pool.json`（约 3.9 MB）
- **生成脚本**：`tools/build_skin_part_pool.py`
- **数据来源**：从 **588 张 NameMC 真实皮肤**中裁切眼睛/衣领/下摆等局部贴片，
  经「明度档 + 相对色相 + 相对饱和 + alpha」量化为可重着色模板，
  去重合并后得 **1280 个部件贴片 + 320 套联动壳（8 个壳位 × 40 套）**
  （壳位：hat / jacket / outerSleeve / pants / baseRightArm / baseLeftArm /
  baseRightLeg / baseLeftLeg）
- **权利归属**：衍生自第三方玩家作品，权利归原投稿玩家。文件内仅有
  `source: "NameMC real skins"` 一句，**无逐件署名**（技术上无法追溯）
- **法律性质**：虽然已重新着色、量化，但**切片的构图与形状仍来自原作**，不构成独立创作。
  **仅限个人非商业使用，权利人异议即应移除**
- **为什么没跟着皮肤一起删**：用户决定等自研部件生成效果更好时再整体换掉，
  而不是先删后补（先删会有一段时间「手动绘制器还在，但点开没有部件可选」）。
  **这是一个有意的、已知的折中，不是遗漏。**

### 合规声明

1. 仅限个人非商业使用。
2. 不得商业使用；不得单独抽取再分发。
3. 权利人异议即移除。替换口径：把 `tools/build_skin_part_pool.py` 的输入源从 NameMC 原始图目录改为
   `assets/builtin_skins/` 下的 250 张自研 PNG，重跑生成；`source` 字段同时改为自研表述。

---

## EasyTier（一键联机组件）

- **项目**：EasyTier/EasyTier（<https://github.com/EasyTier/EasyTier>）
- **官网 / 文档**：<https://www.easytier.top/>
- **授权协议**：**GNU Lesser General Public License v3.0（LGPL-3.0）**
  - 协议全文：<https://github.com/EasyTier/EasyTier/blob/main/LICENSE>
- **随包分发的文件**（`components/easytier/2.6.4/`，安装包内落到 `{app}\easytier`）：
  `easytier-core.exe` / `easytier-cli.exe` / `wintun.dll` / `Packet.dll` / `manifest.json`。
  每个文件的 SHA-256 登记在 `manifest.json`，构建时校验。
- **使用方式**：以**未经修改的独立可执行程序**形式随包分发，由本软件以独立进程调用
  （命令行 + RPC Portal 通信），**不链接进本软件代码、不修改其二进制**。
- **合规依据**：LGPL-3.0 允许以独立程序形式随非 LGPL 应用分发；义务为
  ① 声明使用了该库及其许可证（本节即为声明）；② 提供许可证文本；③ 允许用户替换该组件。
  本软件满足 ①②；③ 由「组件以独立 exe 放在 `easytier` 目录、可整体替换」自然满足。
- **致谢**：感谢 EasyTier 项目及其贡献者。

---

## skinview3d（3D 皮肤预览）

- **项目**：skinview3d（<https://github.com/bs-community/skinview3d>）
- **授权协议**：MIT License，Copyright (c) 2014-2018 Kent Rasmussen；
  Copyright (c) 2017-2022 Haowei Wen, Sean Boult and contributors
- **许可证全文**：随资源保留在 `assets/skinview3d/LICENSE.skinview3d.txt`
- **使用方式**：离线 bundle `assets/skinview3d/skinview3d.bundle.js`
  （v3.x，随包分发，未修改）+ 本软件自写的 `preview.html` 宿主页；
  在 App 内通过 WebView2 加载，用于皮肤页的 3D 预览。
- **合规声明**：MIT 允许自由使用与再分发，保留上述版权与许可声明即可。

---

## CFPA 简体中文标准译名词库

本软件内置一份 Minecraft 模组简体中文标准译名词库，数据来源为：

- **项目**：CFPAOrg/Minecraft-Mod-Language-Package（<https://github.com/CFPAOrg/Minecraft-Mod-Language-Package>）
- **官网**：<https://cfpa.site/>
- **来源版本**：commit `80ab947d2d5818fa1f70c90532903ea3c6e97648`（2026-11-12）
- **授权协议**：Creative Commons 署名-非商业性使用-相同方式共享 4.0 国际（CC BY-NC-SA 4.0）
  - 协议全文：<https://creativecommons.org/licenses/by-nc-sa/4.0/>
  - 中文释义：<https://creativecommons.org/licenses/by-nc-sa/4.0/deed.zh>

### 合规声明

1. **署名**：本文件即为署名声明。数据版权归 CFPA 项目及其全体译者所有，
   本软件不主张对原始词条的任何权利。
2. **非商业（NC）**：本软件为**免费、非商业**工具，未就该数据向用户收取任何费用。
   若将来本软件转为商业用途，必须移除内置词库（`lib/core/cfpa_builtin_glossary.dart`）
   或另行取得 CFPA 项目的商业授权。
3. **相同方式共享（SA）**：内置词库文件
   `lib/core/cfpa_builtin_glossary.dart` 为上述数据的派生作品，按 **CC BY-NC-SA 4.0**
   相同协议共享。任何分发该数据（单独或随软件）的行为都必须遵守同一协议并保留署名。
4. **修改说明**：原始 `en_us.lang` / `zh_cn.lang` 经过程序化提取、过滤（去除格式符/
   占位符/长句）与按原文去重（取多数译名），生成方式为 `scripts/gen_cfpa_builtin.py`。
   未加入任何非 CFPA 来源的词条。

### 致谢

感谢 CFPA 项目全体译者与贡献者，以及 phi（Weblate 服务器）、Summpot、Nullpinter、
PeakXing 等社区成员。完整贡献者名单见项目
[Contributors 页面](https://github.com/CFPAOrg/Minecraft-Mod-Language-Package/graphs/contributors)。

---

## 增量补丁词库 `assets/delta_builtin_glossary.json`（30,145 条）

内置词库的第五层，专补「四个快照都还没收」的新生态（1.21+）词条。它不是独立数据源，
而是下列三处来源的**差集**（只保留前四层不存在的 key），生成脚本
`scripts/gen_glossary_delta.py`，头注释见 `lib/core/delta_builtin_glossary.dart`。

| 来源 | 具体版本 | 协议 | 贡献 |
|---|---|---|---|
| A. VM汉化组 i18n-Dict-Extender | 发布 `dict-update-2026-12-18-1605` 的 `Dict-Mini.json`（403,175 条） | CC BY-NC-SA 4.0 | 15,826 条 |
| B. CFPA 1.21 语言包 × 本地 jar 的 `en_us` 配对 | 发布 `Snapshot-20261210130936` 的 `Minecraft-Mod-Language-Modpack-1-21.zip`（1,170 个 mod 的 `zh_cn`，包内无英文，须按 modid + key 与本机 jar 配对） | CC BY-NC-SA 4.0 | 1,144 条 |
| C. 整合包 jar 自举（jar 内 `en_us`×`zh_cn` 按 key 配对） | 采样 COBBLEVERSE 1.8.1（137 jar）+ DeceasedCraft_Beta（306 jar） | 译文版权归各模组作者与译者，无统一协议 | 15,296 条（内部 20,680 条已存在于前四层） |

### 合规声明

1. A、B 两源与 CFPA 词库同协议（CC BY-NC-SA 4.0），署名、非商业、相同方式共享同样适用。
2. **C 源是本次唯一的灰色地带**：配对出来的译文来自各模组随包发布的 `zh_cn.json`，
   权利归原作者/译者，本软件仅在内部做术语复用、不再分发原始语言文件。
   **转商业用途前必须移除本层，或改用 `--jar-dir` 为空 + 只跑 A/B 的方式重新生成。**
3. 所有条目都经过同一套清洗：去格式符、去长句（英文 >80 / 中文 >60 字符）、
   去无中文、去英中相同；**带格式指示符（`%d` / `%s` / `%%`）的整对丢弃**，
   避免把「已加载个模组」这种数字被抠掉的译文写进语言文件（本次丢弃 2,171 对）。
4. 刷新方式（发版前跑一次，一条命令做完「查更新 → 下载 → 自举 → 生成 → 差异对比」）：

   ```
   python scripts/refresh_glossary_delta.py            # 只体检：看官方是否有新版、新产出多少条、和现有资产差在哪
   python scripts/refresh_glossary_delta.py --apply    # 确认后写回 assets/ 并同步计数常量与测试断言
   ```

   - A/B 两个源自动查官方 release（i18n-dict 取 `Dict-Mini.json`；CFPA **不能**用 `latest`，
     那是陈旧的 `autobuild` 滚动版，脚本会列出 release 按发布时间取最新且带
     `Minecraft-Mod-Language-Modpack-1-21.zip` 的 Snapshot），tag 与 `build/glossary_cache/state.json`
     一致时直接复用缓存，不重复下载；下载走 `gh-proxy.com` → `ghfast.top` → 直连兜底。
   - C 源自动扫 `D:\MCWorkshop\.minecraft\versions\*\mods` 与 `D:\mc_cov_test\pack\overrides\mods`，
     同名 jar 只扫一次；`--jar-dir/--jar-root` 可加目录，`--no-jars` 跳过 C 源。
   - **C 源会被本工具自己污染**：本工具托管过的实例，其 jar 里的 `zh_cn` 已含本工具写入的译文，
     默认仍纳入（与历史口径一致），但脚本会逐池标注「本工具托管」；只要社区原包译料时加
     `--skip-tool-managed`。
   - `--offline` 完全用缓存；`--apply` 会改 `assets/delta_builtin_glossary.json`、
     `kBuiltinEffectiveGlossaryCount` 与 `test/` 里的三处硬编码断言，跑完按提示做
     `flutter analyze` + `flutter test test/delta_glossary_probe_test.dart`。
   - 底层生成仍是 `scripts/gen_glossary_delta.py`，可单独调用：

   ```
   python scripts/gen_glossary_delta.py --dict-mini Dict-Mini.json \
       --cfpa-zip Minecraft-Mod-Language-Modpack-1-21.zip \
       --jar-dir <整合包 mods 目录> --out assets/delta_builtin_glossary.json
   ```

### 实测效果（屏蔽用户词条、不调 API）

- DeceasedCraft_Beta（1.20.1，306 mod，37,572 键）：本地可覆盖 88.4% → **90.0%**。
- COBBLEVERSE 1.8.1（1.21.1，136 mod，29,916 键）：81.6% → **82.6%**。
- 结论：本层对老包是纯增益；对 1.21 新生态增益有限，缺口主要来自社区尚未翻译的
  模组（cobblecuisine / rctmod / pokeblocks / cobbreeding 等，词库命中率 0–16%），
  那部分只能靠 AI 翻译或用户词库反哺。

---

## OpenCC 繁简字表

- **项目**：BYVoid/OpenCC（<https://github.com/BYVoid/OpenCC>）
- **来源文件**：`data/dictionary/TSCharacters.txt`（繁→简）与
  `data/dictionary/STCharacters.txt`（简→繁，用于交叉剔除简繁两用字）
- **授权协议**：Apache License 2.0
- **使用方式**：程序化提取常用汉字区（U+4E00–U+9FFF）的一对一映射共 2,879 条，
  生成 `lib/core/zh_converter.dart`，仅用于中文检索的繁简归一化。
  原始字表未随软件分发，文件头已保留来源与许可声明。

---

## PCL WikiEntries 中文对照

- **来源**：Meloong-Git/PCL 项目 `main` 分支 `PCLCS/Resource/WikiEntries.txt`
  （<https://github.com/Meloong-Git/PCL>），原始条目来自 MC百科。
- **授权状态**：PCL 仓库 license 字段为 `Other / NOASSERTION`，仓库内未提供
  LICENSE 文件，`WikiEntries.txt` 也没有单独的授权声明。**该文件只保留名称对照
  字段，不含 PCL 代码；如用于商业发行，需先自行取得数据权利人授权。**
- **使用方式**：`scripts/gen_wiki_entries.py` 解析出 11,600 条
  `slug ↔ 中文名/英文名`，生成 `lib/core/wiki_entries_builtin.dart`（约 573 KB），
  首次启动写入 `userdata/resource_names.json`。仅用于中文检索归一化与名称显示；
  PCL 的热度编码等运行时数据一律不导入。
- **合规约束**：本软件保持免费、非商业分发；与 CFPA 数据一同遵守 CC BY-NC-SA 4.0
  的非商业要求。

---

## MC百科分类页对照（可选导入脚本）

- **来源**：MC百科站 `https://www.mcmod.cn/class/category/<分类>-<页>.html`
  的公开分类列表页，条目链接文字中的 `[缩写]中文名 (English Name)`。
  `scripts/import_mcmod_names.py` 按分类分批抓取；站点 robots.txt 未禁止该路径，
  脚本默认只抓 10 页、请求间隔 0.4 秒、失败退避，全量由使用者自行决定。
- **授权状态**：条目来自 MC百科词条，与上方 PCL WikiEntries 的数据同源，
  未取得单独授权。**仅供免费非商业分发；商业发行前需自行取得数据权利人授权。**
- **使用方式**：脚本输出 `mcmod_names_import.json`（已加入 .gitignore），
  可用 `--target userdata/resource_names.json` 合并进运行时对照表；
  已有记录的非空字段与 `source=user` 的用户译名不会被覆盖。脚本不会自动运行，
  也不会随软件分发抓到的数据。
- **合规约束**：与 CFPA、PCL 数据一同遵守非商业要求；不要高频抓取给站点施压。

---

## 其他来源

- 内置基础词库 `lib/core/builtin_glossary.dart` 移植自本软件 Python 版自建词条，
  不涉及第三方数据。

---

## authlib-injector（离线皮肤功能）

- **项目**：yushijinhun/authlib-injector（<https://github.com/yushijinhun/authlib-injector>）
- **官网 / 下载**：<https://authlib-injector.yushi.moe/>（BMCLAPI 镜像：<https://bmclapi2.bangbang93.com/mirrors/authlib-injector/>）
- **授权协议**：AGPL-3.0 或更高版本，附带「AUTHLIB-INJECTOR 例外」条款
  - 协议全文：<https://github.com/yushijinhun/authlib-injector/blob/develop/AGPLv3-with-authlib-injector-exception.txt>
- **使用方式**：jar（v1.2.8，SHA-256 `9c7f4343…b10`）**以未经修改的二进制形式随安装包分发**
  （`assets/authlib-injector-1.2.8.jar`），启动时复制到数据目录 `authlib/` 并校验 SHA-256；
  内置资源缺失/校验不过时降级从 BMCLAPI 镜像下载。均以外部 Java Agent 通过 `-javaagent:`
  参数加载进游戏进程，不修改、不链接进本软件代码。
- **合规依据**：AGPL 例外条款明确允许以下三种用法不导致本软件被 AGPL 涵盖：
  1. **以未经修改的二进制形式打包（本软件采用的方式，jar 原样随包分发）**；
  2. 通过其进程间通信接口（HTTP API）交互；
  3. **作为 Java Agent 加载进 JVM（本软件同时采用的方式）**。
- **致谢**：感谢 authlib-injector 及其作者 yushijinhun，以及 BMCLAPI 提供的国内下载镜像。
