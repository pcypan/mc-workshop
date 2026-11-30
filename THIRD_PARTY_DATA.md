# 第三方数据授权与致谢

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
