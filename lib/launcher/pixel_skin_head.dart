part of 'pixel_skin_painter.dart';

/// 头部 8×8×8：top(8,0) bottom(16,0) right(0,8) front(8,8) left(16,8) back(24,8)
void _drawHead(
  PixelBuffer b,
  SkinRecipe r,
  ui.Color base,
  ui.Color dark,
  ui.Color light,
  ui.Color trim,
) {
  final crest = r.color(r.head.crest);
  final gem = r.color(r.head.foreheadGem);
  final eye = r.color(r.head.eye) ?? const ui.Color(0xFFF5D547);
  final jaw = r.color(r.head.jaw) ?? dark;
  final rampMode = r.shading == 'ramp';
  final headRamp = ShadeRamp(base);

  /// 填一块面：ramp 模式按面朝向导光，flat 模式沿用纯色。
  ///
  /// 头部的横向渐变**直接关掉**（0.08 → 0）：8 列宽的圆柱渐变在 2 阶色阶上
  /// 只够跨一步，任何非零幅度都会让正中间一整列跳到上一阶，形成一条皮肤色
  /// 竖线——远看像脸上画了一道鼻梁高光，把五官全压掉。脸只有 8×8，明暗
  /// 交给五官自带的投影（眉毛/眼窝/嘴下）就够了。
  void faceFill(int x, int y, int w, int h, double facing) {
    if (rampMode) {
      fillShaded(b, x, y, w, h, headRamp, facing,
          gradient: false, gradientAmount: 0.0);
    } else {
      b.fill(x, y, w, h, base);
    }
  }

  // —— 正面 (8,8) ——
  faceFill(8, 8, 8, 8, FaceLight.front);
  // 正面纵向微渐变（额头亮 → 下巴暗，总幅度约 9%）。
  //
  // 依据：把 559 张真人的脸逐行取均值、对行号做相关，中位数是 +0.42，
  // 也就是手绘脸几乎都在「上亮下暗」地过渡；我们原来是平的（0.06），
  // 一张 8×8 的脸读下来就是一整块平色。脸是画面里最大的一块面，
  // 缺这个梯度比任何碎度问题都更容易被一眼看出来。
  // 只走纵向：横向渐变会让中间一列跳到上一阶，形成鼻梁竖线（旧坑）。
  // 幅度压在 1 阶色阶的十分之一以内，不跨档，所以是「连续过渡」而不是「分层」。
  //
  // **只在 ramp 模式加**：flat 是「旧配方外观冻结」的兼容档
  // （skin_shading_ramp_test「缺省 shading 为 flat，旧配方外观不变」守这条）。
  // 放在外面会让 flat 的脸跟着变一档，实测 hex(11,13) #E8BD93 → #EAC29B，
  // 旧皮肤会静默变脸。
  if (rampMode) {
    final faceBase = headRamp.forLight(FaceLight.front);
    for (var i = 0; i < 8; i++) {
      final d = -0.055 + i * 0.026;
      final c = d >= 0
          ? PixelBuffer.lighten(faceBase, d)
          : PixelBuffer.darken(faceBase, 1.0 + d);
      b.fill(8, 8 + i, 8, 1, c);
    }
  }
  // 脸区逐行底色。紧凑脸重画 y10–14 时必须用这个，而不是一个常量 base：
  // 否则清空出来的一行会和上下渐变对不上，在脸中间留一条亮带（旧坑）。
  ui.Color faceRow(int y) {
    if (!rampMode) return base;
    final fb = headRamp.forLight(FaceLight.front);
    final i = (y - 8).clamp(0, 7);
    final d = -0.055 + i * 0.026;
    return d >= 0
        ? PixelBuffer.lighten(fb, d)
        : PixelBuffer.darken(fb, 1.0 + d);
  }
  _snap('01a_face_base', b);
  if (crest != null) {
    if (r.head.crestStyle == 'horns') {
      b.fill(9, 8, 1, 5, crest);
      b.fill(14, 8, 1, 5, crest);
    } else if (r.head.crestStyle == 'stripe') {
      b.fill(8, 9, 8, 1, crest);
    } else {
      // center：中轴红冠（下段右移 1px，复刻迪迦）。
      for (var j = 0; j < 8; j++) {
        b.set(11 + (j >= 5 ? 1 : 0), 8 + j, crest);
      }
    }
  }
  if (gem != null && r.head.foreheadGem != 'none') {
    b.set(11, 9, gem);
    b.set(12, 9, gem);
  }
  // 面部点缀（A 组）：row 9 是面部唯一一条此前完全空着的行——只有 foreheadGem
  // 占中间 2px（x11–12），其余 6px 从来不画。这里在两侧各铺 2px，读作颧骨高光
  // 或眉骨阴影，把扁平的脸推出骨相。
  //
  // 刻意让开中间那 2px：额头水晶是「发光核心」，位置语义固定，不能被底色盖掉。
  // 也刻意不覆盖 x8 / x15——那是脸的最外缘，压上去会让脸看起来变窄。
  final faceAccent = r.color(r.head.faceAccent);
  if (faceAccent != null && r.head.faceAccent != 'none') {
    b.fill(9, 9, 2, 1, faceAccent);
    b.fill(13, 9, 2, 1, faceAccent);
  }
  // 眼睛相对脸部必须有明度落差，否则远看就是两个看不见的点。
  //
  // 实测问题：迪迦式「黄色眼 + 银白脸」、某些「亮绿眼 + 亮灰脸」的配方，
  // 眼睛与脸颊明度只差 0.00–0.03，角色在游戏里像没有五官。眼睛本身色相对，
  // 只是明度撞了，所以不该改配方——按脸部实际明度自动把眼睛往反方向推一档：
  // 脸偏亮就把眼睛压深，脸偏暗就把眼睛提亮。
  //
  // 只对 ramp 配方生效：flat 配方必须保持历史像素输出完全不变。
  final eyeColor = _adaptiveEyeColor(b, eye, rampMode);

  // B 组：异色瞳。**必须两只眼都给且不同才生效**——只给一只说明模型把槽位
  // 填了一半，这时按"配置不全"忽略，比画出一只异色眼更安全（半残的异色瞳
  // 在远处看就是"一个眼睛坏了"）。
  //
  // 异色瞳的两色同样要过自适应：否则可能一只和脸撞色、一只不撞，左右明度
  // 结构不对称，看起来像贴错图。
  final eyeLPick = r.color(r.head.eyeColorL);
  final eyeRPick = r.color(r.head.eyeColorR);
  ui.Color? hetL, hetR;
  if (eyeLPick != null && eyeRPick != null && eyeLPick != eyeRPick) {
    hetL = _adaptiveEyeColor(b, eyeLPick, rampMode);
    hetR = _adaptiveEyeColor(b, eyeRPick, rampMode);
    if (hetL == hetR) {
      hetL = null;
      hetR = null;
    }
  }
  final pupilStyle = r.shading == 'ramp' ? r.head.pupilStyle : 'auto';

  _drawEyes(b, r.head.eyeStyle, eyeColor, trim,
      pupilStyle: pupilStyle, eyeL: hetL, eyeR: hetR, seed: _eyeSeed(r));
  _snap('01c_eyes', b);

  // 眼睛必须后画、盖回发冠：horns 发冠是 x9 / x14 竖条（第 8–12 行），
  // narrow 眼睛正好也占 x9–10 / x13–14 的第 11 行。发冠先画的话会把每只
  // 眼睛啃掉外侧一列，只剩 1px 可见，远看像「只有两个点」。
  // 这里按「眼睛优先」补回：凡发冠与眼睛相交的像素，还原成眼睛色。
  if (rampMode && crest != null && r.head.crestStyle == 'horns') {
    final style = r.head.eyeStyle;
    if (style == 'detailed' ||
        style == 'lidded' ||
        style == 'upturn' ||
        style == 'narrow' ||
        style == 'dot' ||
        style == 'oval') {
      // 不要在这里重复实现一遍绘制序列——早期版本就是这么写，结果主实现
      // 改了明度算法、这里没跟着改，两边像素不一致，发冠角色的眼睛和
      // 普通角色的眼睛长得不一样。直接复用 _drawEyes，天然同步。
      // oval 也一起收进来：它的位置/宽度现在由 seed 决定，硬编码坐标
      // 会和主实现差一格。
      _drawEyes(b, style, eyeColor, trim,
          pupilStyle: pupilStyle, eyeL: hetL, eyeR: hetR, seed: _eyeSeed(r));
    }
    // 眉毛同理：它在第 10 行，也会被发冠盖掉外侧一列。
    // 这里必须用 _browColorFor 而不是 r.color(h.brow)——后者是原始色，
    // 会把刚才算好的避让结果覆盖掉，导致「修好又被还原」。
    final browFix = _browColorFor(r, eyeColor);
    if (browFix != null) {
      b.fill(9, 10, 2, 1, browFix);
      b.fill(13, 10, 2, 1, browFix);
    }
  }

  _fillJaw(b, 8, r.head.jawStyle, jaw);
  // 面部细节必须画在 jaw 之后：嘴在 14 行、胡须盖 13–15 行，
  // 先画会被下巴底色抹掉。默认全部 'none'，旧配方像素输出不变。
  // 传 eyeColor 而不是让 _drawFaceDetails 自己去 r.color(h.eye)：
  // 眼睛在这里已经被 _drawHead 的自适应推过一档，眉毛必须按「实际画上去的
  // 眼睛色」来避让，否则算出来的差值对不上真实像素（实测会差 0.05-0.08）。
  _drawFaceDetails(b, r, light, eyeColor);
  _snap('01d_face_details', b);

  // B 组眼部轮廓必须在眉毛之后画：眉毛在 row 10 重画 x9–10 / x13–14，
  // 正好是眼型轮廓要覆盖的位置。放在这里保证字段真正可见。
  _applyEyeShape(b, r, eyeColor, hetL, hetR);
  _snap('01e_eye_shape', b);

  // 紧凑五官脸：真人正面脸的 8×8 里，五官集中在中部四行——眉在第 10 行、
  // 眼只有 1 行高（2 格宽里 1 格眼白 1 格虹膜）、鼻子靠 2 格暗影带出、
  // 嘴 2 格宽、下巴留 2 行。我们的五官散在 y10–14，眼 2 行高、嘴横贯 4–6 格，
  // 读起来是吉祥物不是人。这里按配额整套重排，保证内部一致。
  //
  // 必须放在所有五官之后：它是「重画」不是「补丁」，先清空 y10–14 再按新
  // 布局落笔，所以不会被前面的眼型/嘴型/胡须盖回一半。
  // 配额 50% 而不是全量：紧凑脸是「整套重画」，画在眼型/眉型之后，
  // 全量会把 8 档眼型、7 档眉型、10 档嘴型在正面压成同一套站位——
  // 从「千人一面」转成「千人一脸」，是同一个毛病的另一种表现形式。
  // 一半紧凑脸（结构像真人）、一半保留各自的眼型（脸型有区分），两套并存。
  // 面具类（visor / none）没有眼白和嘴的位置，全部跳过。
  var faceCHash = 0x811C9DC5;
  for (final cu in '${r.name}#faceC'.codeUnits) {
    faceCHash ^= cu;
    faceCHash = (faceCHash * 0x01000193) & 0x7FFFFFFF;
  }
  final visorFace = r.head.eyeStyle == 'none' || r.head.eyeStyle == 'visor';
  if (!visorFace && faceCHash % 100 < 50) {
    // 脸颊实际落地色：ramp 模式下脸区是 headRamp 的一阶，而不是配方里的 base。
    // 拿配方 base 去清空/派生五官，会在脸中间留下一块比周围亮一档的方框。
    final faceColor = rampMode ? headRamp.forLight(FaceLight.front) : base;
    _drawCompactFace(b, faceColor, eyeColor, faceAt: faceRow);    // 紧凑脸清空了 y10–14，顺带把刚画好的下颌须一起抹了。胡须是「脸的指纹」
    // 之一，丢掉就等于退回千人一脸，所以按新布局补回来（y14 中段 4px，
    // 与 _drawFaceDetails 的 ramp 路径同宽同色，不重画成围嘴）。
    final beardColor = r.color(r.head.beard);
    if (beardColor != null) {
      final faceLum = _lumOf(r.rawColor(r.head.base) ?? faceColor);
      b.fill(10, 14, 4, 1, _markVsFace(beardColor, faceLum, 0.14));
    }
  }

  // —— 背面 (24,8) ——
  faceFill(24, 8, 8, 8, FaceLight.back);
  if (crest != null) {
    for (var j = 0; j < 8; j++) {
      b.set(27, 8 + j, crest);
      b.set(28, 8 + j, crest);
    }
  }
  // 背面 / 侧面同样走 jawStyle：下颌形状必须六个面一致，否则左右转视角时
  // 下沿一会儿方一会儿圆，比不做更糟。
  _fillJaw(b, 24, r.head.jawStyle, jaw);

  // —— 左右侧 (0,8) (16,8) ——
  // 侧面上部补一块「发面」：真人 588 张里内层头不透明覆盖 78%、外层头只有
  // 31%，差出来的那 47% 就是侧脸——真人把短发画在内层，才敢让外层不铺侧面。
  // 我们内层侧面原来整块是肤色，外层一侧过去就露出亮皮肤（试过，像剃了半边头）。
  // 这里按外层发/帽色补上鬓角与后脑，让「内层侧面是头发」这个前提成立。
  final hairSkin = r.outer.hat == 'none'
      ? null
      : (r.color(r.outer.hat) ?? _autoHairColor(r));
  for (final sx in [0, 16]) {
    // 光源在角色右前上：x=0 是角色右侧（受光），x=16 是左侧（背光）。
    final sideLight = sx == 0 ? FaceLight.left : FaceLight.right;
    faceFill(sx, 8, 8, 8, sideLight);
    if (crest != null) {
      for (var j = 0; j < 8; j++) {
        b.set(sx + 1, 8 + j, crest);
      }
    }
    if (hairSkin != null) {
      final hs =
          rampMode ? ShadeRamp(hairSkin).forLight(sideLight) : hairSkin;
      b.fill(sx, 8, 8, 3, hs);
      b.fill(sx + 5, 11, 3, 2, hs);
    }
    _fillJaw(b, sx, r.head.jawStyle, jaw);
  }

  // —— 顶(8,0) / 底(16,0) ——
  // flat 模式保持旧行为：顶用 palette.light、底用 palette.dark（历史外观）；
  // ramp 模式改用同一材质的色阶：顶面最亮、底面最暗，与六面朝向一致。
  if (rampMode) {
    fillShaded(b, 8, 0, 8, 8, headRamp, FaceLight.top,
        gradient: true, gradientAmount: 0.16);
  } else {
    b.fill(8, 0, 8, 8, light);
  }
  // 顶面也补发色：和侧面同一块「内层短发」。外层有帽时被完全盖住，
  // 只有走「无外层帽」配额的角色才露出来——那时顶面就是短发，不是光头。
  if (hairSkin != null) {
    final ht =
        rampMode ? ShadeRamp(hairSkin).forLight(FaceLight.top) : hairSkin;
    b.fill(8, 0, 8, 8, ht);
  }
  if (crest != null) {
    for (var i = 0; i < 8; i++) {
      b.set(8 + i, 3, crest);
      b.set(8 + i, 4, crest);
    }
  }
  if (rampMode) {
    fillShaded(b, 16, 0, 8, 8, headRamp, FaceLight.bottom,
        gradient: true, gradientAmount: 0.16);
  } else {
    b.fill(16, 0, 8, 8, dark);
  }

  // 头发画在最后：它要盖住顶面整块（俯视看到的是发顶），也会盖掉顶面的
  // 发冠条——发冠与发型在语义上互斥，谁在上面都不算错，但头发是剪影，
  // 优先级更高。
  // hairColor（调色板槽位名那条路）已随字段一起删除：实测模型 3/3 只写
  // hairHex，200 条内置配方零使用，剩下的只有「发色撞上 accent 荧光色」。
  final hairColor0 =
      r.head.hairHex.isNotEmpty ? r.color(r.head.hairHex) : r.color('dark');
  if (hairColor0 != null) {
    // 发色先跟**已画好的脸**拉开明度再落笔：2 阶色阶下深脸 + 深发会并成
    // 一整块暗面，远看没有五官（A/B 里第 2、7 行就是这样）。
    final faceLum = _regionLum(b, 8, 8, 8, 8);
    final hc = _hairVsFace(hairColor0, faceLum);
    _drawHair(b, r.head.hairStyle, hc,
      ramp: rampMode, length: r.head.hairLength, volume: r.head.hairVolume);
    // 顶面发流必须排在 _drawHair 之后：发型会把整个顶面整块盖掉，画在前面
    // 等于白画（实测色数 5.7 → 5.8，就是这个原因）。
    //
    // 只在 ramp 模式加。flat 是「刻意少色」的平涂档，加一层逐格斑块会把它的
    // 整图色数从 10 顶到 34（skin_shading_ramp_test 的 flat <20 就是守这条）。
    //
    // 基准色取「顶面现在已经画好的那一格」，不要重新用 ShadeRamp 算：算出来
    // 的 top 档比发型实际落笔的色亮一倍，实测头顶均值从 0.30 直接跳到 0.69
    // （真人 0.41），整颗头变成白头。
    if (rampMode) {
      final topBase = b.get(11, 2) ?? hc;
      _hairTopStrands(b, 8, 0, 8, 8, topBase,
          seed: _coverHash('${skinNameSeed(r.name)}#hairtop'));
    }
    _snap('01f_hair', b);  }

  // 面罩也在最后：它必须盖住嘴/胡须/下颌，否则透出来就是「面罩有洞」。
  // eyes 型要传眼睛色进去——面罩把人眼遮死就变成一块黑带，必须留出眼槽。
  final maskColor = r.head.maskHex.isNotEmpty
      ? r.color(r.head.maskHex)
      : (r.color(r.head.maskColor) ?? r.color('dark'));
  if (maskColor != null) {
    _drawMask(b, r.head.maskStyle, maskColor,
        eyeColor: eyeColor, trim: trim);
    _snap('01g_mask', b);
  }
}

