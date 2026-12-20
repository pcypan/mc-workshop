part of 'pixel_skin_painter.dart';

/// 六面坐标。字段仍是块起点 + 尺寸，但每个面的偏移都从
/// [skinFaceRectOf] 取——公式只有 core/skin_uv_layout.dart 那一份。
class _OuterFaces {
  const _OuterFaces(this.x, this.y, this.w, this.d, this.h);

  final int x, y, w, d, h;

  int get sideY => skinFaceRectOf(x, y, w, d, h, SkinFace.right).y;
  int get topX => skinFaceRectOf(x, y, w, d, h, SkinFace.top).x;
  int get frontX => skinFaceRectOf(x, y, w, d, h, SkinFace.front).x;
  int get leftX => skinFaceRectOf(x, y, w, d, h, SkinFace.left).x;
  int get backX => skinFaceRectOf(x, y, w, d, h, SkinFace.back).x;

  /// 六面全部填色。
  void fillAll(PixelBuffer b, ui.Color color) {
    for (final face in SkinFace.values) {
      final r = skinFaceRectOf(x, y, w, d, h, face);
      b.fill(r.x, r.y, r.w, r.h, color);
    }
  }
}

_OuterFaces _faces(String part) {
  final v = kOuterBlocks[part]!;
  return _OuterFaces(v[0], v[1], v[2], v[3], v[4]);
}

/// 内层块表见 core/skin_uv_layout.dart 的 [kBaseBlocks]（这里只做取用）。
_OuterFaces _baseFaces(String part) {
  final v = kBaseBlocks[part]!;
  return _OuterFaces(v[0], v[1], v[2], v[3], v[4]);
}

/// 腿部外层：窄缝 / 裤脚 / 膝带三选一，而且有 32% 干脆不画。
///
/// 依据（587 张真人逐面实测，见 CHANGELOG v1.10.10 的腿部表）：
/// - 只有 **62%（93/150）** 有腿部外层，38% 完全空；
/// - 有的那批也**没有一件是整条裤筒**：`front` 逐行密度 0.19~0.32，换算下来
///   就是「四列里占一列、从上贯到下」的一条窄缝；其余是 2 行裤脚、2 行膝带。
/// - 内侧面永远是空的（真人 rightLeg 的 left 面 0.000），只有外侧面有值
///   （0.146），说明存在一条贴着腿外侧的缝线。
///
/// 为什么「配方写了 full 也不给整裤筒」：真人的裤子画在**内层**（base 腿），
/// 外层只补一道缝线/裤脚。我们的 base 腿本来就已经是裤色，外层再铺满一层
/// 等于把裤子画两遍，覆盖率直接顶到 1.0（真人 0.107）。
void _fillLegOuter(PixelBuffer b, String part, ui.Color color,
    {required int sel,
    required int shape,
    required bool ramp,
    String style = 'auto',
    int? hemRow}) {
  final f = _faces(part);
  final sr = ramp ? ShadeRamp(color) : null;
  final front = sr?.forLight(FaceLight.front) ?? color;
  final back = sr?.forLight(FaceLight.back) ?? PixelBuffer.darken(color, 0.90);
  final side = sr?.forLight(FaceLight.side) ?? PixelBuffer.darken(color, 0.94);
  // 外侧面的 x：右腿的外侧是 right 面，左腿的外侧是 left 面。
  final outerX = part == 'leftLeg' ? f.leftX : f.x;
  // 镜像：右腿窄缝贴右边、左腿贴左边，两条腿看起来才是对称的一对。
  final col = part == 'leftLeg' ? 0 : f.w - 1;
  // 布料实际到哪一行结束：露肤配额（短裤）把内层下 1/3 改成了肤色，外层
  // 再画到脚踝就等于在裸小腿上套一圈裤脚。`hemRow` 是最后一格布料的绝对行号。
  final hem = hemRow ?? (f.sideY + f.h - 1);

  void cuffRows(int rows, {int? atY}) {
    for (var i = 0; i < rows; i++) {
      final y = (atY ?? hem) - i;
      b.fill(f.frontX, y, f.w, 1, front);
      b.fill(f.backX, y, f.w, 1, back);
      b.fill(f.x, y, f.d, 1, side);
      b.fill(f.leftX, y, f.d, 1, side);
    }
  }

  // 短裤：裤脚是唯一的可见意图，落点要压在「内层裤色换成肤色」的那一行上
  // （第三段开头，即 h*2/3 的最后一格）。画在脚踝那一行会变成一圈悬在
  // 小腿皮肤上的深色环——正面预览里读作「肉色袜子」。
  if (style == 'short') {
    if (sel < 38) return;
    cuffRows(2);
    return;
  }
  if (sel < 38) return; // 38% 没有腿部外层（真人 38%，即 62% 有）

  if (shape < 45) {
    // 62% 里最常见的形态：一列窄缝从腰贯到布料末端 + 两侧各 2 行缝线。
    // 不做到底行：末行是鞋/靴那一格，窄缝压上去会读成「一条竖线划过了鞋」。
    final stripH = hem - f.sideY;
    b.fill(f.frontX + col, f.sideY, 1, stripH, front);
    b.fill(f.backX + col, f.sideY, 1, stripH, back);
    b.fill(outerX, hem - 1, f.d, 2, side);
    b.fill(part == 'leftLeg' ? f.x : f.leftX, hem - 1, f.d, 2, side);
  } else if (shape < 75) {
    cuffRows(2); // 裤脚
  } else {
    // 膝带：只画中段正面/背面三行，侧面留空。
    final y = f.sideY + (f.h ~/ 2) - 1;
    b.fill(f.frontX, y, f.w, 3, front);
    b.fill(f.backX, y, f.w, 3, back);
  }
}

/// 手臂外层（袖子）：一道袖口 / 两行袖口 / 一道竖缝 / 整只袖筒，31% 不画。
///
/// 依据（587 张真人，手臂外层 4 面，见 `_arm_report.py`）：
/// - **31.4% 完全没有**手臂外层，68.6% 有；
/// - 逐面中位 `right=0.083 front=0.125 left=0.083 back=0.083`——0.083 正好是
///   「四列里占一行」，也就是**一道袖口线**，不是袖筒；
/// - 但均值 0.190 远高于中位 0.092，说明分布是双峰的：约 6% 的皮肤整只袖子
///   铺满（0.9~1.0），中间 0.2~0.4 还有两成。
/// 旧逻辑只有「5 行裤脚式袖口（0.417）」和「一个像素都没有」两档，50 张的
/// 直方图在 0~0.1 和 0.4~0.5 各堆一堆，中间和 0.9 以上全空。
void _fillArmOuter(PixelBuffer b, String part, ui.Color color,
    {required int sel,
    required int shape,
    required bool ramp,
    String style = 'auto',
    bool bare = false}) {
  final f = _faces(part);
  final sr = ramp ? ShadeRamp(color) : null;
  final front = sr?.forLight(FaceLight.front) ?? color;
  final back = sr?.forLight(FaceLight.back) ?? PixelBuffer.darken(color, 0.90);
  final side = sr?.forLight(FaceLight.side) ?? PixelBuffer.darken(color, 0.94);
  // 袖口行**必须按各自的块算**：左臂外层块起点是 (48,48)，照右臂的 hem 写
  // 会落到 y=43 这种臂外坐标上（实测：左臂永远 0、而且污染了别处）。
  final hem = bare ? f.sideY + (f.h * 2 ~/ 3) - 1 : f.sideY + f.h - 1;

  void cuffRows(int rows, {int? atY}) {
    for (var i = 0; i < rows; i++) {
      final y = (atY ?? hem) - i;
      b.fill(f.frontX, y, f.w, 1, front);
      b.fill(f.backX, y, f.w, 1, back);
      b.fill(f.x, y, f.d, 1, side);
      b.fill(f.leftX, y, f.d, 1, side);
    }
  }

  if (style == 'short') {
    if (sel < 38) return;
    cuffRows(1);
    return;
  }
  if (sel < 38) return; // 38 对应约 31% 的皮肤（哈希在这批名字上偏聚，实测 31 只有 12% 空）

  if (shape < 55) {
    // 最常见的一档：一道袖口（四列占一行 = 0.083，正是真人逐面中位数）。
    cuffRows(1);
  } else if (shape < 75) {
    // 正面/背面两行、两侧一行：读作「卷起的袖口」。
    b.fill(f.frontX, hem - 1, f.w, 2, front);
    b.fill(f.backX, hem - 1, f.w, 2, back);
    b.fill(f.x, hem, f.d, 1, side);
    b.fill(f.leftX, hem, f.d, 1, side);
  } else if (bare) {
    // 短袖（露肤配额）：内层下 1/3 是肤色，只能在 hem 处收一道袖口，
    // 不能往上铺半袖——那会在裸小臂上多套一截袖子。
    cuffRows(1);
  } else if (shape < 90) {
    // 半袖：真人 0.2~0.6 这段合计 21%，我们原来只有「一行」和「整只」两档，
    // 直方图中间整段是空的。按 shape 再分两档，落到 0.33（4 行）和 0.58（7 行），
    // 正好补上 0.3~0.4 与 0.5~0.6 两个空箱。
    final rows = shape < 84 ? 4 : 7;
    b.fill(f.frontX, hem - rows + 1, f.w, rows, front);
    b.fill(f.backX, hem - rows + 1, f.w, rows, back);
    b.fill(f.x, hem - rows + 1, f.d, rows, side);
    b.fill(f.leftX, hem - rows + 1, f.d, rows, side);
  } else {
    // 整只袖筒：接住真人那 6% 的长袖（0.9~1.0）。四面铺满，明暗与纹理
    // 交给后面的 `_softenVertical` / `_rampVertical` / 打光 / 噪声去加，
    // 这里只负责面积——4px 面靠色阶区分，不靠镂空。
    b.fill(f.frontX, f.sideY, f.w, f.h, front);
    b.fill(f.backX, f.sideY, f.w, f.h, back);
    b.fill(f.x, f.sideY, f.d, f.h, side);
    b.fill(f.leftX, f.sideY, f.d, f.h, side);
  }
}

