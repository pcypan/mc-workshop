# AI 直绘：规则库（模型写画法时的唯一依据）

这份文件是"内置只做引导"里的引导。模型不许碰渲染器、不许碰 PNG 编码、
不许碰 UV 表，只许在这份规则允许的范围内产出 spec 或 ops。

## 一、三层与边界

```
用户输入角色名
   ├─ 词表内 → 模型出 spec（约 150 token）
   └─ 词表外 → 模型出「差异 ops」（约 1.1k token）
                    ↓
           spec ──compiler──→ ops（唯一 IR）
                    ↓
         执行器 dsl_skin.py（5 原语，模型碰不到）
                    ↓
         校验器 --validate（四条硬断言，模型不能自己判过）
                    ↓
         独立评审（拼版 + rubric，见"评分"一节）
```

不许做的事：重写 `draw_*` 函数、直接调 `Canvas`/`write_png`、自己声明"这版可用"。

## 二、原语（7 个）

| op | 参数 | 用途 |
|---|---|---|
| `fill_face` | block, face, color | 整面铺色 |
| `face_rect` | block, face, dx, dy, w, h, color | 面内画一块；**允许越界溢出到相邻面**（冠峰、头盔鳍靠这个） |
| `face_set` | block, face, dx, dy, color | 面内点一个像素（高光、瞳孔） |
| `face_clear` | block, face | 整面清成透明（头盔开脸窗、侧面开口靠这个） |
| `fill` | x, y, w, h, color | 画布绝对坐标（披风这种独立图用） |
| `set` | x, y, color | 绝对坐标单点 |
| `clear` | x, y, w, h | 绝对坐标清空 |

`dx/dy` 是相对**该面左上角**的偏移，不是画布坐标，也不能是负数。

颜色三种写法：`"#RRGGBB"` / 命名色 `"base"` / `{"shade":["base",1.02]}` /
`{"mix":["eye","white",0.70]}`。t=0 取前者，t=1 取后者。可嵌套。

## 三、UV 坐标（硬约束，错一个像素整张图错位）

内层（皮肤本体）：

| 块 | 原点 | 尺寸 (w, d, h) |
|---|---|---|
| head | (0,0) | 8×**8**×8 |
| body | (16,16) | 8×**4**×12 |
| rightArm | (40,16) | 4×**4**×12 |
| leftArm | (32,48) | 4×**4**×12 |
| rightLeg | (0,16) | 4×**4**×12 |
| leftLeg | (16,48) | 4×**4**×12 |

**深度 d 不是 1，这是最容易错的地方。** 头的 d=8、躯干和四肢的 d=4，
所以「侧面」是 8 宽或 4 宽，不是 1 宽；「顶部」是 8×8 或 8×4，不是 1 行。
写 ops 时当面宽高度不确定，一律用 `face_rect()` 现算，不要手填 1。

外层（帽子/外套）在块名前加 `o_`，例如 `o_head` = (32,0)，同样是 8×8×8。

面的取法：`top=(x+d,y,w,d)`、`bottom=(x+d+w,y,w,d)`、`right=(x,y+d,d,h)`、
`front=(x+d,y+d,w,h)`、`left=(x+d+w,y+d,d,h)`、`back=(x+2d+w,y+d,w,h)`。

尺寸硬限制：皮肤只能是 64×64，披风只能是 64×32。半像素、65×65 一律拒收。

## 四、踩过的坑（每条都是实测，勿重犯）