/// 头顶发型：只改**剪影覆盖范围**，不引入任何明暗渐变。
///
/// 为什么是剪影而不是纹理：8×8 的脸里加一道渐变只会被限色压平，而剪影
/// （发际线在第几行、两侧留多宽、后脑盖到第几行）在远处就能区分角色。
/// 实测自研 200 张头部两两平均差 32.8、真人 96.0，差的就是这一层。
///
/// 五种发型都跨三个面（正面发际线 + 后脑 + 两侧 + 顶面），所以 3D 转视角
/// 时轮廓会跟着变，不是只在正面贴一块。
/// 发色与脸色的明度差下限。
///
/// 8×8 的脸只有 64 格，头发和皮肤明度靠得太近时，限色会把它们并进同一阶，
/// 整张脸读成一坨暗色。这里把差距兜到 0.17（约 43/255）：脸亮就压暗头发，
/// 脸暗就提亮头发，最多推 6 次防止死循环。
ui.Color _hairVsFace(ui.Color hair, double faceLum) {
  return _markVsFace(hair, faceLum, 0.17);
}

/// 任意「脸上标记色」与脸色的明度差下限（伤疤/胡须/发色共用）。
ui.Color _markVsFace(ui.Color c, double faceLum, double gap) {
  if (faceLum < 0) return c;
  var out = c;
  for (var i = 0; i < 6; i++) {
    if ((_lumOf(out) - faceLum).abs() >= gap) break;
    out = faceLum > 0.5
        ? PixelBuffer.darken(out, 0.74)
        : PixelBuffer.lighten(out, 0.3);
  }
  return out;
}