/// 躯干外层：竖条（背带/衣襟）+ 少数整件，而且有 31% 干脆不画。
///
/// 依据（587 张真人，躯干外层 4 面逐行密度，见 `_body_rows.py`）：
/// - 真人**逐行密度是平的**：正面 12 行全在 0.19~0.26，侧面 0.13~0.16；
///   如果是「领口一行 + 下摆两行」，这里会看到两端高、中间塌，实际没有。
///   平的行剖面只有一个解释——**竖着贯到底的条**（背带、衣襟、侧缝）。
///   正面 0.22 ≈ 8 列里占 2 列，侧面 0.15 ≈ 4 列里占 0.6 列，正好对得上
///   「两条背带 + 一条侧缝」。
/// - 31% 完全没有躯干外层；有的那批里 7.5% 是整件（0.9~1.0）。
/// - 我们旧版画的是「领口 1 行 + 下摆 2 行」横条：逐行剖面 0.51/0.10…/0.35，
///   两端尖中间塌，与真人的平剖面正好相反，覆盖率均值也因此偏低
///   （有外层时 0.162 vs 真人 0.266）。

int _fillBodyOuter(PixelBuffer b, ui.Color color,
    {required int sel, required int shape, required bool ramp}) {
  if (sel < 24) return 0; // 哈希实测：24 才对应真人 31% 的无外层率
  final f = _faces('body');
  final sr = ramp ? ShadeRamp(color) : null;
  final front = sr?.forLight(FaceLight.front) ?? color;
  final back = sr?.forLight(FaceLight.back) ?? PixelBuffer.darken(color, 0.90);
  final side = sr?.forLight(FaceLight.side) ?? PixelBuffer.darken(color, 0.94);
  final y0 = f.sideY;
  final hh = f.h;
  // 两条背带：避开正面正中（x+4 是 8 列的中缝），落在 +2 / +5。
  final colA = f.frontX + 2;
  final colB = f.frontX + 5;

  void straps({bool wide = true, bool sides = true}) {
    b.fill(colA, y0, 1, hh, front);
    b.fill(colB, y0, 1, hh, front);
    b.fill(f.backX + 2, y0, 1, hh, back);
    if (wide) b.fill(f.backX + 5, y0, 1, hh, back);
    if (sides) {
      b.fill(f.x + 1, y0, 1, hh, side);
      b.fill(f.leftX + 2, y0, 1, hh, side);
    }
  }

  if (shape < 44) {
    // 单条衣襟（正面一列，背面一列）：正面 0.125，接近真人「只有一条」那半。
    b.fill(colA, y0, 1, hh, front);
    b.fill(f.backX + 2, y0, 1, hh, back);
    return 1;
  } else if (shape < 64) {
    // 两条背带 + 两条背线（正面 0.25、背面 0.25），两侧留空——真人侧面的
    // 出现率只有 41%，说明有一批是「只盖前面」的围裙/马甲。
    straps(sides: false);
    return 1;
  } else if (shape < 84) {
    // 三条衣襟 + 两条背线 + 两侧侧缝：正面 0.375、背面 0.25、侧面 0.25。
    // **不加领口/下摆横条**——真人逐行剖面是平的，一加横条就在第 0 行和第
    // 10~11 行戳出两个尖峰，剖面立刻从「一块布」变回「两道线」。
    b.fill(colA, y0, 1, hh, front);
    b.fill(colB, y0, 1, hh, front);
    b.fill(f.frontX + 1, y0, 1, hh, front);
    b.fill(f.backX + 2, y0, 1, hh, back);
    b.fill(f.backX + 5, y0, 1, hh, back);
    b.fill(f.x + 1, y0, 1, hh, side);
    b.fill(f.leftX + 2, y0, 1, hh, side);
    return 2;
  } else if (shape < 90) {
    // 只盖正面一整面、背面留空（0.25）：真人 0.2~0.3 那一档（9.7%）就是这批
    // 「只穿前面」的围裙/马甲。早先这里写成正背都铺（0.5），实测在 0.5~0.6
    // 那一档堆了 10%，而真人只有 1.9%——偏重，收回一面。
    b.fill(f.frontX, y0, f.w, hh, front);
    return 2;
  }
  // 整件（真人 7.5%）：四面铺满，层次交给后面的柔边/坡/打光。
  // 门槛 90 是倒推的：整件档占全局 8% 才落回真人的 7.5%。
  b.fill(f.frontX, y0, f.w, hh, front);
  b.fill(f.backX, y0, f.w, hh, back);
  b.fill(f.x, y0, f.d, hh, side);
  b.fill(f.leftX, y0, f.d, hh, side);
  return 3;
}

