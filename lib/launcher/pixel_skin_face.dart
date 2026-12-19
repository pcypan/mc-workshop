part of 'pixel_skin_painter.dart';

/// 下巴底块（row 14–15，x0..x0+7）。
///
/// 这是面部最大的一块「死色」——原实现无条件 `fill(8,14,8,2)`，16 个像素
/// 一块纯色，占整张脸的 25%。这里在不引入任何新颜色的前提下（仍用 jaw
/// 同一个色），只改变**形状**，让脸的下沿有结构。
///
/// `plain` 必须与历史行为逐像素等价（整块 8×2 填满），否则 208 份旧配方全变。
/// 其余三种造型都只做「减法」——把该是底色的地方留空，不再额外上色，
/// 所以 `colorLimit` 一个色都不会多出来。
void _fillJaw(PixelBuffer b, int x0, String style, ui.Color jaw) {
  switch (style) {
    case 'round':
      // 圆下颌：两角切掉，中段收窄。读作少年感 / 女性角色。
      //   row14  x+1..x+6  （两侧各空 1）
      //   row15  x+2..x+5  （两侧各空 2）
      b.fill(x0 + 1, 14, 6, 1, jaw);
      b.fill(x0 + 2, 15, 4, 1, jaw);
      return;
    case 'jawline':
      // 方下颌 + 下颌线：row14 铺满，row15 只留中间，形成一道"折角"。
      // 读作硬汉 / 机甲 / 重甲角色。注意 row15 两边留空是为了让轮廓收进去，
      // 而不是漏出底色——底色由下层内层像素提供，视觉上就是"脸收窄了"。
      b.fill(x0, 14, 8, 1, jaw);
      b.fill(x0 + 2, 15, 4, 1, jaw);
      return;
    case 'chin':
      // 尖下巴：row14 两侧各空 1，row15 只留最中间 2px。
      // 读作精灵 / 妖精 / 锐利反派。
      b.fill(x0 + 1, 14, 6, 1, jaw);
      b.fill(x0 + 3, 15, 2, 1, jaw);
      return;
    default:
      // plain：历史行为，整块铺满。
      b.fill(x0, 14, 8, 2, jaw);
  }
}

/// B 组：眼部轮廓形状。**必须在 `_drawFaceDetails` 之后调用**。
///
/// 顺序原因见 `_drawEyes` 里 detailed 分支末尾的注释：眉毛在 row 10 重画，
/// 会把这里在 row 10 的覆盖像素吃掉。放到眉毛之后再画，half / round / sharp
/// 才真正可见。
///
/// 只对 `detailed` / `lidded` 生效。这两个是「有行结构」的眼型，还有上眼睑、
/// 下眼睑的位置可动；其余眼型（narrow / dot / upturn / visor）本身只有 1–2
/// 行，再叠轮廓会把眼睛糊成一块。
/// 紧凑五官脸：把正面 y10–14 整套重排成真人比例。
///
/// 依据是 544 张真人皮肤的正面取图——五官只占中部 4 行，眼睛 1 行高、
/// 2 格宽（鼻侧眼白 + 外侧虹膜），嘴 2 格宽，下巴留 2 行做转折。
/// 旧的程序化脸是「眼 2 行 + 嘴一整行」，格子一样多，但排得太散，
/// 8×8 下就读成吉祥物。
///
/// 参数 [base] 必须是**脸区实际落地色**（ramp 模式下的 `headRamp` 一阶），
/// 不是配方里的 base：两者差一档，清空后会在脸中间留一块亮方框。
void _drawCompactFace(PixelBuffer b, ui.Color base, ui.Color eye,
    {ui.Color Function(int y)? faceAt}) {
  ui.Color at(int y) => faceAt?.call(y) ?? base;
  // 清空五官区（x9–14, y10–14），重新分配行。
  for (var y = 10; y <= 14; y++) {
    b.fill(9, y, 6, 1, at(y));
  }
  // 眉：每边只 1 格。真人 544 张的脸部行剖面里，眉那一行只有 1.9 格是
  // 「明显区别于肤色」的，我们原来一边 2 格一画就是 4 格，读成两道粗眉。
  // 反差从 0.62 收到 0.74：真人脸的局部对比很轻，眉是一道「淡影」而不是
  // 两道黑线；压太深，脸就整块变成「白底上几个黑点」，也就没有肤色过渡了。
  final brow = PixelBuffer.darken(at(10), 0.74);
  b.set(9, 10, brow);
  b.set(14, 10, brow);
  // 眼：只有 1 行。鼻侧一格眼白、外侧一格虹膜，朝向才明确。
  // 眼白用肤色的亮一档（0.30），不用瞳孔色：瞳孔常是金/浅蓝，提亮后
  // 在深肤色脸上会变成两根竖直白条；肤色提亮则始终只比皮肤亮一档，
  // 8×8 下刚好读得出「眼窝」，又不抢瞳孔。
  final white = PixelBuffer.lighten(at(11), 0.30);
  final iris = PixelBuffer.darken(eye, 0.25);
  b.set(10, 11, white);
  b.set(9, 11, iris);
  b.set(13, 11, white);
  b.set(14, 11, iris);
  // 鼻影：中间 2 格压一档，把左右眼连成一张脸，而不是两只孤立的眼。
  final nose = PixelBuffer.darken(at(12), 0.92);
  b.set(11, 12, nose);
  b.set(12, 12, nose);
  // 嘴：2 格宽，居中。真人里「一条短横」比「横贯整行」常见得多。
  // 用脸色的暗版而不是角色主色 trim：主色常是红/金，压深就变成红唇。
  final mouth = PixelBuffer.darken(at(13), 0.64);
  b.set(11, 13, mouth);
  b.set(12, 13, mouth);
}

