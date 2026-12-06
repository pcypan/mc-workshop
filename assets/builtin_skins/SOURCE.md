# 内置皮肤来源说明

本目录共 **114 张 64×64 皮肤 PNG**（另有 14 张 64×32 披风 PNG），全部随安装包分发、完全离线可用。来源分成两部分。

## 一、56 张原创生成皮肤（推荐优先使用）

由 **MC 汉化启动器内置皮肤生成器**制作：先写结构化配方（调色板 + 各部位零件开关 + 纹样 + 面部细节），再按 Minecraft UV 坐标逐像素绘制，硬边、配色统一、正背镜像对称。

- 清单标记：`source = MC 汉化启动器`、`credit = 原创设计，由内置皮肤生成器绘制`（奥特曼四款见下方版权说明）。
- 完整配方保存在 `tools/builtin_recipes.json`（早期 42 张）与 `tools/demo_recipes.json`（科幻/魔幻 8 款）；奥特曼四款走 `lib/core/recipe_generator.dart` 的 canonical 模板；改完后执行 `flutter test tools/render_builtin_recipes.dart` 或对应演示脚本即可用同一套生成器重绘 PNG。
- 其中 **42 张**是首轮按 v7/v8 规则制作的四个分类皮肤，**9 张**骑士主题另带披风 PNG（清单里以 `cape` 字段登记，导入皮肤库时一并落盘并随 Yggdrasil 下发）。
- 另 **14 张**是按 v9 标准新作：科幻/魔幻 8 款（星舰指挥官 / 霓虹浪人 / 火星拓荒者 / 量子守卫 / 森语游侠 / 霜月法师 / 焰心龙骑 / 星辉祭司，5 款带披风）、奥特曼 4 款、真实模型按 v9 提示词生成 2 款（冰霜女骑士 / 赛博机械师）。它们按调色板蓝图 + 八项接缝清单制作，纹样克制（仅 2 款使用），发型/头盔、眉眼嘴、明暗四阶齐全。
- **奥特曼版权边界**：迪迦 / 赛罗 / 泰罗 / 初代四款为粉丝向示例，角色形象与名称版权归圆谷制作；清单 `credit` 已如实标注。个人非商业使用请保留标注，公开商业分发前请自行确认授权，或移除这四款。
- 无外部素材、无真人形象；除明确标注的四款奥特曼外不含角色/品牌形象，可自由分发。

## 二、58 张 MC Seed Maps 皮肤（历史内置）

抓取自 **MC Seed Maps**（https://mcseedmaps.com/skins），抓取日期 2026-11-29。

- 站点页面声明这些皮肤是 MC Seed Maps 原创、逐像素绘制，不含默认皮肤、游戏/影视角色、品牌或真人，且免费下载使用、可编辑。
- 结构化数据标注：`creator = MC Seed Maps`、`creditText = MC Seed Maps`、`copyrightNotice = Original design by MC Seed Maps`。
- **授权边界**：站点授权文字只写到「下载当皮肤用 / 编辑」，没有明确写明允许打包进第三方软件分发。本启动器将其作为内置可选皮肤随包分发；若用于公开商业分发，建议优先推广上面 56 张原创皮肤，或联系站点作者确认授权。

## 内容明细

- 共 114 张，均为 64×64 PNG，Java 版 classic / slim 模型均可直接使用。
- 四个分类：
  - `casual-and-cozy` 日常休闲 25 张
  - `explorers-and-adventurers` 探险户外 25 张
  - `knights-and-warriors` 骑士战士 30 张
  - `sci-fi-and-tech` 科幻科技 34 张
- 文件名、名称、模型、分类、来源见 `manifest.json`。
- 原始抓取直链规律：`https://mcseedmaps.com/skins/{id}.png`（注意不是 `/skins/preview/{id}.png`，后者是 128×256 渲染预览图，不能直接当皮肤）。