/// 画一件外层衣物。
///
/// 历史包袱先讲清楚：最早的版本是 `fillAll` 纯色，外层被涂成一块死板色块，
/// 远景完全看不出「这是一件套在身上的衣服」，只是身体换了颜色。后来加了两阶
/// 明暗（侧面压暗 / 下摆压暗）和 ramp 模式，观感好转但仍有根本问题：
///
/// **外层壳是六面全填的**，而外层壳比内层大 0.5 格。全填时外层把内层完全
/// 包住，那 0.5 格的空隙被填死了——于是「衣服」和「身体」在视觉上粘成一块，
/// 层次感消失。这就是内置皮肤显得「平」的第一主因。
///
/// [RecipeOuter.garmentStyle] 提供四种画法：
///
/// - `panel`（**新默认**）：实心衣面 + 肩线 1 行抬亮 + 下摆 2 行压暗。
///   抓取主流皮肤实测确认：它们的躯干外层是实心面料而非空心框，内层细节
///   直接画在 overlay 上。这是「像一件衣服」而不是「像描边」的关键。
/// - `full`：六面全填，但没有肩线/下摆的三段式，读作一块均匀色板。
/// - `outline`：**只画面边缘一圈**，中间留透明。适合内层已经有胸记/花纹、
///   需要透出来的角色；大面积使用会让躯干变成「口字框」。
/// - `open`：正面大幅留空（只留领口 / 下摆 / 两侧竖条），做出敞怀外套。
/// - `sleeve`：只画袖筒的两端与外侧，中间留空——专门给袖子/裤腿用，
///   因为 4×12 的手臂太窄，`outline` 的环宽会占满整面等于没镂空。
///
/// 另外 [RecipeOuter.hemCut] 控制下摆形状（锯齿 / 开衩 / 斜摆），
/// [RecipeOuter.trimOutline] 控制是否描一圈深色轮廓边，
/// [RecipeOuter.outer.rampSteps] 控制色阶数量（旧版固定 5 阶）。
void _fillGarment(
  PixelBuffer b,
  String part,
  ui.Color color, {
  bool ramp = false,
  double noise = 0,
  String style = 'full',
  String hemCut = 'none',
  bool trimOutline = true,
  int rampSteps = 5,
  double recess = 1.0,
  bool edgeLight = false,
  bool hollowNarrow = false,
}) {
  final f = _faces(part);

  // 色阶：rampSteps 控制阶数（1..6），旧配方默认 5。
  final ShadeRamp shade = _garmentRamp(color, rampSteps, ramp);

  // 短袖/短裤的可见高度。描边、反光、下摆都必须跟着截断，
  // 否则会在下半段空白处画出一圈悬空的边，看起来像浮空的护栏。
  final effH = style == 'short' ? (f.h * 2 ~/ 3).clamp(2, f.h) : f.h;

  // 每面画一层。facing 决定基础明度，gradient 只在够宽的面上开启，
  // 因为 4 像素宽的手臂面做渐变会碎成花斑。
  //
  // 纵向不再走线性 sculpt，改成「分区明暗」：肩部抬亮、腰线压一档、
  // 下摆两行再压一档，其余行保持基础明度。依据是外层试过的两条路
  // 都不行 —— 连续插值（forLight→atLight）把黑外套提成灰、暗像素
  // 30.2%→28.6%（真人 42%）；sculpt 0.40→0.55 出横向暗带像贴胶带。
  // 量化体系下要的是「结构边界」而不是「平滑过渡」，手绘皮肤也是这么画的。
  double bandOffset(int row, int h) {
    if (h < 5) return 0;
    // 躯干顶行是领口，不是肩沿：真人皮肤在领口一律压到接近黑（脖子
    // 与衣服的交界），提亮会读成"白领子"。四肢顶行才是肩沿受光。
    final isBody = part == 'body';
    if (row == 0) return isBody ? -0.12 : 0.07;
    if (row == 1) return isBody ? -0.03 : 0.035;
    final waist = (h * 0.58).round().clamp(2, h - 3);
    if (row == waist) return -0.07;
    if (row >= h - 2) return -0.12;
    return 0;
  }

  void paintFace(int x, int y, int w, int h, double facing) {
    if (ramp) {
      for (var row = 0; row < h; row++) {
        fillShaded(b, x, y + row, w, 1, shade,
            facing + bandOffset(row, h) * recess,
            gradient: w >= 6, gradientAmount: 0.26, sculpt: 0);
      }
    } else {
      b.fill(x, y, w, h, shade.forLight(facing));
    }
  }

  // ---------------------------------------------------------------
  // 各面的绘制区域，由 garmentStyle 决定
  // ---------------------------------------------------------------

  // 中间挖空的「环」：只留边缘 thickness 像素。
  // 用 _applyOutlineRing 而不是直接算矩形，是因为边缘要按面朝向分别着色，
  // 否则环的左右两竖条会和上下两横条一样亮，看起来像贴纸。
  //
  // **面太窄就不挖**：手臂/腿只有 4 像素、躯干侧面也只有 4 像素，环宽 1
  // 挖完只剩中间 2 列。而外层壳比内层大 0.25~0.5 格，那 2 列是悬空在
  // 身体外的，渲染出来就是一根根竖条 —— 整件外套看起来像护栏/脚手架。
  // 4 像素宽的面直接铺满，靠色阶和接缝阴影做层次。
  void paintRingFace(int x, int y, int w, int h, double facing, int thickness) {
    if (ramp) {
      for (var row = 0; row < h; row++) {
        fillShaded(b, x, y + row, w, 1, shade,
            facing + bandOffset(row, h) * recess,
            gradient: w >= 6, gradientAmount: 0.26, sculpt: 0);
      }
    } else {
      b.fill(x, y, w, h, shade.forLight(facing));
    }
    // 太窄（4px 四肢）：默认不挖洞、铺满，避免「护栏式镂空」。
    // 但配方显式指定 armStyle/legStyle 时 hollowNarrow=true，此时把
    // 中间一列挖空——4px 面挖 1 列后左右各留 1 列，正好读成「袖筒/裤管」，
    // 这是显式造型相对 auto 的唯一可见差别，否则 4px 上所有造型长得一样。
    if (w < 6) {
      if (hollowNarrow && w >= 3 && h > 4) {
        _clearRect(b, x + w ~/ 2, y + 1, 1, h - 2);
      }
      return;
    }
    // 挖掉中间，只留 thickness 宽的边
    if (w > thickness * 2 && h > thickness * 2) {
      _clearRect(b, x + thickness, y + thickness,
          w - thickness * 2, h - thickness * 2);
    }
  }

  // 正面：三种风格给不同的镂空方案
  void paintFront() {
    final x = f.frontX, y = f.sideY, w = f.w;
    // 短袖/短裤：只画上面 2/3，下段整段留空露出小臂/小腿。
    // 4px 窄面上挖洞会变成护栏，所以「短」用整段截断而不是镂空。
    final h = style == 'short' ? (f.h * 2 ~/ 3).clamp(2, f.h) : f.h;
    switch (style) {
      case 'outline':
        // 环宽 1：正面只留最外一圈，中间整块透出内层胸口/衣料
        paintRingFace(x, y, w, h, FaceLight.front, 1);
        break;
      case 'open':
        // 4 像素宽的正面（手臂/腿）做不了开襟，只会变成两根竖条。
        if (w < 6) {
          paintFace(x, y, w, h, FaceLight.front);
          break;
        }
        // 开襟外套：领口 2 行 + 下摆 2 行 + 左右各 2 列门襟，中间 4 列镂空。
        //
        // 以前门襟只有 1 列、领口只有 1 行，8×12 的胸口剩下一个 6×9 的大洞，
        // 外套只剩一圈细框 —— 渲染出来是「护栏」而不是「敞怀的外套」。
        // 加厚到 2 列后才有布料的面积感，中间 4 列仍然透出内层。
        paintFace(x, y, w, 2, FaceLight.front);          // 领口
        paintFace(x, y + h - 2, w, 2, FaceLight.front);   // 下摆
        paintFace(x, y, 2, h, FaceLight.front);           // 左襟
        paintFace(x + w - 2, y, 2, h, FaceLight.front);   // 右襟
        break;
      case 'sleeve':
        // 袖筒：肩线 + 袖口 + 两侧；同样，窄面直接铺满。
        if (w < 6) {
          paintFace(x, y, w, h, FaceLight.front);
          break;
        }
        paintFace(x, y, w, 1, FaceLight.front);
        paintFace(x, y + h - 2, w, 2, FaceLight.front);
        paintFace(x, y, 1, h, FaceLight.front);
        paintFace(x + w - 1, y, 1, h, FaceLight.front);
        break;
      case 'panel':
        // 实心衣面（新默认）。与 full 的差别只在「布料的三段式」：
        // 肩部 1 行抬亮、下摆 2 行压暗，中间交给 ramp 渐变。full 是均匀一块，
        // panel 读作「有领口、有垂坠的一件衣服」。
        paintFace(x, y, w, h, FaceLight.front);
        if (ramp && h >= 6 && w >= 3) {
          b.fill(x, y, w, 1, shade.penultimate);
          if (h >= 8) {
            b.fill(x, y + h - 2, w, 2, PixelBuffer.darken(color, 0.72));
          }
        }
        break;
      default: // full
        paintFace(x, y, w, h, FaceLight.front);
    }
  }

  // 背面：比正面收一档。outline/open 风格下背面也镂空，
  // 让「外套」看起来是件有里外的衣物，而不是一块板。
  void paintBack() {
    final x = f.backX, y = f.sideY, w = f.w;
    final h = style == 'short' ? (f.h * 2 ~/ 3).clamp(2, f.h) : f.h;
    if (style == 'outline' || style == 'open' || style == 'sleeve') {
      paintRingFace(x, y, w, h, FaceLight.back, style == 'sleeve' ? 2 : 1);
      // 背面镂空后补一条脊线，避免背面空洞得没有结构
      paintFace(x + w ~/ 2 - (w >= 4 ? 1 : 0), y, w >= 4 ? 1 : w, h,
          FaceLight.back);
    } else {
      paintFace(x, y, w, h, FaceLight.back);
    }
  }

  // 侧面：以前这里「always 整面填」，理由是「挖空会破坏剪影」——
  // 这个判断是错的，而且它正是外层填充率压不下去的主因（实测问题款外层
  // 填充 81~87%，和 96% 的内层几乎一样满，等于没镂空）。
  //
  // 实际上侧面镂空恰恰是**想要的**效果：外层壳比内层大 0.5 格，侧视时透过
  // 镂空能看见内层，这在视觉上读作「袖子笼在手臂外面」，而不是「手臂刷了
  // 一层漆」。剪影由顶面和正面的外缘保证，不会散。
  //
  // 侧面只有 d 像素宽（躯干 4、四肢 4），环宽取 1 才留得下 2×10 的镂空。
  void paintSide(int x, int y, int w, int h) {
    final hh = style == 'short' ? (h * 2 ~/ 3).clamp(2, h) : h;
    if (style == 'full' || style == 'panel' || style == 'short') {
      paintFace(x, y, w, hh, FaceLight.side);
    } else {
      paintRingFace(x, y, w, hh, FaceLight.side, 1);
    }
  }

  // 顶面：整面填。从上往下看时它是肩膀/头顶的轮廓，镂空会让头顶露出
  // 内层头发，看起来像帽子破了个洞。这是唯一「必须实心」的面。
  void paintTop() => paintFace(f.topX, f.y, f.w, f.d, FaceLight.top);

  // 底面：从下往上看几乎看不到，但如果是实心，仰视视角（3D 预览可以拖到
  // 下方）会看到一块突兀的实心板。镂空后反而能让内层透出来，更自然。
  void paintBottom() {
    if (style == 'full' || style == 'panel') {
      paintFace(f.topX + f.w, f.y, f.w, f.d, FaceLight.bottom);
    } else {
      paintRingFace(f.topX + f.w, f.y, f.w, f.d, FaceLight.bottom, 1);
    }
  }

  paintFront();
  paintBack();
  paintSide(f.x, f.sideY, f.d, f.h);
  paintSide(f.leftX, f.sideY, f.d, f.h);
  paintTop();
  paintBottom();

  // ---------------------------------------------------------------
  // 下摆造型：在正面/背面的最下几行做镂空或错位
  // ---------------------------------------------------------------
  if (hemCut != 'none' && style != 'short') {
    _applyHemCut(b, f, hemCut, style);
  }

  // ---------------------------------------------------------------
  // 轮廓描边：内层与外层的交界处压一道暗边
  //
  // 这是「看起来是独立一层」的关键错觉。人眼把深色分界线读作两个物体的
  // 边界，所以哪怕几何上只是一个盒套着另一个盒，描边后也会被理解成
  // 「一件衣服罩在身上」。
  // ---------------------------------------------------------------
  if (trimOutline) {
    // 0.55 偏「深灰」，真人皮肤的层间界线更接近纯黑（压到 0.35~0.45）。
    final edge = PixelBuffer.darken(color, 0.45);
    _outlineOuterFace(b, f.frontX, f.sideY, f.w, effH, edge);
    _outlineOuterFace(b, f.backX, f.sideY, f.w, effH, edge);
  }

  // 边缘反光：沿实际轮廓**内侧**补一道比本体亮一档的 1px 线。
  //
  // 顺序很关键——必须在 trimOutline 之后。深色描边已经把最外一圈压暗，
  // 反光落在它的内侧，两条线合在一起才是「布边翻起来受光」的样子；
  // 反过来先画反光再描边，反光会被深色边整条吃掉。
  //
  // 取 **次亮阶 `penultimate`** 而不是最亮阶：反光只需比本体亮一档。
  // 早先用 `forLight(FaceLight.top)` 会顶到最亮阶，亮色外层料（毛皮、白钢甲）
  // 直接推到纯白被裁掉，形成一条死白硬边——远看像描了个白框，比没有更廉价。
  // 实拍对比里次亮阶的「翻边受光」质感明显更收敛，也保住了材质本身的明暗层次。
  if (edgeLight && ramp) {
    final glow = shade.penultimate;
    _innerRimLight(b, f.frontX, f.sideY, f.w, effH, glow);
    _innerRimLight(b, f.backX, f.sideY, f.w, effH, glow);
    _innerRimLight(b, f.x, f.sideY, f.d, effH, glow);
    _innerRimLight(b, f.leftX, f.sideY, f.d, effH, glow);
  }
}