void _applyEyeShape(PixelBuffer b, SkinRecipe r, ui.Color eyeColor,
    ui.Color? eyeL, ui.Color? eyeR) {
  final shape = r.head.eyeShape;
  // 内收档的眼只有 1px，轮廓变体（双眼皮/拉宽/半闭…）都是按 2px 写的，
  // 硬套会溢到鼻梁上，这里直接跳过：小眼就保持干净的单像素。
  if (_eyeGapShift(r.head.eyeGap) < 0) return;
  if (shape == 'auto') return;
  if (r.head.eyeStyle == 'lidded') {
    _applyLiddedEyeShape(b, shape, r, eyeColor, eyeL, eyeR);
    return;
  }
  if (r.head.eyeStyle != 'detailed') return;

  final hetero = eyeL != null && eyeR != null && eyeL != eyeR;
  ui.Color eyeFor(bool canvasLeft) {
    final c = canvasLeft ? eyeR : eyeL;
    return (c == null || _lumOf(c) == 0) ? eyeColor : c;
  }

  for (final ex0 in [1, 5]) {
    final x0 = _eyeAnchorX(ex0, r.head.eyeGap);
    final ec = hetero ? eyeFor(ex0 == 1) : eyeColor;
    final lum = _lumOf(ec);

    // **不要直接 `PixelBuffer.darken(ec, k)`**：那个函数是按通道乘以 k，
    // 而 `_drawEyes` 里的睫毛/下眼睑是经 `shade()` 按**明度**换算出来的。
    // 两者口径不同，裸乘出来的色往往比原像素更亮，覆盖上去等于没变——
    // eye round 变体就是因此被判「零像素变化」。这里统一按明度算。
    ui.Color shadeTo(double toL) {
      final t = (toL < 0.10 ? 0.10 : toL);
      return t < lum
          ? PixelBuffer.darken(ec, (t / (lum <= 0 ? 1 : lum)).clamp(0.30, 1.0))
          : PixelBuffer.lighten(ec, ((t - lum) / (1 - lum)).clamp(0.0, 1.0));
    }

    switch (shape) {
      case 'almond':
        // 双眼皮：在 row 9（睫毛上方一格）补一道折线。row 9 是 faceAccent
        // 的地盘，但那只占 x9–10 与 x13–14，与眼睛列完全重合——两者同时存在时
        // 眼型优先（它描述的是眼睛本身，比颧骨高光更必须准确）。
        b.fill(x0, 9, _eyeWidthFor(2, r.head.eyeGap), 1, shadeTo(lum * 0.60));
        break;
      case 'wide':
        // 竖向拉宽：row 13 下眼睑整行提亮成眼白，再把 row 11 内格提亮，
        // 眼睛上下各撑开一格，读作"眼睛很大"的少年/少女脸。
        b.fill(x0, 13, 2, 1, PixelBuffer.lighten(ec, 0.30));
        b.set(x0 + (ex0 == 1 ? 0 : 1), 11, PixelBuffer.lighten(ec, 0.18));
        break;
      case 'half':
        // 半闭眼：row 10 的睫毛盖掉一半，内格提亮成"眼皮"。
        // 读作半睁 / 慵懒 / 冷漠，比直接删掉睫毛更有语义。
        b.set(x0, 10, shadeTo(lum * 0.42));
        b.set(x0 + 1, 10, PixelBuffer.lighten(ec, 0.22));
        break;
      case 'sharp':
        // 锐角眼：上眼睑内低外高，形成一道上扬的斜线。读作凶悍 / 狐狸眼。
        //
        // 早期版本只在 row 13 压 1 像素——实测正面脸变化 0，等于没做。
        // 原因是那一格本来就被下眼睑占着，颜色几乎一样。现在改成动 row 10
        // 的睫毛线：外眼角那格压深、内眼角那格提亮成脸底色，斜线的落差才读得出来。
        b.set(x0 + (ex0 == 1 ? 0 : 1), 10, shadeTo(lum * 0.45));
        b.set(x0 + (ex0 == 1 ? 1 : 0), 10, PixelBuffer.lighten(ec, 0.40));
        // 下眼睑外角再压一档，强化斜向收势。
        b.set(x0 + (ex0 == 1 ? 1 : 0), 13, shadeTo(lum * 0.62));
        break;
      case 'round':
        // 圆眼：上下四角都收圆，中段保持虹膜色，读作"圆滚滚"的少年眼。
        // 压深基准必须低于原睫毛（lum*0.55）与下眼睑（lum*0.86），才看得出变化。
        b.set(x0, 10, shadeTo(lum * 0.38));
        b.set(x0 + 1, 10, shadeTo(lum * 0.38));
        b.set(x0, 13, shadeTo(lum * 0.66));
        b.set(x0 + 1, 13, shadeTo(lum * 0.66));
        break;
      default:
        break;
    }
  }
}

/// `lidded` 眼型上的轮廓变体。
///
/// lidded 是「一行虹膜 + 外眼角一格眼睑 + 内眼角一格压深」的三像素结构，
/// 比 detailed 少整整一行下眼睑。所以这里不能照搬 detailed 的坐标，而是
/// **在那一行的上下各借一格**（row top-1 是眉下/眼睑，row top+1 是脸颊），
/// 靠一格的高低差把轮廓读出来。
///
/// 为什么值得做：`lidded` 占实测配方的 52%，是最大的群体；此前它一条
/// eyeShape 都吃不到，等于四分之三的脸共用同一个眼。
void _applyLiddedEyeShape(PixelBuffer b, String shape, SkinRecipe r,
    ui.Color eyeColor, ui.Color? eyeL, ui.Color? eyeR) {
  final v = _eyeVariantOf(_eyeSeed(r));
  final hetero = eyeL != null && eyeR != null && eyeL != eyeR;

  for (final ex0 in [1, 5]) {
    final narrowed = _eyeGapShift(r.head.eyeGap) < 0;
    final x0 = _eyeAnchorX(ex0, r.head.eyeGap);
    final c = hetero ? (ex0 == 1 ? eyeR : eyeL) : null;
    final ec = (c == null || _lumOf(c) == 0) ? eyeColor : c;
    final lum = _lumOf(ec);
    // 与 detailed 段同一口径：按明度换算，不裸乘通道。
    ui.Color shadeTo(double toL) {
      final t = (toL < 0.10 ? 0.10 : toL);
      return t < lum
          ? PixelBuffer.darken(ec, (t / (lum <= 0 ? 1 : lum)).clamp(0.30, 1.0))
          : PixelBuffer.lighten(ec, ((t - lum) / (1 - lum)).clamp(0.0, 1.0));
    }

    final top = 11 + v.dropRow;
    final innerCol = narrowed ? x0 : (ex0 == 1 ? x0 + 1 : x0);
    final outerCol = narrowed ? x0 : (ex0 == 1 ? x0 : x0 + 1);

    switch (shape) {
      case 'almond':
        // 双眼皮折线：把 row top-1 补成「外亮内暗」的两格，读作一道眼皮褶。
        // 外眼角那一格原本就有 +0.14 的提亮，这里只补内眼角。
        b.set(innerCol, top - 1, shadeTo(lum * 0.62));
        break;
      case 'wide':
        // 下眼睑补一格亮：眼睛从 1 行撑到 2 行，读作「眼大」的少年感。
        // 用内眼角列，避开 `outerDrop` 已经占掉的外眼角下一格。
        b.set(innerCol, top + 1, PixelBuffer.lighten(ec, 0.22));
        break;
      case 'half':
        // 半闭：把原本提亮的上眼睑压深，眼睛只剩一条线，读作懒散 / 冷漠。
        b.set(outerCol, top - 1, shadeTo(lum * 0.42));
        break;
      case 'sharp':
        // 锐角：外眼角那格压深、内眼角提亮，一道内高外低的斜线。
        b.set(outerCol, top, shadeTo(lum * 0.45));
        b.set(innerCol, top, PixelBuffer.lighten(ec, 0.20));
        break;
      case 'round':
        // 圆眼：上下一共补三格亮，把单行虹膜围成一个方块。
        b.set(innerCol, top - 1, PixelBuffer.lighten(ec, 0.16));
        b.set(innerCol, top + 1, PixelBuffer.lighten(ec, 0.16));
        b.set(outerCol, top + 1, PixelBuffer.lighten(ec, 0.16));
        break;
      default:
        break;
    }
  }
}