/// 按 NameMC 真人皮肤实测的**覆盖率**画发型（ramp 路径专用）。
///
/// 为什么要有这一套：`tools/hair_from_namemc.py` 量了 163 张可用真人皮肤的
/// 头部覆盖，分位是 front 3 / side 5 / back 8 / top 1.00。而上面那套按想象
/// 写的 8 档是 front 1–2 / side 2–3 / back 3–6，**整体落在真人分布的
/// 「最薄」10% 里**。真人看到的是一颗被头发包住的头、只有中间一小块脸
/// 露出来；我们画的是「贴了一行头发的大光头」。这是「大同小异」的结构性
/// 原因，跟色数、跟明度都没关系。
///
/// 档位表 (front 发际线行数, side 两鬓行数, back 后脑行数)：
///   crop     (1,2,3)  短寸——真人里最薄的那 10%
///   short    (1,4,8)
///   side     (1,5,8)  侧分（右侧额头多露 2 格）
///   bob      (2,7,8)  齐肩
///   long     (1,8,8)  长发：两鬓整列垂到底
///   bang     (3,5,8)  厚刘海：压到第 10 行，眉毛被盖住（真人里最常见的形态）
///   mohawk   (2,1,8)  中脊
///   bun      (1,3,4)  发髻
///   twintail (1,4,8)  双马尾
///
/// front 超过 2 会把眉毛那一行吃掉——这是真人常态（刘海压眉），不是 bug。
void _drawHairRatio(PixelBuffer b, String style, ui.Color hair,
    {double length = 0, double volume = 0}) {
  const spec = <String, List<int>>{
    'crop': [1, 2, 3],
    'short': [1, 4, 8],
    'side': [1, 5, 8],
    'bob': [2, 7, 8],
    'long': [1, 8, 8],
    'bang': [3, 5, 8],
    'mohawk': [2, 1, 8],
    'bun': [1, 3, 4],
    'twintail': [1, 4, 8],
    // 后梳露额：正面一行刘海都不留，额头整块露出，只靠两鬓定轮廓。
    // 真人 115 张可判样本里 frontRows=0（完全不遮额头）占 34%，是最大一档，
    // 而旧 12 档里最小也是 1 行 —— 这一大群人此前完全没有对应画法。
    'swept': [0, 2, 6],
    // 旧档位名（存量 100 条配方里可能出现）按同一套覆盖率重新解释：
    'spiky': [1, 3, 8],
    'slick': [1, 2, 4],
    'bowl': [2, 3, 6],
    // —— 非齐刘海一组：正面高度逐列不同，见下方 colSpec ——
    // part     左短右长的斜刘海（向左梳），额头左侧露得多
    // partR    镜像，向右梳
    // curtain  中分/八字：中间开缝露额，两侧垂下来
    // wispy    碎刘海：高度参差，没有一条水平边
    // messy    蓬乱：随机高低，刘海被拨开
    // longpart 斜分 + 两鬓垂到下颌（披肩长发）
    // longpartR 镜像长发
    // ponytail 贴头 + 后脑束起一条马尾
    'part': [2, 5, 8],
    'partR': [2, 5, 8],
    'curtain': [2, 6, 8],
    'wispy': [2, 4, 8],
    'messy': [2, 4, 8],
    'longpart': [2, 8, 8],
    'longpartR': [2, 8, 8],
    'ponytail': [1, 3, 8],
  };
  // 逐列发际线高度（x8..x15）。齐刘海是「8 列同一个数」，所以读起来是一条
  // 水平线；真人绝大多数不是这样——偏分、中分、碎发全是「高度沿 x 变化」。
  // 只加这一张表就能把发型的轮廓语法从 1 个自由度（几行）扩成 8 个自由度。
  const colSpec = <String, List<int>>{
    'part': [1, 1, 1, 2, 2, 2, 3, 3],
    'partR': [3, 3, 2, 2, 2, 1, 1, 1],
    'curtain': [3, 3, 2, 1, 1, 2, 3, 3],
    'wispy': [2, 3, 2, 2, 3, 2, 2, 3],
    'messy': [3, 2, 3, 1, 3, 2, 1, 3],
    'longpart': [1, 1, 1, 2, 2, 2, 3, 3],
    'longpartR': [3, 3, 2, 2, 2, 1, 1, 1],
    'ponytail': [1, 1, 2, 2, 2, 2, 1, 1],
  };
  final s = spec[style] ?? const [1, 4, 8];
  // 发量：正面发际线整体上下移动（正 = 更厚，可以压到眉毛；负 = 贴头露额）。
  // 只动正面与逐列剪影，顶面/后脑不动——同一种发型靠发量也能区分开。
  final volRows = volume >= 0 ? (volume * 1.6).round() : -((-volume) * 2.0).round();
  final frontRows = (s[0] + volRows).clamp(0, 3);
  // 发长：两鬓与后脑往下延长，正面发际线不动；最多铺到本面最后一行。
  final extraRows = (length.clamp(0.0, 1.0) * 5).round();
  final sideRows = (s[1] + extraRows).clamp(0, 8);
  final backRows = (s[2] + extraRows).clamp(0, 8);
  final deep = PixelBuffer.darken(hair, 0.72);

  // —— 正面 (8,8) ——
  final cols = colSpec[style];
  if (cols != null) {
    // 非齐刘海：每一列自己的发际线高度，斜度/开缝/参差全在这一行里。
    for (var i = 0; i < 8; i++) {
      b.fill(8 + i, 8, 1, (cols[i] + volRows).clamp(0, 3), hair);
    }
  } else if (style == 'mohawk') {
    // 中脊：中轴 2 列立到第 2 行，两侧发际线只留一格。
    b.fill(11, 8, 2, 2, hair);
    b.set(8, 8, hair);
    b.set(15, 8, hair);
  } else if (style == 'side') {
    // 侧分：右侧额头多露 2 格，发际线从 x10 起。
    b.fill(10, 8, 6, frontRows, hair);
    b.fill(8, 8, 1, 1, hair);
  } else if (style == 'swept') {
    // 后梳：额头整块露，只在两侧太阳穴各留 2 格，形成 M 型发际线。
    // 纯 front=0 什么都不画（3D 里只剩顶面有头发），正面会被读成秃顶；
    // 这 4 个像素就是「有发际线」和「没头发」的分界。
    b.fill(8, 8, 2, 1, hair);
    b.fill(14, 8, 2, 1, hair);
  } else {
    b.fill(8, 8, 8, frontRows, hair);
  }
  // 两鬓：从发际线下面接着往下铺到 sideRows 行。
  if (sideRows > 0) {
    for (final x in [8, 15]) {
      b.fill(x, 8, 1, sideRows, hair);
    }
  }

  // 顶部方向光：8×8 的头部只剩一行「头顶」，整行同一个颜色时头发会读成一块
  // 死板的色块——深发尤其明显（重绘后暗像素占比 0.344 → 0.375，头顶一片黑）。
  // 只提亮最上一行，且只动本来就有头发的像素（swept 的两撇发际线也吃得到）。
  // 用 scale 而不是 lighten：深棕提亮后还是深棕，不会洗成灰。
  final topLit = PixelBuffer.scale(hair, 1.28);
  for (var x = 8; x < 16; x++) {
    final c = b.get(x, 8);
    if (c != null && c.toARGB32() == hair.toARGB32()) {
      b.set(x, 8, topLit);
    }
  }

  // —— 后脑 (24,8) ——
  if (backRows > 0) b.fill(24, 8, 8, backRows, hair);
  // 发长生效时在最底一行压一阶暗色：读作发梢，否则后脑只是「色块变高」。
  if (extraRows > 0 && backRows > 1) b.fill(24, 7 + backRows, 8, 1, deep);
  if (style == 'bun') {
    b.fill(26, 11, 4, 4, deep);
    b.fill(27, 12, 2, 2, hair);
  } else if (style == 'twintail') {
    b.fill(24, 13, 2, 3, deep);
    b.fill(30, 13, 2, 3, deep);
  } else if (style == 'mohawk') {
    b.fill(27, 11, 2, 5, hair);
  } else if (style == 'ponytail') {
    // 马尾：后脑留一条从顶部垂下来的深色发束，靠这一条和后脑整块区分开。
    b.fill(27, 10, 2, 6, deep);
    b.fill(27, 15, 2, 1, deep);
  } else if (style == 'longpart' || style == 'longpartR') {
    // 披肩长发：后脑底沿加深一阶，读作发梢而不是「后脑一块色板」。
    b.fill(24, 15, 8, 1, deep);
  }

  // —— 两侧 (0,8) (16,8) ——
  if (sideRows > 0) {
    for (final sx in [0, 16]) {
      b.fill(sx, 8, 8, sideRows, hair);
    }
  }
  if (extraRows > 0 && sideRows > 1) {
    for (final sx in [0, 16]) {
      b.fill(sx, 7 + sideRows, 8, 1, deep);
    }
  }
  if (style == 'twintail') {
    for (final sx in [0, 16]) {
      b.fill(sx + 6, 8 + sideRows, 2, 8 - sideRows, hair);
    }
  }

  // —— 顶面 (8,0)：真人 90% 是整块铺满，必须铺，否则读成秃顶 ——
  b.fill(8, 0, 8, 8, hair);
  if (style == 'mohawk') {
    b.fill(11, 0, 2, 8, deep);
  } else if (style == 'bun') {
    b.fill(10, 2, 4, 4, deep);
    b.fill(11, 3, 2, 2, hair);
  } else if (style == 'twintail') {
    b.fill(8, 6, 2, 2, deep);
    b.fill(14, 6, 2, 2, deep);
  } else if (style == 'long' ||
      style == 'bob' ||
      style == 'longpart' ||
      style == 'longpartR') {
    b.fill(8, 6, 8, 2, deep);
  } else if (style == 'ponytail') {
    // 顶面朝后收拢：中轴一缕深色，和贴合的两侧形成「扎起来」的读法。
    b.fill(11, 3, 2, 5, deep);
  }
}