/// 实心衣面（`panel`）：以**内层同一面的配色分区**为布料底色，再在其上做体积。
///
/// 为什么不复用 [_fillGarment]：它只有单一色相，8×12 的躯干整面铺满后必然把
/// 内层的配色分区抹平。抓取 60 个主流皮肤实测——它们的躯干外层是实心面料，
/// 但 **overlay 色数中位 37**，而我们只有一个自动派生色（实测色数 2~9）。
/// 差的就是「分区」这一层信息，而分区信息全部存在于内层。
///
/// 上一版把继承写在 [_fillGarment] **之后**，肩线、下摆、描边、反光被整面
/// 继承覆写，panel 退化成「内层压暗复制」（实测 overlay/base 亮度比稳定在
/// 0.80~0.90，没有任何梯度）。这一版把顺序反过来：**先继承作底，再叠体积**，
/// 于是同时具备分区与体积，overlay 色数随之上升。
void _fillPanelFromInner(
  PixelBuffer b,
  String part,
  RecipeOuter o, {
  required bool ramp,
}) {
  final f = _faces(part);
  final bf = _baseFaces(part);

  // 布料底色：保留内层 86% 亮度。能读出「这是另一层」，又不至于像深色外套
  // 那样把配色分区吞掉。
  const baseKeep = 0.86;

  /// 逐格把内层同一面的像素搬到外层。
  ///
  /// [faceKeep] 是按面朝向的额外压暗（侧/背/顶比正面暗）；[rowShade] 是按行
  /// 的明暗梯度，用来画肩线与下摆。**只继承不透明的格**：内层该处是空的，
  /// 外层也保持透明，不至于凭空长出一块没有来源的布。
  void copyFace(
    int bx,
    int by,
    int ox,
    int oy,
    int w,
    int h, {
    double faceKeep = 1.0,
    double Function(int row)? rowShade,
  }) {
    for (var j = 0; j < h; j++) {
      final rk = rowShade == null ? 1.0 : rowShade(j);
      for (var i = 0; i < w; i++) {
        final c = b.get(bx + i, by + j);
        if (c == null) continue;
        if (((c.toARGB32() >> 24) & 0xFF) == 0) continue;
        final k = (baseKeep * faceKeep * rk).clamp(0.0, 2.0);
        b.set(ox + i, oy + j, PixelBuffer.scale(c, k));
      }
    }
  }

  // 顶部 1 行抬亮 = 肩线受光；下摆 2 行压暗 = 垂坠阴影。
  // 这两道梯度就是「一件衣服」与「一块色板」的全部区别。
  //
  // 系数要克制：肩线曾经给到 1.20，浅色料（白衬衫、浅灰皮甲）会被推到
  // 208~237 亮度，3D 里读成一条刺眼的死白亮边——和早先 edgeLight 用最亮阶
  // 踩的是同一个坑。1.12 乘上 0.86 的底色系数后约为内层的 0.96，比本体略暗，
  // 只在 ramp 里显得「受光」，不会过曝。下摆 0.76 也避免压成纯黑缺口。
  double frontShade(int row) {
    if (row == 0) return 1.12;
    if (row >= f.h - 2) return 0.76;
    return 1.0;
  }

  final shade = ramp ? frontShade : null;

  copyFace(bf.frontX, bf.sideY, f.frontX, f.sideY, f.w, f.h,
      rowShade: shade);
  copyFace(bf.backX, bf.sideY, f.backX, f.sideY, f.w, f.h,
      faceKeep: 0.96, rowShade: shade);
  // 外层壳比内层宽 0.5 格，侧视是背光面，再压一档。
  copyFace(bf.x, bf.sideY, f.x, f.sideY, f.d, f.h, faceKeep: 0.92);
  copyFace(bf.leftX, bf.sideY, f.leftX, f.sideY, f.d, f.h, faceKeep: 0.92);
  // 顶面是肩膀，继承它才有「衣领压在肩上」的层次；底面几乎看不到，压最暗。
  copyFace(bf.topX, bf.y, f.topX, f.y, f.w, f.d, faceKeep: 0.88);
  copyFace(bf.topX + f.w, bf.y, f.topX + f.w, f.y, f.w, f.d, faceKeep: 0.80);

  if (o.hemCut != 'none') {
    _applyHemCut(b, f, o.hemCut, 'panel');
  }

  // 轮廓描边：深色分界线是「这件衣服独立成层」的核心错觉。继承色本身没有
  // 边界信息，必须补。取该面继承后的一个像素作锚，压暗 45%。
  if (o.trimOutline) {
    final anchor =
        b.get(f.frontX, f.sideY + 1) ?? b.get(f.frontX, f.sideY);
    final edge = PixelBuffer.darken(anchor ?? const ui.Color(0xFF303030), 0.55);
    _outlineOuterFace(b, f.frontX, f.sideY, f.w, f.h, edge);
    _outlineOuterFace(b, f.backX, f.sideY, f.w, f.h, edge);
  }

  // 这里**不做边缘反光**。panel 已经有四层明暗信息：继承色自带的 base
  // ramp 明暗、肩线提亮、下摆压暗、描边。再叠一圈 1px 提亮就是三重叠加——
  // 实测浅色角色（神社巫女的白衣）肩线会被推到 255 纯白，3D 里是一条刺眼的
  // 死白亮边。反光留给 outline/open/sleeve 这些只有单色填充的造型用。
}