/// 眉毛实际用色。眉毛压在第 10 行、紧贴第 11–12 行的眼睛，两者明度一旦接近，
/// 脸就变成「一条三行深色横带」，眼睛的语义彻底丢失（远看像戴墨镜/没五官）。
///
/// ramp 配方按「实际画上去的眼睛色」(eyeColor，已被自适应推过一档) 判断，
/// 差值不足 0.14 就迭代推向「比眼睛更暗」；眼睛本身已极暗（无压深空间）时
/// 反过来提亮眉毛。flat 配方保持历史像素输出不变，直接返回原色。
ui.Color? _browColorFor(SkinRecipe r, ui.Color eyeColor) {
  final base = r.color(r.head.brow);
  if (base == null) return null;
  if (r.shading != 'ramp') return base;

  final eyeL = _lumOf(eyeColor);
  final pushDark = eyeL > 0.12;
  var cur = base;
  for (var i = 0; i < 8; i++) {
    if ((_lumOf(cur) - eyeL).abs() >= 0.14) break;
    cur = pushDark
        ? PixelBuffer.darken(cur, 0.62)
        : PixelBuffer.lighten(cur, 0.55);
  }
  return cur;
}

/// 眉毛的「个体差异」参数。
///
/// 为什么要做：`Output/brow_profile.py` 量了 117 张有眉的真人皮肤，最宽一行的
/// 像素数分布是 6px 52%、4px 12%、2px 14%、1px 7%——真人一半以上的眉毛一直
/// 铺到脸侧边。而我们的 30 张里 96% 是 4px（每条 2px），因为坐标写死在
/// col1-2 / col5-6。眉毛比眼睛更宽、更靠边，是「所有脸都长一样」里最容易被
/// 眼睛盖过去的那一层。
///
/// 档（browStyle）决定大类，seed 决定这一张的具体宽度和行数。
class _BrowVariant {
  const _BrowVariant(this.wide, this.doubleRow);
  /// 6px（一直铺到脸侧边）vs 4px
  final bool wide;
  /// 两行浓眉
  final bool doubleRow;
}

_BrowVariant _browVariantOf(String style) {
  switch (style) {
    case 'wide':
      return const _BrowVariant(true, false);
    case 'thick':
      return const _BrowVariant(false, true);
    default:
      return const _BrowVariant(false, false);
  }
}

