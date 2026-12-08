# 内置皮肤来源说明

本目录共 **154 张 64×64 皮肤 PNG**（另有 **38 张 64×32 披风 PNG**，合计 192 个文件），
全部由 **MC 汉化启动器内置皮肤生成器**制作，随安装包分发、完全离线可用。

**目录中不存在任何外部抓取的皮肤**。v1.7.43 起，早期从 MC Seed Maps 抓取的 58 张第三方皮肤已全部移除
（见下方「历史沿革」），内置皮肤 100% 自研，可自由分发、可上架 GitHub / 网盘，无第三方授权风险。

## 一、制作方式

皮肤不是画图软件手绘，而是**配方驱动逐像素生成**：

1. 先写结构化配方（JSON）：调色板 + 各部位零件开关（发型/头盔/胡须/纹样/外套/披风）+ 面部细节（眉眼嘴）+ 着色模式。
2. 由 `lib/launcher/pixel_skin_painter.dart` 按 Minecraft 标准人形 UV 布局逐像素绘制，走五阶明度色阶（`ShadeRamp`）+ 六面导光（顶 1.00 / 前 0.72 / 后 0.68 / 侧 0.52 / 底 0.25）+ 圆柱渐变，得到硬边像素风与统一的明暗层次。
3. 自动后处理保证可读性：接缝描边（两遍扫描，避免黑边扩散）、明度下限（死黑抬亮）、眼睛/下巴对比度自适应。

**配方是唯一数据源**，改配方重跑脚本即可重绘 PNG：

| 配方文件 | 内容 | 重绘方式 |
|---|---|---|
| `tools/builtin_recipes.json` | 首批 42 张原创日常/探险/骑士/科幻 | `flutter test tools/render_builtin_recipes.dart` |
| `tools/demo_recipes.json` | 科幻/魔幻 8 款早期演示皮肤 | 同上 |
| `tools/character_recipes.json` | **100 款知名角色原创演绎**（新增） | 同上 |
| `lib/core/recipe_generator.dart` | 奥特曼 4 款 canonical 模板 | `flutter test tools/render_ultraman_builtin.dart` |

改完 PNG 后必须重跑清单生成，保证 `manifest.json` 与磁盘严格同步：

```bash
python tools/build_skin_manifest.py
```

清单会做双向校验（清单条目必须有 PNG / 磁盘 PNG 必须登记），`test/builtin_skin_test.dart` 也会逐条断言文件存在。

## 二、版权边界（重要）

### 2.1 100 款知名角色皮肤 = 原创演绎，不含官方形象

`manga-legends` / `super-heroes` / `game-protagonists` / `animation-classics` 四个分类共 100 款皮肤，
题材取材于大众熟知的角色**风格**，但在法律与实务上都按「原创演绎」处理：

- **不使用任何原作角色名、作品名、商标名**。皮肤名全部自造，例如 `Sunfire Voyager`、`Verdant Bladebearer`、`Cobalt Champion`、`Crimson Nocturne`。
- **不复刻官方标志物**：不画官方 Logo、胸标、徽章图形、专属武器、精确服装版型。
- **只做三层抽象暗示**：① 配色气质（主色/辅色组合）② 轮廓剪影（发型体量、头盔轮廓、披风有无）③ 抽象标志物（几何块面替代具体纹章）。
- **不含任何真人肖像**，不基于照片或名人外形。
- 结论：可以自由分发、可以打包进商业安装包、可以公开托管代码与资源，无需向任何版权方取得授权。

如果你希望更强的「像」，请自行修改配方（`tools/character_recipes.json`）再重绘——本目录内的成品按上述边界刻意保持距离。

### 2.2 奥特曼 4 款（唯一的例外，需保留标注）

`ultraman-tiga.png` / `ultraman-zero.png` / `ultraman-taro.png` / `ultraman-classic.png` 四款为**粉丝向示例**，
角色形象与名称版权归**圆谷制作（Tsuburaya Productions）**所有，清单 `credit` 字段已如实标注。

- 个人非商业使用：请保留清单里的版权标注。
- 公开商业分发前：请自行确认授权，或直接移除这四款（其余 150 张不受影响）。
- 这四款是历史遗留的内置示例，不在本次新增的 100 款演绎皮肤范围内。

### 2.3 其余 50 张

`casual-and-cozy` / `explorers-and-adventurers` / `knights-and-warriors` / `sci-fi-and-tech`
四个原有分类里的非奥特曼条目，都是纯原创设计，不含任何角色、品牌或真人形象，可自由分发。

## 三、内容明细

154 张均为 64×64 PNG，Java 版 classic / slim 两种模型均可直接使用；38 张带披风（清单 `cape` 字段登记，
导入皮肤库时一并落盘，并随 Yggdrasil 皮肤站下发）。

| 分类 | 中文名 | 数量 | 说明 |
|---|---|---|---|
| `manga-legends` | 日漫风格 | 30 | 新增 · 知名角色原创演绎 |
| `super-heroes` | 超英风格 | 25 | 新增 · 知名角色原创演绎 |
| `game-protagonists` | 游戏主角 | 25 | 新增 · 知名角色原创演绎 |
| `animation-classics` | 动画经典 | 20 | 新增 · 知名角色原创演绎 |
| `sci-fi-and-tech` | 科幻科技 | 22 | 原有 + 奥特曼 4 款 |
| `casual-and-cozy` | 日常休闲 | 11 | 原有 |
| `knights-and-warriors` | 骑士战士 | 11 | 原有，披风最多 |
| `explorers-and-adventurers` | 探险户外 | 10 | 原有 |
| **合计** | | **154** | 披风 38 张 |

文件名、显示名、模型（classic/slim）、分类、来源、披风、credit 全部见 `manifest.json`。

## 四、历史沿革

| 版本 | 变化 |
|---|---|
| v1.7.42 及以前 | 114 张皮肤 = 56 张原创 + 58 张抓取自 MC Seed Maps |
| **v1.7.43** | 移除 58 张第三方抓取皮肤（含 4 张非奥特曼的外部形象）；保留 54 张原创本体 + 14 张披风；**新增 100 款知名角色原创演绎皮肤 + 24 张披风**；清理后重绘全部存量皮肤，统一走色阶着色 |

移除的 58 张 PNG 未随包保留。若需追溯，见 git 历史 v1.7.42 tag。

## 五、质量基线

全量 154 张皮肤经两套自动体检，**0 项可疑**：

| 指标 | 平均 | 说明 |
|---|---|---|
| 颜色数 | 516.5 | 单张最多上千，杜绝「11 色平涂」 |
| 明度分桶覆盖 | 9.06 / 10 | 0..1 分 10 桶，几乎铺满 |
| 水平相邻明度跳变率 | 33.3% | 参照 jeb_ 真实皮肤 40.2%，纹理有细节不呆板 |
| 不透明覆盖率 | 46.9% | 标准人形 UV 理论值（1920/4096），带外层配件到 60% 属正常 |

体检脚本：`tools/skin_quality_audit.dart`（量化指标）、`tools/skin_visual_check.dart`（外观判据，含脸部明度差、眼部对比、面罩上沿轮廓、外层盖满、身体纯色等 6 类）。