/// 外层「用外层色、借内层结构」的填充（参考图模式专用）。
///
/// 与 [_fillPanelFromInner] 的区别只有一个，但很关键：
/// - panel 是**继承内层的颜色**（再压暗 14%）——文字路线里外层与内层本来就是
///   同色系，继承不会串色；
/// - 参考图路线里外层色是图上看来的（红外套 / 银内衬），颜色**必须听配方的**，
///   所以这里只继承内层的**明暗结构**：把内层每个像素相对该面平均亮度的比值，
///   映射成外层色的乘数。内层上的口袋、挎带、胸口分界、褶皱，在外层上就变成
///   同色系的布纹与接缝。
///
/// 为什么非有这一步：lockOuter 打开后外层不再被配额删掉，但 `garmentStyle`
/// 常常是 `full` —— 整面平涂，一件红外套渲染出来就是一块红板子，身上所有
/// 结构全没了。实测奥特曼那张：红外套把胸口的分界、腰带位置一起吃掉，
/// 3D 里读作「穿了一件红背心」。
void _fillOuterTintFromInner(
  PixelBuffer b,
  String part,
  ui.Color color,
  RecipeOuter o, {
  required bool ramp,
}) {
  final f = _faces(part);
  final bf = _baseFaces(part);

  /// 该面内层像素的平均亮度。用它当「本色」，比值才不会因为整面偏亮/偏暗
  /// 而系统性偏色。
  double faceMean(int bx, int by, int w, int h) {
    var sum = 0.0;
    var n = 0;
    for (var j = 0; j < h; j++) {
      for (var i = 0; i < w; i++) {
        final c = b.get(bx + i, by + j);
        if (c == null) continue;
        if (((c.toARGB32() >> 24) & 0xFF) == 0) continue;
        sum += _lumOf(c);
        n++;
      }
    }
    return n == 0 ? 0.5 : sum / n;
  }

  void tintFace(
    int bx,
    int by,
    int ox,
    int oy,
    int w,
    int h, {
    double faceKeep = 1.0,
    double Function(int row)? rowShade,
  }) {
    final mean = faceMean(bx, by, w, h);
    for (var j = 0; j < h; j++) {
      final rk = rowShade == null ? 1.0 : rowShade(j);
      for (var i = 0; i < w; i++) {
        final c = b.get(bx + i, by + j);
        if (c == null) continue;
        if (((c.toARGB32() >> 24) & 0xFF) == 0) continue;
        final ratio = mean <= 0.001 ? 1.0 : _lumOf(c) / mean;
        // 相对明度 0.6~1.5 → 乘数约 0.75~1.17。留出纹理，但不至于把
        // 一件外套画成迷彩：这一档是看着 8 个角色调出来的。
        final m = (0.86 + (ratio - 1.0) * 0.55) * faceKeep * rk;
        b.set(ox + i, oy + j, PixelBuffer.scale(color, m.clamp(0.58, 1.16)));
      }
    }
  }

  // 肩线抬亮、下摆压暗：与 panel 同一套梯度，保证「是件衣服」这个读法一致。
  double frontShade(int row) {
    if (row == 0) return 1.06;
    if (row >= f.h - 2) return 0.82;
    return 1.0;
  }

  final shade = ramp ? frontShade : null;
  tintFace(bf.frontX, bf.sideY, f.frontX, f.sideY, f.w, f.h, rowShade: shade);
  tintFace(bf.backX, bf.sideY, f.backX, f.sideY, f.w, f.h,
      faceKeep: 0.95, rowShade: shade);
  tintFace(bf.x, bf.sideY, f.x, f.sideY, f.d, f.h, faceKeep: 0.90);
  tintFace(bf.leftX, bf.sideY, f.leftX, f.sideY, f.d, f.h, faceKeep: 0.90);
  tintFace(bf.topX, bf.y, f.topX, f.y, f.w, f.d, faceKeep: 0.92);
  tintFace(bf.topX + f.w, bf.y, f.topX + f.w, f.y, f.w, f.d, faceKeep: 0.86);

  if (o.hemCut != 'none') {
    _applyHemCut(b, f, o.hemCut, 'panel');
  }
  if (o.trimOutline) {
    final anchor = b.get(f.frontX, f.sideY + 1) ?? b.get(f.frontX, f.sideY);
    final edge = PixelBuffer.darken(anchor ?? color, 0.55);
    _outlineOuterFace(b, f.frontX, f.sideY, f.w, f.h, edge);
    _outlineOuterFace(b, f.backX, f.sideY, f.w, f.h, edge);
  }
}

/// 给外层衣物的某个面描一圈轮廓。
///
/// 只描**该面内已有不透明像素的最外圈**，不描整面矩形——因为 outline/open
/// 风格下中间是透明的，描矩形边会画出「透明的边框」这种诡异的东西。
/// 该像素是否「画上去了」（不透明）。越界一律当作没画。
///
/// 外层壳的形状是靠 `_clearRect` 挖出来的（兜帽开口、头盔眼窗、开襟镂空），
/// 所以「有没有像素」就是「这个位置属不属于这件衣服」。透明像素必须能被
/// 明确识别出来，否则描边会沿 UV 矩形走而不是沿衣服轮廓走 —— 那正是帽子
/// 看起来像「框了个方盒子」的原因之一。
bool _opaque(PixelBuffer b, int x, int y) {
  final c = b.get(x, y);
  if (c == null) return false;
  return ((c.toARGB32() >> 24) & 0xFF) != 0;
}