/// 面部细节：眉 (row 10) / 眼 (row 11–12) / 腮红 (row 12) / 鼻 (row 13) /
/// 胡须 (row 14–15) / 伤疤 (col 9–10) / 嘴 (row 14–15)。
///
/// 正面脸只有 8×8 = 64 像素，脸部的每一行都有固定语义，所以坐标不能交给
/// 模型，只能在这里写死。每个字段都是独立开关，值为 'none' 时一个像素都不写。
///
/// 眉毛刻意压在眼睛上沿那一行（第 10 行）而不是再往上一行：戴头发/兜帽的角色
/// 外层刘海会盖住第 8–9 行，眉毛放第 9 行等于永远看不见。放在第 10 行后画，
/// 正好盖掉眼睛的深色上轮廓，读作「浓眉压眼」，是像素皮肤里最省格子的画法。
void _drawFaceDetails(PixelBuffer b, SkinRecipe r, ui.Color light,
    ui.Color eyeColor) {
  final h = r.head;
  // 脸上的「标记色」（伤疤/胡须）必须与脸色拉开明度：它们原先直接取 accent /
  // accent2，遇到亮黄、亮紫时会变成一条横贯全脸的彩色贴纸（实测紫色横条、
  // 金色横条各出现一次），比不画还糟。
  final faceLum = _lumOf(r.rawColor(r.head.base) ?? light);

  // 眉毛：压在眼睛上沿，各 2px，中间留出鼻梁。
  //
  // 眉毛与被它压住的眼睛只差一行，两者明度一旦接近，脸就变成「一条三行深色
  // 横带」，眼睛的语义彻底丢失（远看像戴了墨镜/没有五官）。
  //
  // 修法：ramp 配方按「实际画上去的眼睛色」(eyeColor，已被 _drawHead 自适应
  // 推过一档) 判断，差值不足 0.14 就把眉毛往「比眼睛更暗」方向迭代压暗；
  // 眼睛本身已极暗（无压深空间）时反过来提亮眉毛。flat 配方保持历史输出不变。
  var browColor = _browColorFor(r, eyeColor);
  if (browColor != null) {
    // 眉毛形状只在 ramp 生效，flat 路径必须与历史逐像素一致。
    // 所有形状都只用**同一支 browColor**：8×8 的脸经不起再多一种颜色。
    final ramp = r.shading == 'ramp';
    final style = ramp ? h.browStyle : 'straight';
    final bv = _browVariantOf(style);
    final bc = browColor;
    // 有效列范围：wide 时一直铺到脸侧边（col0 / col7），否则只占 col1-2 / 5-6。
    // thin 时每边收成 1px（col1 / col6）。
    final thin = style == 'thin';
    final leftX = bv.wide ? 8 : 9;
    final leftW = thin ? 1 : (bv.wide ? 3 : 2);
    final rightX = thin ? 14 : 13;
    final rightW = thin ? 1 : (bv.wide ? 3 : 2);
    void leftBrow(int y) => b.fill(leftX, y, leftW, 1, bc);
    void rightBrow(int y) => b.fill(rightX, y, rightW, 1, bc);
    // 眉尾那一格：wide 时已经到脸边，不能再往外延，否则会溢出头部正面 UV。
    final tailL = bv.wide ? leftX : leftX - 1;
    final tailR = bv.wide ? rightX + rightW - 1 : rightX + rightW;

    switch (style) {
      case 'angry':
        // 内低外高：眉心压到第 10 行，眉尾抬到第 9 行 → 皱眉。
        leftBrow(10);
        rightBrow(10);
        b.set(tailL, 9, bc);
        b.set(tailR, 9, bc);
        break;
      case 'sad':
        // 内高外低：眉尾垂到第 10 行 → 八字眉。
        leftBrow(9);
        rightBrow(9);
        b.set(tailL, 10, bc);
        b.set(tailR, 10, bc);
        break;
      case 'arched':
        // 拱形：眉峰在眉身正中抬一格，读作文气 / 女性 / 贵族。
        leftBrow(10);
        rightBrow(10);
        b.set(leftX + leftW ~/ 2, 9, bc);
        b.set(rightX + rightW ~/ 2, 9, bc);
        break;
      default:
        // straight / wide / thin / thick。宽度和行数由 variant 决定，
        // 不再写死「两条 2px 横线」——那是 96% 的脸长得一样的主因。
        leftBrow(10);
        rightBrow(10);
        if (bv.doubleRow) {
          leftBrow(9);
          rightBrow(9);
        }
    }
  }

  // 腮红：两颊最外侧各 1px，压在眼睛下缘。
  final blush = r.color(h.blush);
  if (blush != null) {
    if (r.shading == 'ramp' && h.blushStyle == 'band') {
      // 横带：从两颊横向铺到鼻梁两侧，读作「血气上涌/害羞」。
      b.fill(8, 12, 3, 1, blush);
      b.fill(13, 12, 3, 1, blush);
    } else {
      b.set(8, 12, blush);
      b.set(15, 12, blush);
    }
  }

  // 鼻影：脸中轴下方 2px，位置略低于双眼。
  final nose = r.color(h.nose);
  if (nose != null) {
    final ns = r.shading == 'ramp' ? h.noseStyle : 'line';
    if (ns == 'dot') {
      b.set(11, 13, nose);
    } else if (ns == 'bridge') {
      // 鼻梁：一列竖影，比单个点更有立体感，且不占横向空间。
      b.fill(11, 12, 1, 2, nose);
    } else {
      b.fill(11, 13, 2, 1, nose);
    }
  }

  // 伤疤：位置由 scarStyle 决定（默认 cheekL 与历史完全一致）。
  final scar0 = r.color(h.scar);
  final scar = scar0 == null ? null : _markVsFace(scar0, faceLum, 0.16);
  if (scar != null) {
    switch (h.scarStyle) {
      case 'cheekR':
        b.set(13, 12, scar);
        b.set(14, 13, scar);
        b.set(13, 14, scar);
        break;
      case 'brow':
        // 斜过眉骨：从右眉外侧拉到左额，读作「老兵/久战」。
        b.set(13, 10, scar);
        b.set(12, 10, scar);
        b.set(11, 11, scar);
        b.set(10, 11, scar);
        break;
      case 'cross':
        // 交叉两道：横过鼻梁 + 一道竖痕。横的那道只给 3px（原先 6px 等于在
        // 脸上画一条横贯色带，8×8 里直接盖掉双颊）。
        b.fill(11, 12, 3, 1, scar);
        b.fill(12, 11, 1, 3, scar);
        break;
      default:
        b.set(10, 12, scar);
        b.set(9, 13, scar);
        b.set(10, 14, scar);
    }
  }

  // 胡须：下半张脸铺色（只占 2 行，留出第 13 行给鼻子），嘴稍后重画。
  // 宽度收窄到 6px（col 9–14），色彩同样要跟脸拉开明度——原先 8px 满宽 + 
  // 金色 accent 就是一条横贯下巴的亮带。
  final beard0 = r.color(h.beard);
  if (beard0 != null) {
    final bc = _markVsFace(beard0, faceLum, 0.14);
    if (r.shading == 'ramp') {
      // ramp 路径只铺 row 14 中段 4px：铺满两行 6px 会把下半张脸压成一整块
      // （实测读成「围嘴」或「胡子盖住了嘴」），8×8 里胡须只能是「暗示」。
      b.fill(10, 14, 4, 1, bc);
    } else {
      // flat 路径保持历史逐像素不变（skin_expression_test 锁着这个形状）。
      b.fill(9, 14, 6, 2, bc);
    }
  }

  // 嘴：最后画，任何样式都不会被下巴/胡须盖住。
  final mouth = r.color(h.mouth);
  if (mouth == null) return;
  final ramp = r.shading == 'ramp';

  // flat 路径必须与历史逐像素一致（skin_expression_test 锁着这个形状），
  // 所以位置/宽度变异只在 ramp 下生效。
  final base = ramp ? _mouthVariantOf(_eyeSeed(r)) : const _MouthVariant(14, 4, 0);
  // 嘴宽档：模型/配方可以显式把嘴调宽或调窄一档，仍夹在 2..6（真人实测
  // 区间）。flat 路径不吃这个档，老配方的 flat 成品逐像素不变。
  final mv = ramp
      ? _MouthVariant(
          base.topRow,
          (base.width + (h.mouthWidth * 1.5).round()).clamp(2, 6),
          base.dx)
      : base;
  final top = mv.topRow;
  final mw = mv.width;
  var mx = 10 + mv.dx;
  if (mx < 8) mx = 8;
  // 右端不能顶到 col15：那是下颌折角，画上去整条下巴读成一横带。
  if (mx + mw > 15) mx = 15 - mw;
  final midL = mx + 1;
  final midR = mx + mw - 2;
  final hasMid = mw >= 4 && midR >= midL;
  final hasBelow = top < 15;

  if (ramp) {
    // 牙齿色：palette.light 在真实配方里常是外套的金色/橙色，直接拿来当
    // 牙齿会画成「一口金牙」（A/B 里出现过）。8×8 上牙齿只有 1–2 个像素，
    // 只负责读成「亮」，所以从唇色往白提亮，不继承衣服的色相。
    final teeth = PixelBuffer.lighten(mouth, 0.85);
    if (h.mouthStyle == 'wide') {
      // 满宽嘴：真人 57% 的嘴最宽一行就是 6px。
      b.fill(mx, top, mw, 1, mouth);
      return;
    }
    if (h.mouthStyle == 'open') {
      // 张嘴：上唇一行，口腔压暗一行——两行才读得出「张开」。
      b.fill(mx, top, mw, 1, mouth);
      if (hasBelow) {
        b.fill(mx + (mw - 2) ~/ 2, top + 1, 2, 1,
            PixelBuffer.darken(mouth, 0.55));
      }
      return;
    }
    if (h.mouthStyle == 'smirk') {
      // 坏笑：只有一侧上扬——8×8 里最省的「表情」写法。
      b.fill(mx, top, mw - 1, 1, mouth);
      b.set(mx + mw - 1, top - 1, mouth);
      return;
    }
    if (h.mouthStyle == 'pout') {
      // 嘟嘴：窄而圆，两行各一格错位。真人里嘴唇收拢的形态，
      // 过去完全没有——所有角色都是横线，嘟嘴是最便宜的破同款手段。
      b.fill(mx + 1, top, 2, 1, mouth);
      if (hasBelow) b.set(mx + 2, top + 1, PixelBuffer.darken(mouth, 0.7));
      return;
    }
    if (h.mouthStyle == 'lips') {
      // 厚唇：上唇 + 唇缝，两行宽度差 2px，读作「有厚度的嘴唇」。
      b.fill(mx, top, mw, 1, mouth);
      if (hasBelow) {
        b.fill(mx + 1, top + 1, mw - 2, 1, PixelBuffer.darken(mouth, 0.66));
      }
      return;
    }
    if (h.mouthStyle == 'smile') {
      // 嘴角上扬：两角在上、中间落到下一行形成向下的弧。
      if (hasMid && hasBelow) {
        b.set(mx, top, mouth);
        b.set(mx + mw - 1, top, mouth);
        b.fill(midL, top + 1, midR - midL + 1, 1, mouth);
      } else {
        b.fill(mx, top, mw, 1, mouth);
      }
      return;
    }
    if (h.mouthStyle == 'grim') {
      // 紧咬牙关：一条直线 + 两端下压。
      b.fill(mx, top, mw, 1, mouth);
      if (hasBelow) {
        b.set(mx, top + 1, mouth);
        b.set(mx + mw - 1, top + 1, mouth);
      }
      return;
    }
    if (h.mouthStyle == 'grin') {
      // 露齿笑：上唇线 + 中间两颗亮牙。
      b.fill(mx, top, mw, 1, mouth);
      if (hasBelow) b.fill(mx + (mw - 2) ~/ 2, top + 1, 2, 1, teeth);
      return;
    }
    if (h.mouthStyle == 'fang') {
      // 咧嘴 + 单颗獠牙。
      b.fill(mx, top, mw, 1, mouth);
      if (hasBelow) b.set(mx + (mw - 2) ~/ 2, top + 1, teeth);
      return;
    }
    // line：平直一条，但位置和宽度跟着 variant 走。
    b.fill(mx, top, mw, 1, mouth);
    return;
  }

  // —— 以下为 flat 历史路径，坐标写死，逐像素不可改。——
  if (h.mouthStyle == 'smile') {
    // 嘴角上扬：两角在第 14 行，中间落到第 15 行形成向下的弧。
    b.set(10, 14, mouth);
    b.set(13, 14, mouth);
    b.set(11, 15, mouth);
    b.set(12, 15, mouth);
  } else if (h.mouthStyle == 'grim') {
    // 紧咬牙关：一条直线 + 两端下压。
    b.fill(10, 14, 4, 1, mouth);
    b.set(10, 15, mouth);
    b.set(13, 15, mouth);
  } else if (h.mouthStyle == 'grin') {
    // 露齿笑：上唇线 + 下排牙齿用亮色。
    b.fill(10, 14, 4, 1, mouth);
    b.fill(11, 15, 2, 1, light);
  } else if (h.mouthStyle == 'fang') {
    // 咧嘴 + 单颗獠牙。
    b.fill(10, 14, 4, 1, mouth);
    b.set(11, 15, light);
  } else {
    // line：平直一条。
    b.fill(10, 14, 4, 1, mouth);
  }
}

