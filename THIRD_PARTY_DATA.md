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

## 其他来源

- 内置基础词库 `lib/core/builtin_glossary.dart` 移植自本软件 Python 版自建词条，
  不涉及第三方数据。