void _outlineOuterFace(
    PixelBuffer b, int x, int y, int w, int h, ui.Color edge) {
  for (var row = 0; row < h; row++) {
    for (var col = 0; col < w; col++) {
      final px = x + col, py = y + row;
      if (!_opaque(b, px, py)) continue;
      // 只要四邻里有一个没画（透明或越界），就说明自己在轮廓上
      final isEdge = !_opaque(b, px - 1, py) ||
          !_opaque(b, px + 1, py) ||
          !_opaque(b, px, py - 1) ||
          !_opaque(b, px, py + 1);
      if (isEdge) b.set(px, py, edge);
    }
  }
}

/// 在面的**轮廓内侧**补一道 1px 提亮线（边缘反光）。
///
/// 判据和 [_outlineOuterFace] 必须**互补且独立于已写入的颜色**：
/// 一个像素自己不在轮廓上，但四邻有人在轮廓上，它就是「贴边的那一圈内层」。
/// 这样深色描边在外、亮色反光在内，一圈对一圈，不重不漏。
///
/// **不能靠颜色反推轮廓**：描边已经先把最外一圈改成深色了，如果这里再去
/// 判断「邻格是不是深色边」，只要反光色恰好等于描边色就整个塌掉；而有些
/// 深色料（余烬工匠的 #2E1B0C 皮革）提一档后正好等于描边色 —— 第一版
/// 就是踩了这个坑，反光在深色角色上完全不出。
void _innerRimLight(
    PixelBuffer b, int x, int y, int w, int h, ui.Color glow) {
  // 先算出「谁在轮廓上」，再统一写。不能边判断边写：新写入的亮色会让下一格
  // 判错，反光会一圈一圈往里蔓延，最后整块面都亮一遍。
  final ww = w + 2, hh = h + 2;
  final outline = List<bool>.filled(ww * hh, false);
  bool op(int col, int row) => _opaque(b, x + col, y + row);
  for (var row = 0; row < h; row++) {
    for (var col = 0; col < w; col++) {
      if (!op(col, row)) continue;
      if (!op(col - 1, row) ||
          !op(col + 1, row) ||
          !op(col, row - 1) ||
          !op(col, row + 1)) {
        outline[(row + 1) * ww + (col + 1)] = true;
      }
    }
  }
  bool isOutline(int col, int row) {
    final cx = col + 1, cy = row + 1;
    if (cx < 0 || cy < 0 || cx >= ww || cy >= hh) return false;
    return outline[cy * ww + cx];
  }

  final targets = <int>[];
  for (var row = 0; row < h; row++) {
    for (var col = 0; col < w; col++) {
      if (!op(col, row)) continue;
      if (isOutline(col, row)) continue; // 自己已经是描边，跳过
      final touches = isOutline(col - 1, row) ||
          isOutline(col + 1, row) ||
          isOutline(col, row - 1) ||
          isOutline(col, row + 1);
      if (touches) targets.add((row << 8) | col);
    }
  }
  for (final t in targets) {
    b.set(x + (t & 0xFF), y + (t >> 8), glow);
  }
}

/// 按 [hemCut] 调整下摆形状。
///
/// 只在已经有不透明像素的地方做「删除」，不新增像素——这样无论前面用的是
/// full 还是 outline 风格，镂空结果都不会越界。
void _applyHemCut(
    PixelBuffer b, _OuterFaces f, String hemCut, String style) {
  final faces = <List<int>>[
    [f.frontX, f.sideY, f.w, f.h],
    [f.backX, f.sideY, f.w, f.h],
  ];

  for (final rect in faces) {
    final x = rect[0], y = rect[1], w = rect[2], h = rect[3];
    switch (hemCut) {
      case 'ragged':
        // 锯齿下摆：最下 2 行每隔一列挖掉一格，形成破布感。
        // 用 _clearRect(x,y,1,1) 而不是 b.set(...,null)：PixelBuffer.set
        // 要求非空 Color，镂空必须写全零（等价于 _clearRect 的实现）。
        for (var row = h - 2; row < h; row++) {
          for (var col = 0; col < w; col++) {
            if ((col + row) % 2 == 0) _clearRect(b, x + col, y + row, 1, 1);
          }
        }
        break;
      case 'split':
        // 后开衩：背面正中挖一条竖缝，从下摆往上 4 行
        final cx = f.backX + f.w ~/ 2;
        for (var row = f.h - 4; row < f.h; row++) {
          _clearRect(b, cx, f.sideY + row, 1, 1);
        }
        break;
      case 'asym':
        // 斜下摆：从左到右逐渐多挖一行
        for (var col = 0; col < w; col++) {
          final cut = (col / w * 2).floor();
          for (var k = 0; k < cut; k++) {
            _clearRect(b, x + col, y + h - 1 - k, 1, 1);
          }
        }
        break;
    }
  }
}

/// 构造外层衣物的色阶。
///
/// [steps] 是阶数（1..6）。旧版固定 5 阶已写死在 ShadeRamp 默认值里，
/// 这里显式传入展开的系数，让 6 阶时也能拿到「高光」那一档。
///
/// flat 模式（非 ramp）只需要 2 阶：本色 + 压暗一档，用于侧面对比。
/// 外层色阶倍率（实验开关，默认 1 = 生产行为）。
///
/// 背景：Sobel 统计显示自研皮肤相邻像素灰度差中位 0.39~0.50，真人 0.19，
/// 差 2~2.6 倍。色相族/彩色占比换题材后已经压进真人区间了，剩下的唯一差距
/// 就是「一档跳得太猛」。这个开关把外层 levels 线性插值加密，步长按倍率
/// 摊薄，用来验证「档数不够」到底是不是梯度过硬的原因。
///
/// 只作用于 [_garmentRamp]（外层衣物），内层皮肤、头发、帽子都不动。
int _rampStepMultiplier = 1;

/// 设置外层色阶倍率（仅测试工具调用，生产保持 1）。
void setRampStepMultiplier(int m) => _rampStepMultiplier = m.clamp(1, 3);

/// 面内连续渐变开关（实验旋钮，默认 false = 生产行为）。
///
/// 打开后躯干/手臂/腿的横向取色改走 [ShadeRamp.atLight]（相邻阶线性混合），
/// 不再 `round()` 到整数档。六个面的朝向光系数、部件分区、贴图条款全都不变，
/// 只让「同一面里的 8 列」之间有真正的明暗过渡。
///
/// 依据：Sobel 统计显示自研相邻像素灰度差中位 0.39~0.50、真人 0.19；而把
/// 外层档数 5→9 之后梯度纹丝不动（0.0897→0.0897），说明瓶颈是量化本身，
/// 不是档位数量。
///
/// 已开为生产默认：面内相邻阶线性插值后，>24 硬梯度 22.0%→20.6%、暗像素
/// 29.6%→30.2%（真人均更暗）、平均亮度 91.1→90.0，方向与真人一致；对躯干
/// 内层暴露多的角色（Bike Mechanic / Caldera Watcher 一类）观感提亮明显，
/// 全身覆盖外层的角色几乎无变化，属于低风险净收益。
bool _columnGradient = true;

/// 设置面内连续渐变（仅测试工具调用，生产保持 false）。
void setColumnGradient(bool on) => _columnGradient = on;

/// 面内取色的统一入口：开 [setColumnGradient] 时连续插值，否则量化到档。
ui.Color _shadeAt(ShadeRamp ramp, double l) =>
    _columnGradient ? ramp.atLight(l) : ramp.forLight(l);