/// 嘴的「个体差异」参数，和 [_EyeVariant] / [_BrowVariant] 同一套思路。
///
/// 为什么要做：`Output/mouth_profile.py` 量了 201 张真人皮肤（偏红判定，
/// 124 张有效）：最宽一行 6px 占 57%、2px 13%、4px 9%、5px 8%、3px 7%、
/// 1px 6%。而我们 29 张自研里 79%（暗系）到 89%（红系）是同一个 6px。
/// 更糟的是坐标全写死 x10..13，等于所有角色的嘴是同一张嘴平移都没平移。
///
/// 真人嘴的分布不像眼睛那么散（宽 6px 仍然是多数），所以这里只给三个
/// 自由度：顶行、宽度、水平偏移——够把「同一张嘴」打散，又不至于把嘴
/// 画到下巴上。
class _MouthVariant {
  const _MouthVariant(this.topRow, this.width, this.dx);
  /// 嘴顶行（绝对行号）：14 是常态，15 让嘴更靠下颌。
  final int topRow;
  /// 嘴宽 2..6，按真人分布抽。
  final int width;
  /// 水平偏移 -1/0/1，多数居中。
  final int dx;
}

_MouthVariant _mouthVariantOf(int seed) {
  final h = seed == 0 ? 0 : (seed ~/ 31) & 0x7fffffff;
  final a = h % 100;
  final b = (h ~/ 100) % 100;
  final c = (h ~/ 10000) % 100;
  // 宽度按真人实测：6px 57%、2px 13%、4px 9%、5px 8%、3px 7%
  final width = a < 57
      ? 6
      : a < 70
          ? 2
          : a < 79
              ? 4
              : a < 87
                  ? 5
                  : 3;
  // 顶行：真人 90% 落在 row13，但我们的眼睛下睑占到 row13，
  // 直接搬过来会和眼睛连成一片。折中放在 14 / 15。
  final topRow = b < 85 ? 14 : 15;
  final dx = c < 62 ? 0 : (c < 81 ? -1 : 1);
  return _MouthVariant(topRow, width, dx);
}