/// 旧几何（flat 路径专用，逐像素必须与历史一致）。
///
/// [ramp] 为真时改走 [_drawHairRatio]：ramp 路径（内置皮肤全部走这条）按
/// 真人皮肤的实测覆盖率画，flat 路径保持历史像素不变。
void _drawHair(PixelBuffer b, String style, ui.Color hair,
    {bool ramp = false, double length = 0, double volume = 0}) {
  if (style == 'none') return;
  if (ramp) {
    _drawHairRatio(b, style, hair, length: length, volume: volume);
    return;
  }

  // 发色多派生一阶暗色，只在**顶面 / 后脑**用，正面一律不用：
  // 正面 8×8 里的暗阶会被限色压回主色（白做），而顶面和后脑本来就整块同色，
  // 加一阶正好给「发髻 / 中脊 / 发束结」一个轮廓，俯视和背视才有结构。
  final deep = PixelBuffer.darken(hair, 0.72);

  // —— 正面 (8,8)：只用 row 8 与最外两列，眼睛/眉/嘴的行一律不碰 ——
  switch (style) {
    case 'short':
      b.fill(8, 8, 8, 1, hair);
      b.fill(8, 9, 1, 2, hair);
      b.fill(15, 9, 1, 2, hair);
      break;
    case 'swept':
      // flat 路径没有 ramp 的 front=0 概念，退化成「背头」：额头中间留空，
      // 只压两侧鬓角。保证旧 shading 下也不会变成光头。
      b.fill(8, 9, 1, 2, hair);
      b.fill(15, 9, 1, 2, hair);
      break;
    case 'spiky':
      b.fill(8, 8, 8, 1, hair);
      for (final x in [9, 11, 13]) {
        b.set(x, 9, hair);
      }
      b.fill(8, 9, 1, 3, hair);
      b.fill(15, 9, 1, 3, hair);
      break;
    case 'bowl':
      // 齐刘海：发际线压到 row 9，读作少年/蘑菇头。
      b.fill(8, 8, 8, 2, hair);
      b.fill(8, 10, 1, 3, hair);
      b.fill(15, 10, 1, 3, hair);
      break;
    case 'long':
      // 长发：两鬓一路垂到下颌，正面只剩中间 6 列露脸。
      b.fill(8, 8, 8, 1, hair);
      b.fill(8, 9, 1, 7, hair);
      b.fill(15, 9, 1, 7, hair);
      break;
    case 'slick':
      // 背头：发际线高、只留一侧分缝。
      b.fill(9, 8, 6, 1, hair);
      b.fill(14, 9, 2, 1, hair);
      b.fill(8, 9, 1, 2, hair);
      break;
    case 'mohawk':
      // 莫西干：正面只有中轴 2 列立起来，两侧发际线退成一格——
      // 正面的「额头露出多少」是它最好的区分点。
      b.fill(11, 8, 2, 2, hair);
      b.set(8, 8, hair);
      b.set(15, 8, hair);
      break;
    case 'bun':
      // 发髻：正面刻意最干净（整行发际线 + 两鬓各 1 格），
      // 差异全放在顶面那团和后脑，俯视/背视才看得出来。
      b.fill(8, 8, 8, 1, hair);
      b.fill(8, 9, 1, 1, hair);
      b.fill(15, 9, 1, 1, hair);
      break;
    case 'twintail':
      // 双马尾：正面同 bun，两鬓多压 1 行；马尾在两侧面和顶面后方。
      b.fill(8, 8, 8, 1, hair);
      b.fill(8, 9, 1, 2, hair);
      b.fill(15, 9, 1, 2, hair);
      break;
    case 'part':
    case 'partR':
    case 'curtain':
    case 'wispy':
    case 'messy':
    case 'longpart':
    case 'longpartR':
    case 'ponytail':
      // 非齐刘海一组：逐列高度只在 ramp 路径精确，flat 路径退化成同一张阶梯，
      // 但保证旧 shading 下不会变成光头（历史像素不受影响，新档位此前不存在）。
      const flatCols = <String, List<int>>{
        'part': [1, 1, 1, 2, 2, 2, 3, 3],
        'partR': [3, 3, 2, 2, 2, 1, 1, 1],
        'curtain': [3, 3, 2, 1, 1, 2, 3, 3],
        'wispy': [2, 3, 2, 2, 3, 2, 2, 3],
        'messy': [3, 2, 3, 1, 3, 2, 1, 3],
        'longpart': [1, 1, 1, 2, 2, 2, 3, 3],
        'longpartR': [3, 3, 2, 2, 2, 1, 1, 1],
        'ponytail': [1, 1, 2, 2, 2, 2, 1, 1],
      };
      final fc = flatCols[style] ?? const [1, 4, 8];
      for (var i = 0; i < 8; i++) {
        b.fill(8 + i, 8, 1, fc[i], hair);
      }
      break;
  }

  // —— 后脑 (24,8)：盖到第几行决定「后脑勺有多长」 ——
  switch (style) {
    case 'short':
      b.fill(24, 8, 8, 5, hair);
      break;
    case 'spiky':
      b.fill(24, 8, 8, 5, hair);
      for (final x in [25, 27, 29, 31]) {
        b.set(x, 13, hair);
      }
      break;
    case 'bowl':
      b.fill(24, 8, 8, 6, hair);
      break;
    case 'long':
      b.fill(24, 8, 8, 8, hair);
      break;
    case 'slick':
      b.fill(24, 8, 8, 4, hair);
      break;
    case 'mohawk':
      // 后脑只到第 3 行，中脊继续向下延伸成一条竖带。
      b.fill(24, 8, 8, 3, hair);
      b.fill(27, 11, 2, 5, hair);
      break;
    case 'bun':
      // 后脑短，发髻在后脑偏下处结成一团。
      b.fill(24, 8, 8, 3, hair);
      b.fill(26, 11, 4, 4, deep);
      b.fill(27, 12, 2, 2, hair);
      break;
    case 'twintail':
      // 后脑长，底部两侧各结一个发束。
      b.fill(24, 8, 8, 6, hair);
      b.fill(24, 13, 2, 3, deep);
      b.fill(30, 13, 2, 3, deep);
      break;
    case 'part':
    case 'partR':
    case 'curtain':
    case 'wispy':
    case 'messy':
    case 'ponytail':
      b.fill(24, 8, 8, 5, hair);
      break;
    case 'longpart':
    case 'longpartR':
      b.fill(24, 8, 8, 8, hair);
      break;
  }

  // —— 两侧 (0,8) (16,8)：鬓角高度 ——
  const sideRows = {
    'short': 2,
    'spiky': 2,
    'bowl': 3,
    'long': 6,
    'slick': 2,
    'mohawk': 1,
    'bun': 2,
    'twintail': 3,
    'part': 3,
    'partR': 3,
    'curtain': 4,
    'wispy': 3,
    'messy': 3,
    'longpart': 7,
    'longpartR': 7,
    'ponytail': 2,
  };
  final rows = sideRows[style] ?? 2;
  for (final sx in [0, 16]) {
    b.fill(sx, 8, 8, rows, hair);
  }
  // 双马尾：两侧面靠后的 2 列继续往下垂，侧面看是一条马尾。
  if (style == 'twintail') {
    for (final sx in [0, 16]) {
      b.fill(sx + 6, 8 + rows, 2, 8 - rows, hair);
    }
  }

  // —— 顶面 (8,0)：俯视看到的是发顶，整块铺 ——
  //
  // 不铺满会让没铺到的格子露出皮肤色，读成「秃顶」，所以底一律铺满，
  // 靠暗阶在同一块上画出中脊 / 发髻 / 发束的位置。
  b.fill(8, 0, 8, 8, hair);
  switch (style) {
    case 'longpart':
    case 'longpartR':
      b.fill(8, 6, 8, 2, deep);
      break;
    case 'ponytail':
      b.fill(11, 3, 2, 5, deep);
      break;
    case 'mohawk':
      b.fill(11, 0, 2, 8, deep);
      break;
    case 'bun':
      b.fill(10, 2, 4, 4, deep);
      b.fill(11, 3, 2, 2, hair);
      break;
    case 'twintail':
      b.fill(8, 6, 2, 2, deep);
      b.fill(14, 6, 2, 2, deep);
      break;
    case 'long':
      b.fill(8, 6, 8, 2, deep);
      break;
  }
}