/// 把色阶系数列表线性插值加密：[m]=2 时 n 档变 2n-1 档，相邻步长减半。
List<double> _densifyLevels(List<double> lv, int m) {
  if (m <= 1 || lv.length < 2) return lv;
  final out = <double>[];
  for (var i = 0; i < lv.length - 1; i++) {
    final a = lv[i], b = lv[i + 1];
    for (var k = 0; k < m; k++) {
      out.add(a + (b - a) * (k / m));
    }
  }
  out.add(lv.last);
  return out;
}

/// 外层色阶的统一入口：按当前倍率加密后再交给 [ShadeRamp]。
ShadeRamp _mkGarmentRamp(ui.Color base, List<double> levels,
        {bool multiplyUp = false}) =>
    ShadeRamp(base,
        levels: _densifyLevels(levels, _rampStepMultiplier),
        multiplyUp: multiplyUp);

ShadeRamp _garmentRamp(ui.Color base, int steps, bool ramp) {
  if (!ramp) {
    return ShadeRamp(base, levels: const [0.82, 1.00]);
  }
  // 深色布料的上端要收窄，理由同 [_headGearRamp]：默认最亮阶是「朝白 62%」，
  // #5A3A1E 这种深皮革走完是 #C0AAA0 的灰，而顶面（肩膀、帽顶）在俯视角里
  // 占的可见面积很大 —— 深色外套的肩膀会变成一块浅灰板，非常出戏。
  if (_lumOf(base) < 0.28) {
    return _mkGarmentRamp(base, const [0.52, 0.72, 0.86, 1.00, 1.34],
        multiplyUp: true);
  }
  switch (steps.clamp(1, 6)) {
    case 1:
      return _mkGarmentRamp(base, const [1.00]);
    case 2:
      return _mkGarmentRamp(base, const [0.55, 1.00]);
    case 3:
      return _mkGarmentRamp(base, const [0.58, 1.00, 1.48]);
    case 4:
      return _mkGarmentRamp(base, const [0.52, 0.72, 1.10, 1.45]);
    case 6:
      // 六阶：暗部再下探一档，亮部再加一档高光。
      return _mkGarmentRamp(
          base, const [0.46, 0.58, 0.76, 1.00, 1.30, 1.62]);
    default: // 5
      return _mkGarmentRamp(base, const [0.46, 0.70, 1.00, 1.32, 1.62]);
  }
}

/// 内层皮肤（躯干 / 手臂 / 腿）专用色阶。
///
/// **为什么需要它（实测依据，2026-12-10）**：
/// 这三处原本都用 `ShadeRamp(base)` 的默认 5 阶，而默认第 3 阶是 `1.32`，
/// 即「朝白色混合 32%」。`lighten` 是**加性**的 `c + (255-c)*0.32`，
/// 于是相对倍数 = `(0.68L + 81.6) / L ≈ 0.68 + 81.6/L` —— **L 越低倍数越爆炸**：
///
/// | 声明色 | L | 默认倍数 | 本函数倍数 |
/// |---|---|---|---|
/// | `#1A1A22` | 26.6 | 8.66x | 1.69x |
/// | `#3A3230` | 51.6 | 2.27x | 1.00x |
/// | `#2F6B45` | 91.5 | 1.57x | 1.57x |
///
/// 136 个真实内层基色的整组分布也从「中位 1.41x、p90 2.37x、max 8.66x」
/// 收敛到「中位 1.00x、p90 1.00x」。`#3A3230 → #888686` 那种「深棕黑洗成中性灰」
/// 正是 8.66x 分支的结果。
///
/// **为什么不是简单换成 `multiplyUp: true`**：那样全组倍数会被压平到 1.31x，
/// 正好重犯源码里记过的教训——「整组皮肤对比度全偏高、失去个体差异」。
/// 这里改成按主色明度**平滑**收紧上端系数：越暗收得越紧，亮色原样保留，
/// 中间过渡连续，不引入新的分档跳变。
///
/// 注意：只收紧**上端**。下端压暗系数（0.46/0.70）不动，暗部层次不受影响。
///
/// **色阶阶数跟随 `rampSteps`（2026-12-10）**：旧版 `levels` 写死 5 阶，
/// 完全无视配方声明的 `rampSteps`。后果是 `rampSteps=6` 的配方外层走 6 阶
/// （`_garmentRamp` 的 `[0.46,0.58,0.76,1.00,1.30,1.62]`）、内层仍 5 阶，
/// 内外层阶数不一致 → 相邻区块的明度跳变对不齐，内层看起来比外层「平」。
/// 现在按阶梯取下端/中段，再统套 `capLighten`。
///
/// `setLegacyInnerRamp` / `setInnerRampUsesSteps` 是给对照工具用的 A/B 开关，
/// 生产路径恒为新逻辑。
var _legacyInnerRamp = false;

/// 设置内层色阶 A/B 开关（仅测试工具使用，生产不要调用）。
void setLegacyInnerRamp(bool legacy) => _legacyInnerRamp = legacy;

/// 内层色阶是否感知 `rampSteps`（仅测试工具使用）。
/// `false` = 旧的写死 5 阶行为，用于对照量化。
var _innerRampUsesSteps = true;

/// 设置内层色阶是否感知 `rampSteps`（仅测试工具使用，生产不要调用）。
void setInnerRampUsesSteps(bool uses) => _innerRampUsesSteps = uses;

ShadeRamp _innerSkinRamp(ui.Color base, [int rampSteps = 5]) {
  if (_legacyInnerRamp) return ShadeRamp(base);
  // 主色明度越高，「允许朝白走的比例」越大：
  // L=1.00（纯白）时上限 0.55，L=0.10 时上限 0.20。二次曲线让深色段收得更快。
  final lum = _lumOf(base).clamp(0.0, 1.0);
  final capLighten = 0.20 + 0.35 * lum * lum;
  final levels = _innerRampUsesSteps
      ? _innerLevelsForSteps(rampSteps, lum)
      : const [0.46, 0.70, 1.00, 1.32, 1.62];
  final out = <double>[];
  for (final lv in levels) {
    if (lv <= 1.0) {
      out.add(lv);
    } else {
      // 把「朝白比例」夹到上限。系数语义是 `1 + 朝白比例`，所以上限直接加 1。
      final want = (lv - 1.0);
      out.add(1.0 + (want < capLighten ? want : capLighten));
    }
  }
  return ShadeRamp(base, levels: out);
}

/// 内层色阶**阶数注入**（仅量化工具使用，生产恒为 null）。
///
/// 为什么要这个口子：[_innerLevelsForSteps] 对 1~5 阶一律返回固定的 5 阶色阶
/// （那是有实测依据的决策，别改）。于是「配方写 rampSteps=1」根本测不出内层
/// 降阶的效果——上一轮把 100 张的 rampSteps 改成 1，内层密度纹丝不动
/// （0.917→0.913），被误读成「内层密度与色阶无关」，其实是开关没接上。
///
/// 接上之后才能把内层 0.887 这块拆开：色阶占多少、噪声占多少、其余占多少。
/// 只用于 `tools/render_builtin_recipes.dart` 的扫参，默认 null 表示不干预。
int? _innerRampStepsOverride;

/// 设置内层色阶阶数注入（仅测试工具使用，生产不要调用）。
void setInnerRampStepsOverride(int? steps) => _innerRampStepsOverride = steps;

/// 内层「分列明暗偏移」的缩放（仅量化工具使用，生产恒为 1.0）。
///
/// 内层躯干正面是按列分区的圆柱受光：最外两列压 0.18、次外两列压 0.06/0.10，
/// 于是 8 列里有 4 列和前后的明度不同 —— 每个面内部自己就带 3~4 条竖边。
/// 这是"立体感"的来源，也是内层边缘密度结构底线的最大嫌疑。
///
/// 缩放到 0 就是"平面色块"（真人的常见做法），放大到 1 是现状。
/// 只用来量化这一项占多少，不参与生产。
double _innerSideBias = 1.0;