/// 眼睛的「个体差异」参数。
///
/// 为什么必须做：把 201 张真人皮肤的头部正面叠成平均脸，结果是一片模糊；
/// 把 30 张自研皮肤叠起来，却是一个清晰的黑框。这不说明真人眼睛不清楚，
/// 说明**真人的眼睛位置和形状高度分散，我们的所有角色共用同一个模子**。
///
/// 实测（`Output/eye_shape_profile.py`）：
///   - 眼睛主行落在 head row2 的：真人 56%，自研 93%
///   - 轮廓签名前 4 种合计：真人 33%，自研 67%
///   即「多样性的差距是 2 倍」，而不是「形状画错了」。
///
/// 真人的多样性来自「同一结构里位置和宽度不同」，不是「结构完全不同」。
/// 所以同一个 eyeStyle 在不同角色身上必须长得不一样：这里从 seed（配方名
/// 的哈希）派生三个自由度，全部确定性——同一配方重复渲染完全一致，
/// 不同配方则真的不同。概率按真人样本校准。
class _EyeVariant {
  const _EyeVariant(this.dropRow, this.width, this.outerDrop);
  /// 整体下移行数 0/1（真人 44% 的眼睛重心落在 row3–5）
  final int dropRow;
  /// 单眼宽度 1/2（真人单眼平均宽度 1.0 与 2.0–2.5 各占约 30%/55%）
  final int width;
  /// 外眼角是否多压一格（做出上扬/下垂的斜势）
  final bool outerDrop;
}

_EyeVariant _eyeVariantOf(int seed) {
  final h = seed == 0 ? 0 : seed & 0x7fffffff;
  final a = h % 100;
  final c = (h ~/ 100) % 100;
  final d = (h ~/ 10000) % 100;
  return _EyeVariant(
    a < 44 ? 1 : 0,
    d < 30 ? 1 : 2,
    c < 50,
  );
}

/// 眼距 / 眼型档：+1 外扩 / 0 标准 / -1 内收（小眼）。
///
/// 8×8 的脸只有 x8–x15 八列，两眼默认各占 2px（x9–10、x13–14），鼻梁 2px。
/// 真正把两眼「挪近」在 1px 的网格上读不出来——x11/x12 会直接连成一条横带，
/// 所以内收档做成「眼宽收到 1px、位置不变」：眼球变小、鼻梁两侧留白变多，
/// 远看是「五官小、距离近」的脸，这是像素级唯一站得住的窄眼距写法。
/// 外扩档才真的挪锚点（x8–9 / x14–15）。
int _eyeGapShift(double gap) => gap >= 0.5 ? 1 : (gap <= -0.5 ? -1 : 0);

/// 单眼左列。ex0 沿用历史写法：1 = 观众视角左眼、5 = 右眼。
/// gap ≤ 0 时严格回到原写死的 `8 + ex0`（9 / 13），保证旧配方逐像素不变。
int _eyeAnchorX(int ex0, double gap) {
  final out = _eyeGapShift(gap) > 0 ? 1 : 0;
  return ex0 == 1 ? 9 - out : 13 + out;
}

/// 眼宽档：内收档收成 1px（眼球变小），其余保持原宽度。
int _eyeWidthFor(int width, double gap) => _eyeGapShift(gap) < 0 ? 1 : width;