1. **金箍只能 1 行。** 2 行会读成帽檐，不像发箍。
2. **冠模式必须把内层头顶面也铺冠色。** 否则 14° 俯视时露出白色内层头顶，像戴了白帽。
3. **眼睛必须"白底 + 深瞳"两行。** 单色四像素在 300px 上读成墨镜；第二行要 `mix(eye, dark, 0.18)` 压暗。
4. **第三只眼不能放第 0 行。** 会被冠带盖死，从 2 行起、加深色眶。
5. **膝线别用灰。** 在红腿上会浮出一条亮带，应该用暗红（base 的 0.72）。
6. **红横带别放躯干底行。** 会读成红内裤。
7. **肩甲不画顶面，俯视会糊。** 手臂顶面要跟着 plate 色走。
8. **内侧暗缝只有 1px，放大预览会被读成"手臂断开"。** 该留，但别再加宽。
9. **连续型杠杆在 64×64 上等于零。** 对比度 ±0.2、亮度 ±10% 肉眼不可见；变异只能换离散部件（头饰 / 配色方案 / 披风风格）。
10. **披发只画外层头侧面，在近正面视图看不见。** 正面还要压鬓发（左右各 1 列）。
11. **冠的峰要溢出到正面。** `face_rect` 在 top 面上用 h=2/h=3 越界写，才在正面看到三峰。
12. **面宽不许手填 1。** 外层头 d=8、躯干和四肢 d=4，侧面是 8 宽或 4 宽。手填 1 会得到一条 1px 竖线，且只在放大预览里露馅——这是本轮唯一一次四款全错的原因。
13. **头盔那种"开脸窗"必须用 `face_clear`。** 先清空整面再补边框，否则内层脸被外层盖死。
14. **对拍以现网 PNG 为准，不以"代码看起来该怎样"为准。** `ultraman_gen` 里腹部中缝写的是 `fh - ty - 3`（高度减绝对 y），恒为负，那行从来没画出来过。转译时把它"修好"反而对不上——旧代码的死路径也是既成事实的一部分，要改就单独改、单独出对比图。
15. **`flutter_test` 会把真实 HTTP 拦成「400 + 空响应体」。** 在 test 里调真实模型接口，必须先 `TestWidgetsFlutterBinding.ensureInitialized()` 再 `HttpOverrides.global = null`，否则所有请求都返回 400、body 长度为 0，看起来像 Key 或模型名错。这个假 400 曾骗过一整轮排查。
16. **模型最缺的不是配色，是"可变标志"。** 让模型写关羽，它会正确给绿袍金饰，却把 `face` 填成普通肤色、把长髯漏掉——图和"关公"无关。64×64 上能立住身份的只有四样：脸色/面纹（`face`）、胡须（`beard`）、披发（`hair`）、第三只眼（`third_eye`）。提示词里已经把这条写成硬规则第 7 条。
17. **GUI 点不动界面时，走「widget 测试出图」这条路，别跟鼠标坐标死磕。** `tools/skin_page_cli_test.dart` 把皮肤生成器页真渲染出来并落 PNG，四个必须知道的点：
    - **点击要放进 `tester.runAsync` 里做**。`renderDirect` 读 IR、`encodeRgbaToPng` 走 `ui.decodeImageFromPixels` 都是引擎线程回调的真实异步；在 fake-async 区里触发，回调永远投不进来，界面会永远停在「正在出图…」（现象是 `_directBusy` 一直为真、候选卡 0 张）。
    - **皮肤预览图要「先 build、再给真实时间、再 pump」**。`SkinFigure` 是解码成 `ui.Image` 后 `drawImageRect` 画的；解码请求在建卡那一帧才发出，所以得 `pump` → `runAsync(500ms)` ×3 → `pump`，否则卡片里只有一个灰色小人占位。
    - **golden 里的中文默认全是方块**（Ahem）。把系统 `simhei.ttf` 用 `FontLoader` 注册成多个族没用，关键是在 `ThemeData(fontFamily: 'CliFont')` 里给默认文本样式指定这个族；图标要另外把 SDK 的 `material_fonts\MaterialIcons-Regular.otf` 注册成 `MaterialIcons`。
    - **`Scrollable.ensureVisible` 必须 `duration: Duration.zero`**。带时长会返回一个由帧驱动的动画 Future，`await` 它就死锁。对齐全页的 `pumpAndSettle` 也会挂（页面有常驻动画），一律用定长 `pump`。
    - 用法：`flutter test --no-pub --update-goldens tools\skin_page_cli_test.dart`，产物 `build\cli_ui_catalog.png`（0 token 路径）与 `build\cli_ui_model.png`（模型写规格路径），逐步日志落 `build\cli_steps.txt`。

## 五、什么时候用 spec、什么时候用 ops

spec 能表达的：头型（general/monkey）、头饰四档（none/band/crown/helmet）、
躯干三档（plate/robe/bare）、脸（眼/第三眼/口鼻/耳/鬓发/胡须）、腰封、下摆、
护腕、靴、条纹、披风（含 style 与徽记）。

spec 表达不了的才上 ops，而且**只写差异**：不要重画整只皮肤，只提交需要
覆盖的那几个面的 `face_rect`。头部一整块约 35 条 op，这是常规上限。

## 六、评分（生成者不许自评）

打分走独立流程：多张拼成一张 4 列拼版，一次看，按两个维度 0~5：

- **辨识度**：一眼能不能读出"这是谁/什么身份"
- **工艺**：色阶层次、细节密度、接缝干净、配色协调

阈值：工艺 < 2.5 淘汰；辨识度 ≤ 2 淘汰；3.0 可用线、3.5 推荐线。
±1 分是噪声，别拿 4 分和 3 分做取舍。**UI 只显示档位，不显示小数。**

拼版必须用**正面（view=0）**。45° 视角会把深色侧发糊成黑块，对没做侧面的
皮肤系统性偏低——那是"侧面做没做"，不是"工艺好不好"。

## 七、冻结的接口

| 命令 | 作用 | 通过标准 |
|---|---|---|
| `python tools/spec_to_ops.py --check` | 通用 spec → IR 回归（2 角色 × 原版+3 变体，含披风） | 8 张皮肤 + 4 张披风零差异 |
| `python tools/ultraman_to_ops.py --check` | 奥特曼专用函数 → IR 回归（4 款） | 4 张零差异 |
| `python tools/dump_ir.py` | 导出 IR + Python 像素到 `build/ir` | 7 份 |
| `flutter test --no-pub tools/direct_skin_engine_test.dart` | Dart 执行器 ↔ Python 逐字节 | 全零差异 |
| `flutter test --no-pub tools/direct_catalog_test.dart` | 目录 × 配色自检、名字匹配、原色对基线 | 全绿，产物落 `build/direct_ui` |
| `python tools/dsl_skin.py --validate <png>` | 四条硬断言 | 全部通过才算可用 |

合计 12 张皮肤进 Python 回归集，7 份 IR 进 Dart 对拍集。任何一张出现非零差异，IR 路径就不许替换手写函数。

### Dart 侧（App 里真正跑的那份）

| 文件 | 职责 |
|---|---|
| `lib/core/direct_skin_engine.dart` | 7 原语 + 颜色表达式，UV 查 `skin_uv_layout.dart` |
| `lib/core/direct_skin_catalog.dart` | 名字 → IR → 三套配色；未收录返回 null |
| `lib/ui/skin_craft_page.dart` `_buildDirectCard` | AI 设计页的直绘入口与三张候选 |

两条路线产物归一（都落 `_skinPng`/`_capePng`），所以预览、3D、入库共用，改直绘不需要碰下游。