/// 设置内层分列明暗偏移的缩放（仅测试工具使用，生产不要调用）。
void setInnerSideBias(double s) => _innerSideBias = s;

/// 把内层分列偏移按当前缩放写回（0 = 平面，1 = 现状）。
double _bias(double v) => v * _innerSideBias;

/// 按阶数展开一组系数，语义与 [_garmentRamp] 的分档表一致。
List<double> _innerLevelsFor(int steps) => switch (steps) {
      1 => const [1.00],
      2 => const [0.55, 1.00],
      3 => const [0.58, 1.00, 1.48],
      4 => const [0.52, 0.72, 1.10, 1.45],
      6 => const [0.46, 0.58, 0.76, 1.00, 1.30, 1.62],
      _ => const [0.46, 0.70, 1.00, 1.32, 1.62],
    };

/// 内层色阶按阶数展开。
///
/// ## 不是「照抄 [_garmentRamp] 的分档」
///
/// 一开始的想法是让内层跟着 `rampSteps` 走 1..6 阶，与 `_garmentRamp` 完全对齐。
/// **实测否决了「一刀切」（2026-12-10，196 个配方）**：
///
/// | rampSteps | 配方数 | 内层层次 | 外层层次 | 改善/退化 |
/// |---|---|---|---|---|
/// | 4 | 57 | 0.2703→0.2868 (+1.6pp) | 0.2430→0.2541 | ↑29/↓19/=9 |
/// | 5 | 88 | 不变 | 不变 | =88 |
/// | 6 | 51 | 0.2673→0.2728 (+0.5pp) | 0.2921→0.2895 | ↑23/↓20/=8 |
///
/// 4 阶那栏看着漂亮，但**是假的**。真正的原因在 `forLight`：
/// 它把明度线性映射到 `0..n-1` 的档号，而内层扫过的明度范围很窄——
///
/// | 部位 | 明度范围 | 5 阶覆盖 | 4 阶覆盖 | 6 阶覆盖 |
/// |---|---|---|---|---|
/// | 躯干正面 | ≈0.36~0.92 | 3 档 | 3 档 | 4 档 |
/// | 肢体(4px) | `facing±0.10` | 2 档 | 2 档 | 2 档 |
///
/// 也就是说 4 阶**并没有多出任何一档**，`↑29/↓19` 全部来自档位边界挪动
/// —— 这是纯噪音，不是层次增加。6 阶才是真把躯干从 3 档推到 4 档，
/// 但它的 ↑23/↓20 又接近抛硬币（改善与退化几乎相抵）。
///
/// ## 历史策略（已被下面 2026-12-12 的 2 阶结论取代，保留作记录）
///
/// 旧策略是「只对 6 阶生效，其余一律维持 5 阶」：6 阶躯干多一档、
/// 并把最亮阶从 1.62 收到 1.52 抵消 panel 的亮阶叠加；1~5 阶维持 5 阶。
/// 那套是按「层次」优化的，没有考虑边缘密度；现在按密度归因改成固定 2 阶。
///
/// 内层色阶默认阶数（2026-12-12 由 5 改为 2）。
///
/// 依据是内层边缘密度的逐项归因（100 张，`tools/edge_density_layers.py` 同口径）：
/// 内层 0.887，真人 583 张是 0.642，而内层密度里**色阶是唯一可调的大头**
/// （1 阶 0.800 / 2 阶 0.850 / 3 阶 0.880 / 4 阶 0.873 / 5 阶 0.887）。
///
/// 为什么落在 2 而不是 1：1 阶内层会塌成一张纯色纸（已用 3 列对照确认）。
/// 为什么不是 3 或 4：非单调（3 阶比 4 阶还密），是 `forLight` 档位边界挪动
/// 产生的噪音，不可用作旋钮。
///
/// 2 阶的连带效果（同批实测）：合起来 0.809→0.788、亮度 126.4→121.6、
/// 暗像素 18.7%→20.8%，三项都朝真人（0.626 / 104.4 / 42.0%）方向走。
const int kSkinInnerRampSteps = 2;

List<double> _innerLevelsForSteps(int steps, double lum) {
  if (_innerRampStepsOverride != null) {
    return _innerLevelsFor(_innerRampStepsOverride!);
  }
  // 内层阶数不再跟随配方的 `rampSteps`：那是外层"这件衣服有多少明暗"的
  // 语义，内层跟着走只会把密度推高，而且 3/4/6 阶都测不出单调收益。
  return _innerLevelsFor(kSkinInnerRampSteps);
}

/// 头部配件（帽子 / 头发）专用色阶。
///
/// 为什么不直接用 [_garmentRamp]：5 阶默认色阶的最亮阶是「朝白色走 62%」。
/// 对 #2E1B0C 这种深棕皮革，走完是 #AFA8A3 —— 一块灰白；而帽子的顶面在
/// 45° 视角下占了整颗头近三分之一的可见面积，于是帽子看起来像扣了个白铁皮盖。
///
/// 暗色主色把上端收到 lighten 0.34（#6E5546），既保留了「上面受光」的
/// 结构，又不至于把色相洗掉。亮色主色仍走原来的色阶：白色系会自动转入
/// 「只压暗」分支，不会往更白的方向溢出。
ShadeRamp _headGearRamp(ui.Color base, int steps) {
  if (_lumOf(base) < 0.22) {
    return ShadeRamp(base,
        levels: const [0.52, 0.72, 0.86, 1.00, 1.34], multiplyUp: true);
  }
  return _garmentRamp(base, steps, true);
}

/// 外层「默认全开」时，`auto` 部位的取色来源。
///
/// 规则是「跟内层同材质」，这样自动补出来的壳与身体同色系，只靠明暗和轮廓
/// 分隔，不会凭空给角色加一身没描述过的颜色：
/// - 帽子 `auto` → 头发：palette.hair → 眉毛色 → 头部主色压暗。
/// - 夹克 / 袖 / 裤 `auto` → 对应部位的内层主色（body.base / arms.base /
///   legs.base），再交给 `_fillGarment` 走色阶 + 描边做厚度。
///
/// 取不到色时返回 null，该部位就不画（例如配方连内层主色都没有的脏数据）。
ui.Color? _autoHairColor(SkinRecipe r) {
  final hair = r.color('hair');
  if (hair != null) return hair;
  final brow = r.color(r.head.brow);
  if (brow != null) return brow;
  final headBase = r.color(r.head.base);
  if (headBase != null) return PixelBuffer.darken(headBase, 0.42);
  return null;
}

/// 外层 `auto` 衣物色的派生：把内层色按明度错开一档，让外层与内层分开。
///
/// 旧版直接取内层同色，导致外层只是内层上面一层「同色描边」，特征读不出来。
/// 但绝不能换成新色相——那会给「一身墨绿」的角色凭空添一身红。这里只在
/// **同一色相**上调明度：亮内层压暗一档（像罩了件深色外衣），暗内层提亮
/// 一档（避免外层糊成一团黑）。色相、饱和度都不动，只是明度错开，
/// 于是 outline 镂空透出的内层与外圈之间出现清晰但不刺眼的明度接缝。
/// 自动外层色的取法：围绕内层色做同色相、错开明度的派生。
///
/// 只改明度、不注入新色相——单色角色（全身一个颜色的盔甲、紧身衣）
/// 如果被凭空加上红/金/蓝，比同色系更难解释。
///
/// 试过改成「优先取调色板里的强调色」（外部 85% 的外层与内层不同色），
/// 但在自动配方体系里结果是每个角色躯干糊成一块 accent 色，比同色派生更差。
/// 外部之所以能换色，是人工给 overlay 配了完整配色，不是随手挑一个强调色。
ui.Color _deriveAutoGarment(ui.Color inner) {
  return _lumOf(inner) >= 0.5
      ? PixelBuffer.scale(inner, 0.82)
      : PixelBuffer.scale(inner, 1.22);
}