/// 眼睛变异的种子：取配方名做 FNV-1a。
///
/// 不用 `String.hashCode`：它的取值不保证跨 Dart 版本稳定，配方同名换一次
/// SDK 就可能换一张脸。FNV 是纯算术，写死在代码里，永远同一个结果。
int _eyeSeed(SkinRecipe r) {
  var h = 2166136261;
  for (var i = 0; i < r.name.length; i++) {
    h = ((h ^ r.name.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  return h;
}

void _drawEyes(PixelBuffer b, String style, ui.Color eye, ui.Color trim,
    {String pupilStyle = 'auto', ui.Color? eyeL, ui.Color? eyeR, int seed = 0,
    double eyeGap = 0}) {
  if (style == 'none') return;
  final v = _eyeVariantOf(seed);
  final ew = _eyeWidthFor(v.width, eyeGap);
  final narrowed = _eyeGapShift(eyeGap) < 0;
  if (style == 'visor') {
    b.fill(9, 11, 6, 2, eye);
    b.fill(9, 10, 6, 1, trim);
    return;
  }
  if (style == 'narrow' || style == 'dot') {
    // 一条横线 / 一个点。真人里「1 行」的眼睛占 8.5%，是仅次于四行的第二大
    // 群体，旧版只有 narrow 一种，且宽度写死 2px，30 张里只有 3 张用到。
    final top = 10 + v.dropRow;
    for (final ex0 in [1, 5]) {
      final x0 = _eyeAnchorX(ex0, eyeGap);
      if (style == 'dot') {
        b.set(narrowed ? x0 : (ex0 == 1 ? x0 + 1 : x0), top + 1, eye);
      } else {
        b.fill(x0, top + 1, ew, 1, eye);
        // 上沿不再整条压 trim：2px 黑线会把细缝变成「一道黑带 + 一道色带」，
        // 比原来的方块还重。只在外眼角点一格，够读成上眼睑。
        b.set(narrowed ? x0 : (ex0 == 1 ? x0 : x0 + 1), top, trim);
      }
    }
    return;
  }
  if (style == 'upturn') {
    // 上扬眼：外眼角高、内眼角低，两格斜排。读作凶悍 / 狐狸眼 / 猫瞳。
    // 这是真人轮廓里「上升型」那一类的像素最小表达——3 行结构放不进斜线，
    // 斜线必须靠两格错位才读得出来。
    final top = 11 + v.dropRow;
    for (final ex0 in [1, 5]) {
      final x0 = _eyeAnchorX(ex0, eyeGap);
    final innerCol = narrowed ? x0 : (ex0 == 1 ? x0 + 1 : x0);
    final outerCol = narrowed ? x0 : (ex0 == 1 ? x0 : x0 + 1);
      b.set(outerCol, top - 1, eye);
      b.set(outerCol, top, eye);
      b.set(innerCol, top, PixelBuffer.lighten(eye, 0.18));
      // 下眼睑只压外眼角一格，收住斜势；整条会变回横带。
      b.set(outerCol, top + 1, PixelBuffer.darken(eye, 0.62));
    }
    return;
  }
  if (style == 'lidded') {
    // 单睑日常眼：一行虹膜 + 外眼角一格弱眼睑，总共 3 个像素。
    // 真人样本里最常见的就是这一种——干净、不抢戏。
    //
    // 早期版本把上面一整行两格都提亮成眼睑，结果 2x2 满格，读出来还是方块
    // （只是从黑方孔变成白方孔）。这里只保留外眼角那一格、且提亮幅度压到
    // 0.14：眼睑是「一点点」，不是「一条白边」。
    final top = 11 + v.dropRow;
    // 真人皮肤的 lidded 眼几乎都是「两格并列、靠鼻侧一格是眼白」。我们
    // 原来是两格同色 + 内格压深，读出来是一道横条，没有眼睛的方向。
    // 这里按配额把内格换成眼白（虹膜色提亮，不用纯白——纯白在暗脸上像贴纸）。
    final whiteEye = (seed & 0x7FFFFFFF) % 100 < 60;
    for (final ex0 in [1, 5]) {
      final x0 = _eyeAnchorX(ex0, eyeGap);
    final innerCol = narrowed ? x0 : (ex0 == 1 ? x0 + 1 : x0);
    final outerCol = narrowed ? x0 : (ex0 == 1 ? x0 : x0 + 1);
      b.fill(x0, top, ew, 1, eye);
      b.set(outerCol, top - 1, PixelBuffer.lighten(eye, 0.14));
      if (whiteEye) {
        b.set(innerCol, top, PixelBuffer.lighten(eye, 0.66));
        b.set(outerCol, top, PixelBuffer.darken(eye, 0.74));
      } else {
        // 内眼角压一点：让眼睛有朝向，不是一块居中色块。
        b.set(innerCol, top, PixelBuffer.darken(eye, 0.80));
      }
      if (v.outerDrop) {
        b.set(outerCol, top + 1, PixelBuffer.darken(eye, 0.88));
      }
    }
    return;
  }
  if (style == 'detailed') {
    // 四行结构眼（插画感），参考真实皮肤的成熟画法：
    //
    //   row10  上睫毛/眉压线   —— 深色，托住整只眼
    //   row11  眼睑高光/眼白   —— 提亮，做出球面感
    //   row12  虹膜            —— 眼睛主色
    //   row13  瞳孔 + 反光点   —— 最深，再点缀一个亮像素当高光
    //
    // 关键约束：所有「内部结构」必须留在同一个明度族里，靠 ±0.15 的微差
    // 分层，绝不能一路压到近黑。早期版本用 darken(eye, 0.62/0.80) 一路压，
    // 结果眼睛主体（本身常是深色）被压成 0.06 的纯黑，四行读出来是
    // "黑/高光/黑/黑"——比原来的 2x2 方块更碎。正确做法是在眼睛色的
    // 明度附近做小幅偏移。
    final eyeLum = _lumOf(eye);
    // 暗侧偏移：最多把明度压到 eyeLum 的 70%，且不低于 0.10，避免糊成纯黑
    ui.Color shade(double toL) {
      final t = (toL < 0.10 ? 0.10 : toL);
      return t < eyeLum
          ? PixelBuffer.darken(eye, (t / (eyeLum <= 0 ? 1 : eyeLum)).clamp(0.30, 1.0))
          : PixelBuffer.lighten(eye, ((t - eyeLum) / (1 - eyeLum)).clamp(0.0, 1.0));
    }

    // 睫毛 0.55 太硬：那相当于一根 1px 纯黑线压在眼睛上沿，放大后读作
    // 「上边框」，和右边的下睑一起把眼睛框成矩形。0.70 保留层次但不抢边。
    final lashes = shade(eyeLum * 0.70);          // 上睫毛：压暗但不死黑
    final irisDark = shade(eyeLum * 0.78);        // 虹膜内圈：只深一点
    // 眼睑高光 / 反光点**必须设上限**：`lighten(eye, 0.75)` 对 #1A0C06 这种
    // 近黑眼色会一路推到接近白色的肉粉，四只眼 2×2 一亮，整张脸读出来
    // 就是「一枚浅色十字」，眼睛反而消失。改成按目标明度算并夹住上沿。
    final lidLight = shade((eyeLum + 0.20).clamp(0.0, 0.60));
    final glint = shade((eyeLum + 0.32).clamp(0.0, 0.70));
    final lowerLid = shade(eyeLum * 0.86);        // 下眼睑：极轻

    // B 组：异色瞳。左眼（角色自身视角的左）在画布右侧，右眼在左侧——
    // 面向观众时角色的左手边是我们的右边。这里按「观众视角」的左/右落位，
    // 与模型描述「左眼蓝右眼金」的直觉一致。
    ui.Color eyeFor(bool isCanvasLeft) {
      final c = isCanvasLeft ? eyeR : eyeL;
      return (c == null || _lumOf(c) == 0) ? eye : c;
    }
    bool hetero = (eyeL != null && eyeR != null) && eyeL != eyeR;

    for (final ex0 in [1, 5]) {
      final x0 = _eyeAnchorX(ex0, eyeGap);
      final inner = ex0 == 1; // 靠鼻梁的那只眼，反光点位置镜像
      // 异色瞳时每只眼用自己的色重算结构，否则左右明度结构会错位。
      final ec = hetero ? eyeFor(inner || ex0 == 1) : eye;
      final lum = hetero ? _lumOf(ec) : eyeLum;
      ui.Color shadeC(double toL) {
        if (!hetero) return shade(toL);
        final t = (toL < 0.10 ? 0.10 : toL);
        return t < lum
            ? PixelBuffer.darken(ec, (t / (lum <= 0 ? 1 : lum)).clamp(0.30, 1.0))
            : PixelBuffer.lighten(ec, ((t - lum) / (1 - lum)).clamp(0.0, 1.0));
      }
      final lashesC = hetero ? shadeC(lum * 0.55) : lashes;
      final irisDarkC = hetero ? shadeC(lum * 0.78) : irisDark;
      final lidLightC = hetero ? shadeC((lum + 0.20).clamp(0.0, 0.60)) : lidLight;
      final glintC = hetero ? shadeC((lum + 0.32).clamp(0.0, 0.70)) : glint;
      final lowerLidC = hetero ? shadeC(lum * 0.86) : lowerLid;

      // 眼睛几何：top 由 variant 决定，让同一个 detailed 在不同角色身上
      // 有 2 个垂直位置。旧版四行全部写死 row10–13，30 张里 28 张眼睛重心
      // 落在同一行——把 30 张叠成平均脸就是一个清晰的黑框。
      final top = 10 + v.dropRow;
      final lidRow = top + 1;
      final irisRow = top + 2;
      final lowerRow = top + 3;
      // 靠太阳穴的一格 / 靠鼻梁的一格。旧版用了 inner/outer 两个变量名，
      // 但两者的实际落位都对到内侧，命名与位置相反，改到这里统一。
    final innerCol = narrowed ? x0 : (ex0 == 1 ? x0 + 1 : x0);
    final outerCol = narrowed ? x0 : (ex0 == 1 ? x0 : x0 + 1);

      // 上睫毛：只压「外侧一格」，不再整条 2px 铺满。
      // 整条 2px 是「矩形眼」最直接的成因——加上 row13 的下睑整条，
      // 上下两条硬边把眼睛框成一个方孔，中间的球面结构全部失效。
      b.set(outerCol, top, lashesC);
      // 眼睑：外侧格亮、内侧格虹膜色，做出球面
      b.set(outerCol, lidRow, lidLightC);
      b.set(innerCol, lidRow, ec);
      // 虹膜主体
      b.fill(x0, irisRow, ew, 1, ec);
      // 瞳孔：内侧一格只深一点，保留虹膜边缘
      b.set(innerCol, irisRow, irisDarkC);
      // 反光点：最外侧一格提亮，这是「眼睛有神」的关键
      b.set(outerCol, lidRow, glintC);
      // 下眼睑：只在内侧点一格极轻的暗，收住下沿。
      // 旧版是整条 2px，那正是「下边框」。且 lowerRow 越过 row13 时
      // （dropRow=1）会撞上嘴巴行，直接不画。
      if (lowerRow <= 13) {
        b.set(innerCol, lowerRow, lowerLidC);
        if (v.outerDrop) b.set(outerCol, lowerRow, lowerLidC);
      }
    }

    // B 组：瞳孔样式。只在 detailed 生效——它是唯一真正画出瞳孔的结构眼。
    // 全部落在虹膜行，默认 auto 时一个像素都不写。
    // 行号必须跟着 variant 走：旧版写死 row 11/12，一旦 dropRow=1，
    // 瞳孔会被画到眼睛上方的眼睑行，读作「眼睛上面长了个黑点」。
    if (pupilStyle != 'auto') {
      final pTop = 10 + v.dropRow;
      final pLid = pTop + 1;
      final pIris = pTop + 2;
      for (final ex0 in [1, 5]) {
        final x0 = _eyeAnchorX(ex0, eyeGap);
        final ec = hetero ? eyeFor(ex0 == 1) : eye;
        final pupil = PixelBuffer.darken(ec, 0.42);
        // 竖瞳：外格深、内格更深的"竖条"，兽类/龙类辨识符号。
        // 圆瞳：外格深、内格回到虹膜色，读作圆孔。
        // 无瞳：整行虹膜色，做成"发光"或"空洞"眼——很省色，也很抢戏。
        switch (pupilStyle) {
          case 'vertical':
            b.set(x0, pIris, ec);
            b.set(x0 + ew - 1, pIris, pupil);
            b.set(x0 + ew - 1, pLid, pupil);
            break;
          case 'round':
            b.set(x0, pIris, ec);
            b.set(x0 + ew - 1, pIris, pupil);
            break;
          case 'slit':
            b.set(x0, pIris, pupil);
            b.set(x0 + ew - 1, pIris, ec);
            break;
          case 'none':
            b.fill(x0, pIris, 2, 1, ec);
            break;
          default:
            break;
        }
      }
    }

    // B 组：眼部轮廓形状交给外层 `_applyEyeShape` 统一处理。
    //
    // 不能在这里画：眉毛紧接着会在 row 10 重画（x9–10 / x13–14），
    // 正好吃掉 half / round / sharp 的覆盖像素。实测直接把 half 变体
    // 压成「零像素变化」——字段接上了但完全没生效。这是本项目踩过多次的
    // 同类坑：**绘制顺序决定了字段是否真的可见**，不是接上字段就完事。
    return;
  }
  // oval：椭圆眼 + 深色上轮廓。配额最低（4%）——它本质就是一块 2×2 方块，
  // 正是「眼睛像矩形」被投诉得最狠的那一档，只留给明确描述为「机械眼/
  // 发光圆眼」的角色。位置和宽度仍按 variant 变，避免满屏同款方块。
  for (final ex0 in [1, 5]) {
    final x0 = _eyeAnchorX(ex0, eyeGap);
    final top = 10 + v.dropRow;
    b.fill(x0, top + 1, ew, 2, eye);
    b.fill(x0, top, ew, 1, trim);
  }
}