/// 面罩：half = 遮下半张脸（row 13–15），eyes = 眼部护目带（row 10–12）。
///
/// eyes 型必须**画完再把眼睛掏出来**：整块压成面罩色后，8×8 的脸就没有任何
/// 视觉锚点，远看是一块黑带（实测第一版就是这样，十张里有三张整张脸读不出
/// 五官）。所以这里在面罩上重画一道窄眼槽，读作「护目镜」而不是「糊住了」。
void _drawMask(PixelBuffer b, String style, ui.Color mask,
    {ui.Color? eyeColor, ui.Color trim = const ui.Color(0xFF303030)}) {
  if (style == 'half') {
    // 只压 row 14–15（嘴与下颌）：压到 row 13 会连鼻影一起吃掉，8×8 的脸
    // 一下少掉 3 行，实测读成「整张脸糊住」。
    b.fill(8, 14, 8, 2, mask);
    return;
  }
  if (style == 'eyes') {
    // 眼部护目带压 2 行（row 10–11），再把眼槽掏出来：
    // 压 3 行时脸的上半部分全黑，远看没有五官。
    b.fill(8, 10, 8, 2, mask);
    if (eyeColor != null) {
      for (final ex0 in [1, 5]) {
        b.fill(8 + ex0, 11, 2, 1, eyeColor);
      }
    }
  }
}
