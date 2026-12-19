part of 'pixel_skin_painter.dart';

/// 全部 72 个 UV 面（内层 36 + 外层 36）的矩形，供整图 pass 遍历。
List<List<int>> _allFaceRects() {
  final out = <List<int>>[];
  for (final block in [kBaseBlocks, kOuterBlocks]) {
    for (final v in block.values) {
      final f = _OuterFaces(v[0], v[1], v[2], v[3], v[4]);
      out.add([f.topX, f.y, f.w, f.d]); // 顶
      out.add([f.topX + f.w, f.y, f.w, f.d]); // 底
      out.add([f.x, f.sideY, f.d, f.h]); // 右
      out.add([f.frontX, f.sideY, f.w, f.h]); // 正
      out.add([f.leftX, f.sideY, f.d, f.h]); // 左
      out.add([f.backX, f.sideY, f.w, f.h]); // 背
    }
  }
  return out;
}

/// 一个面的矩形 + 面内允许的最大色数。
class _FaceSpan {
  const _FaceSpan(this.x, this.y, this.w, this.h, this.limit);

  final int x, y, w, h;

  /// 该面色数上限；0 表示不做限制（结构复杂的面）。
  final int limit;
}

/// 面内限色：把每个面收敛到最多 [limit] 个代表色，超出的像素吸附到最近的
/// 代表色上。
///
/// 为什么需要这一步（这是从同类工具 SkinForge 借来的核心思路）：
///
/// 我们的色阶 + 噪声 + 描边链路会把一张皮肤的色数推到 550–640，而实测一张
/// 好看的参考皮肤只有 56 色——比我们少一个数量级。结论是「好看靠的是克制，
/// 不是精细」。我们此前只能靠手工调配方里的 hex 值（`apply_restrained_palette`）
/// 来控制，但那只管输入，管不了渲染层产出的色数：五阶色阶 × 横向渐变 ×
/// 噪声抖动，每个面自然滚出几十种颜色。
///
/// **关键教训：逐面限色是不够的。** 最初的做法是给 28 个面各自限 4–6 色，
/// 每面确实都收敛了，可全图仍有 128 色——因为 28 个面各自独立挑代表色，
/// 每个面贡献 4–6 个互不相同的颜色，加起来就是上百种。逐面限色管得住
/// 「一个面花了」，管不住「整张皮肤花了」。
///
/// 所以现在分两步：
/// 1. **全局限色**：先按整张皮肤统计频次，挑出总共 [limit] 个代表色；
/// 2. **面内钳制**：再逐面检查，某面超限时把该面内频次最低的颜色吸到
///    该面已有代表色上（防止单个面因为图案/徽记自己滚出二十色）。
///
/// 第 1 步是主力，它才是真正把「56 色 vs 550 色」这个差距关掉的环节。
void _limitColorsPerFace(PixelBuffer b, int limit, SkinRecipe r) {
  // —— 第 1 步：全局限色 ——
  _limitGlobal(b, limit, r);

  // —— 第 2 步：面内钳制 ——
  final faces = _faceSpansFor(limit);
  for (final f in faces) {
    if (f.limit <= 0) continue;
    _limitRect(b, f, r);
  }
}

/// 全局限色：整张皮肤共用一套代表色。
///
/// 为什么这条才是主力：色数膨胀的本质不是「某个面花了」，而是「每个面都
/// 自己有一套近似色」。布料在躯干正面是 #8B3A2E，在袖子上因为噪声偏移成了
/// #8C3B2F、#8A392D……肉眼看是同一个颜色，色数表里却是三个。全局限色把
/// 它们吸到同一个代表色上，色数这才真正降下来。
///
/// 挑代表色的方法是「按频次 + 保证色距」：
/// - 频次高的是主色与它的主要明暗阶（该保留）；
/// - 但只看频次会挑出一堆「同一颜色的微差」，所以每挑一个就检查它与已挑
///   颜色的色距，太近就跳过——这样 [limit] 个名额才花在真正不同的颜色上。
void _limitGlobal(PixelBuffer b, int limit, SkinRecipe r) {
  // —— 名额放宽 ——
  //
  // 配额（配方 colorLimit，默认 22）和色距闸门是两道串联的门，只放一道没用：
  //   * 只放闸门（260 → 130）：频次补满那一步会把候选压回高频色，实测躯干
  //     色数反而从 12.3 掉到 11.2；
  //   * 只放名额（22 → 32）：闸门照样把相邻色阶并掉，实测只从 22 到 24。
  // 所以两个一起放：名额 ×2，闸门 260 → 110。目标是把躯干 11.7 拉到真人 17 附近。
  //
  // 只对 ramp 模式放宽。flat 是「刻意少色」的平涂档（shading != 'ramp'），
  // 名额一起放会把它的色数从 10 抬到 34，等于把 flat 变成「没有色阶的 ramp」，
  // 那两档就没有区别了（skin_shading_ramp_test 的 <20 断言就是守这条）。
  if (r.shading == 'ramp') {
    limit = (limit * 2.0).round();
  }
  // 统计整张皮肤的颜色频次（含叠加层，但排除 detailed 眼睛）。
  //
  // 脸部（8..15 × 8..15）**不参与**这里的统计：它只有 64 个像素，频次永远
  // 排不进前 N 名，于是眉毛/瞳孔/疤痕这些 ±0.15 的微差会被并进某一个代表色，
  // 整张脸糊成「一条浅色竖列 + 一枚十字」。脸单独走下面的局部限色。
  final exempt = _eyeExemptPixels(r, b);
  final faceIdx = <int>{};
  for (var y = 8; y < 16; y++) {
    for (var x = 8; x < 16; x++) {
      faceIdx.add(y * b.size + x);
    }
  }
  final counts = <int, int>{};
  final owned = <int>[];
  for (var y = 0; y < b.height; y++) {
    for (var x = 0; x < b.size; x++) {
      final idx = y * b.size + x;
      if (exempt.contains(idx) || faceIdx.contains(idx)) continue;
      final c = b.get(x, y);
      if (c == null) continue;
      final v = c.toARGB32();
      if (((v >> 24) & 0xFF) < 200) continue;
      counts[v] = (counts[v] ?? 0) + 1;
      owned.add(idx);
    }
  }
  // 色数没超就不动，避免无谓改写。
  if (counts.length <= limit) {
    _limitFace(b, faceIdx);
    return;
  }

  // —— 稳定排序：频次分档降序，同档按 ARGB 升序 ——
  //
  // 原来只按频次排，频次相同/相近时顺序由 Map 的插入顺序（也就是某个颜色
  // 第一次出现的位置）决定。上游任何微小改动（噪声幅度、色阶档数）都会让
  // 两个近似色的频次互有胜负，进而把「谁进代表色、谁被吸走」整组翻掉——
  // 实测这一条会让 0.5%~9% 的像素整块换色，最大通道差 224。表现就是
  // 「改一点东西，某件衣服整体变色」，不可控也不可复现。
  //
  // 两步把它钉住：
  // 1. 频次先量化成档（一档 ≈ 总不透明像素的 1/512），档内用 ARGB 定序，
  //    于是「37 vs 36」这种抖动不会改变顺序，只有真正差一档以上才换位；
  // 2. 收尾再丢掉「选上了但几乎没人用」的代表色（见下方 prune），避免某个
  //    边界代表色把一整片像素拖到一个色相很远的位置上。
  final totalPx = owned.length;
  final step = (totalPx / 512).clamp(1, 1 << 20);
  final reps = counts.entries.toList()
    ..sort((a, b2) {
      final qa = (a.value / step).round();
      final qb = (b2.value / step).round();
      if (qa != qb) return qb.compareTo(qa);
      return a.key.compareTo(b2.key); // 档内定序，跨平台一致
    });

  // 挑代表色：频次降序，但要求与已挑颜色的色距足够远。
  final chosen = <ui.Color>[];
  // 最小色距阈值：明度尺度上约等同于「两阶色阶之间的差」。
  // 太小会把相邻色阶也保留下来（等于没限色），太大会把明暗层次一起削平。
  // 可用 setMinColorDist 注入扫参；默认见 kSkinMinColorDist。
  final minDist = _minColorDist;
  for (final e in reps) {
    if (chosen.length >= limit) break;
    final c = ui.Color(e.key);
    final tooClose =
        chosen.any((k) => _colorDistanceSq(k, c) < minDist);
    if (tooClose) continue;
    chosen.add(c);
  }
  // 色距卡太严导致名额没用满时，按频次补满——总比留下上百种杂色好。
  if (chosen.length < limit) {
    for (final e in reps) {
      if (chosen.length >= limit) break;
      final c = ui.Color(e.key);
      if (chosen.any((k) => k.toARGB32() == c.toARGB32())) continue;
      chosen.add(c);
    }
  }
  if (chosen.isEmpty) return;

  // —— 修剪：把「占不到 0.6% 像素」的代表色撤掉，交给最近的邻居 ——
  //
  // 起因就是上面那段：如果某个代表色是靠频次排序刚好挤进前 limit 名，
  // 它往往只覆盖几十个像素，却把附近一整片「色相接近但明度差一档」的像素
  // 从原来的代表色手里抢走，肉眼就是「这块布换个颜色」。撤掉这种空头代表，
  // 换个稳健的代表色接手，跳变就退化成「相邻色阶微调」。
  final minShare = (totalPx * 0.006).round().clamp(4, 1 << 20);
  var pruned = true;
  while (pruned && chosen.length > 3) {
    pruned = false;
    final tally = List<int>.filled(chosen.length, 0);
    for (final idx in owned) {
      final x = idx % b.size;
      final y = idx ~/ b.size;
      final cur = b.get(x, y);
      if (cur == null) continue;
      var bi = 0;
      var bd = double.infinity;
      for (var i = 0; i < chosen.length; i++) {
        final d = _colorDistanceSq(chosen[i], cur);
        if (d < bd) {
          bd = d;
          bi = i;
        }
      }
      tally[bi]++;
    }
    var worst = -1;
    var worstN = minShare;
    for (var i = 0; i < tally.length; i++) {
      if (tally[i] < worstN) {
        worstN = tally[i];
        worst = i;
      }
    }
    if (worst >= 0) {
      chosen.removeAt(worst);
      pruned = true;
    }
  }

  // 逐像素吸附到最近的代表色。
  for (final idx in owned) {
    final x = idx % b.size;
    final y = idx ~/ b.size;
    final cur = b.get(x, y);
    if (cur == null) continue;
    final cv = cur.toARGB32();
    if (chosen.any((c) => c.toARGB32() == cv)) continue;
    ui.Color? best;
    var bestD = double.infinity;
    for (final c in chosen) {
      final d = _colorDistanceSq(c, cur);
      if (d < bestD) {
        bestD = d;
        best = c;
      }
    }
    if (best != null) b.set(x, y, best);
  }

  // 全局收敛之后再单独收脸：脸用自己的一套代表色，不复用机身色板。
  _limitFace(b, faceIdx);
}

/// 脸部局部限色：脸只有 64 个像素，明度差 0.15 的眉毛/瞳孔/疤痕在全局限色
/// 里活不下来。这里给脸单独一套代表色（上限 [kFacePaletteMax]），色距阈值
/// 比全局细一档——脸内本来就该有更多层次，但仍然会收敛，不会退回几百色。
const int kFacePaletteMax = 16;

void _limitFace(PixelBuffer b, Set<int> faceIdx) {
  final counts = <int, int>{};
  for (final idx in faceIdx) {
    final c = b.get(idx % b.size, idx ~/ b.size);
    if (c == null) continue;
    final v = c.toARGB32();
    if (((v >> 24) & 0xFF) < 200) continue;
    counts[v] = (counts[v] ?? 0) + 1;
  }
  if (counts.length <= kFacePaletteMax) return;

  final reps = counts.entries.toList()
    ..sort((a, b2) {
      if (a.value != b2.value) return b2.value.compareTo(a.value);
      return a.key.compareTo(b2.key);
    });
  // 脸部的色距阈值取全局的四分之一：脸内的层次是「结构」而不是「噪声」。
  final minDist = _minColorDist / 4;
  final chosen = <ui.Color>[];
  for (final e in reps) {
    if (chosen.length >= kFacePaletteMax) break;
    final c = ui.Color(e.key);
    if (chosen.any((k) => _colorDistanceSq(k, c) < minDist)) continue;
    chosen.add(c);
  }
  if (chosen.isEmpty) return;

  for (final idx in faceIdx) {
    final x = idx % b.size;
    final y = idx ~/ b.size;
    final cur = b.get(x, y);
    if (cur == null) continue;
    final cv = cur.toARGB32();
    if (chosen.any((c) => c.toARGB32() == cv)) continue;
    ui.Color? best;
    var bestD = double.infinity;
    for (final c in chosen) {
      final d = _colorDistanceSq(c, cur);
      if (d < bestD) {
        bestD = d;
        best = c;
      }
    }
    if (best != null) b.set(x, y, best);
  }
}

/// detailed 眼睛占据的像素下标集合，限色时豁免。
///
/// 四档明度（上睫毛 / 眼睑高光 / 虹膜 / 下眼睑）是刻意的结构设计，明度差
/// 很小，全局限色会把它压成一两档，眼睛立刻失去神态。这是唯一需要保护的
/// 特例，因为它「看着像噪声、实际上是结构」。
Set<int> _eyeExemptPixels(SkinRecipe r, PixelBuffer b) {
  if (r.head.eyeStyle != 'detailed') return const {};
  final s = <int>{};
  for (var y = 10; y <= 13; y++) {
    for (var x = 9; x <= 14; x++) {
      s.add(y * b.size + x);
    }
  }
  return s;
}

/// 标准人形 UV 的六个面 × 各面允许色数上限。
///
/// 上限按「面的大小」和「该面承载的信息量」分别给：
/// - 8×8 的头正面和 8×12 的躯干正面是视觉焦点，信息多（脸、徽记、腰带），
///   上限给到 [limit]；
/// - 4×12 的四肢面窄，只是布料或皮肤，上限压到 [limit] 的六成——这是色数
///   膨胀最严重的地方（一块 4×12 的布料能滚出 40 多种近似色）；
/// - 头部的顶/背/底四块与躯干侧面同理。
///
/// **叠加层（hat / jacket / sleeve / pants）也在其中，而且是色数膨胀的大头。**
/// 这是实测发现的：只限基础层 28 个面时，每面都已收敛到 4–6 色，全图却仍有
/// 128 色——因为 6 个叠加块 × 6 面 = 36 个面完全没被覆盖。叠加层同样是
/// `fillShaded` + 噪声，色数膨胀机制相同，必须一起限。
///
/// 上限给 [limit] 而不是 limb：叠加层通常只承载一种材质（一件外套、一条裤子），
/// 信息量比基础层少，但它是**整块同色**，一旦限得太狠会把衣摆、袖口的明暗
/// 分界一起抹平，反而更平。所以给满 [limit]。
List<_FaceSpan> _faceSpansFor(int limit) {
  final limb = (limit * 0.6).round().clamp(3, limit);
  final spans = <_FaceSpan>[
    // 头部：正面 / 背面 / 右 / 左（8×8）
    _FaceSpan(8, 8, 8, 8, limit),
    _FaceSpan(24, 8, 8, 8, limit),
    _FaceSpan(0, 8, 8, 8, limb),
    _FaceSpan(16, 8, 8, 8, limb),
    // 头部顶 / 底（8×8，通常只是发顶或肤色，压更狠）
    _FaceSpan(8, 0, 8, 8, limb),
    _FaceSpan(16, 0, 8, 8, limb),
    // 躯干：正面 / 背面（8×12）与两侧（4×12）
    _FaceSpan(20, 20, 8, 12, limit),
    _FaceSpan(32, 20, 8, 12, limit),
    _FaceSpan(16, 20, 4, 12, limb),
    _FaceSpan(28, 20, 4, 12, limb),
    // 躯干顶 / 底（8×4）
    _FaceSpan(20, 16, 8, 4, limb),
    _FaceSpan(28, 16, 8, 4, limb),
    // 右臂：正面 / 背面（4×12）与两侧（4×12）
    _FaceSpan(44, 20, 4, 12, limb),
    _FaceSpan(52, 20, 4, 12, limb),
    _FaceSpan(40, 20, 4, 12, limb),
    _FaceSpan(48, 20, 4, 12, limb),
    // 左臂：正面 / 背面 / 两侧（左臂列布局在 (36,52) 起）
    _FaceSpan(36, 52, 4, 12, limb),
    _FaceSpan(44, 52, 4, 12, limb),
    _FaceSpan(32, 52, 4, 12, limb),
    _FaceSpan(40, 52, 4, 12, limb),
    // 右腿
    _FaceSpan(4, 20, 4, 12, limb),
    _FaceSpan(12, 20, 4, 12, limb),
    _FaceSpan(0, 20, 4, 12, limb),
    _FaceSpan(8, 20, 4, 12, limb),
    // 左腿
    _FaceSpan(20, 52, 4, 12, limb),
    _FaceSpan(28, 52, 4, 12, limb),
    _FaceSpan(16, 52, 4, 12, limb),
    _FaceSpan(24, 52, 4, 12, limb),
  ];

  // 叠加层：按 kOuterBlocks 的块定义推出 6 面矩形，整块 36 面全补上。
  //
  // 叠加层可能在配方里关闭（hat / jacket / sleeves / pants 为 none），那时
  // 这些区域全透明，_limitRect 收集不到像素会直接返回，不会有副作用。
  for (final part in kOuterBlocks.keys) {
    final f = _faces(part);
    spans.addAll([
      _FaceSpan(f.topX, f.y, f.w, f.d, limit), // 顶
      _FaceSpan(f.topX + f.w, f.y, f.w, f.d, limit), // 底
      _FaceSpan(f.x, f.sideY, f.d, f.h, limit), // 右
      _FaceSpan(f.frontX, f.sideY, f.w, f.h, limit), // 正
      _FaceSpan(f.leftX, f.sideY, f.d, f.h, limit), // 左
      _FaceSpan(f.backX, f.sideY, f.w, f.h, limit), // 背
    ]);
  }
  return spans;
}

/// 把一块矩形内的色数收敛到最多 [f.limit] 个。
void _limitRect(PixelBuffer b, _FaceSpan f, SkinRecipe r) {
  // 收集该面所有不透明像素的颜色，统计频次。
  final counts = <int, int>{};
  final pixels = <int>[]; // 压平下标
  for (var y = f.y; y < f.y + f.h; y++) {
    for (var x = f.x; x < f.x + f.w; x++) {
      final c = b.get(x, y);
      if (c == null) continue;
      final v = c.toARGB32();
      if (((v >> 24) & 0xFF) < 200) continue;
      counts[v] = (counts[v] ?? 0) + 1;
      pixels.add(y * b.size + x);
    }
  }
  if (counts.length <= f.limit) return;

  // 挑代表色：按频次降序取前 f.limit 个。
  //
  // 为什么按频次而不是按明度分桶：频次高的通常是主色与它的大面积明暗阶，
  // 正是「该保留下来的层次」；出现一两次的颜色基本是噪声抖动的边角料。
  // 这个方法天然把噪声吸掉、把结构留住，不需要单独识别「哪个是噪声」。
  final reps = counts.entries.toList()
    ..sort((a, b2) => b2.value.compareTo(a.value));
  final chosen = <ui.Color>[];
  for (var i = 0; i < f.limit && i < reps.length; i++) {
    chosen.add(ui.Color(reps[i].key));
  }

  // 眼睛豁免：detailed 眼睛的四档是刻意设计的结构，不能被吸附压平。
  // 判定用「该面内是否存在 detailed 眼睛」——只有头部正面那一块会命中。
  final eyePixels = <int>{};
  if (f.x == 8 && f.y == 8 && r.head.eyeStyle == 'detailed') {
    for (var y = 10; y <= 13; y++) {
      for (var x = 9; x <= 14; x++) {
        eyePixels.add(y * b.size + x);
      }
    }
  }

  // 逐像素吸附到最近的代表色（按 RGB 欧氏距离，权重与 _lumOf 一致地偏向绿）。
  for (final idx in pixels) {
    if (eyePixels.contains(idx)) continue;
    final x = idx % b.size;
    final y = idx ~/ b.size;
    final cur = b.get(x, y);
    if (cur == null) continue;
    final cv = cur.toARGB32();
    // 本来就在代表色集合里，不用动。
    if (chosen.any((c) => c.toARGB32() == cv)) continue;
    ui.Color? best;
    var bestD = double.infinity;
    for (final c in chosen) {
      final d = _colorDistanceSq(c, cur);
      if (d < bestD) {
        bestD = d;
        best = c;
      }
    }
    if (best != null) b.set(x, y, best);
  }
}

/// 两个颜色的加权平方距离（人眼对绿更敏感，权重同 _lumOf）。
double _colorDistanceSq(ui.Color a, ui.Color b) {
  final av = a.toARGB32();
  final bv = b.toARGB32();
  final dr = (((av >> 16) & 0xFF) - ((bv >> 16) & 0xFF)) * 0.299;
  final dg = (((av >> 8) & 0xFF) - ((bv >> 8) & 0xFF)) * 0.587;
  final db = ((av & 0xFF) - (bv & 0xFF)) * 0.114;
  return dr * dr + dg * dg + db * db;
}

/// 眼睛相对脸部要有明度落差，否则远看就是两个看不见的点。
///
/// 抽成独立函数是为了让「描边后重画 detailed 眼睛」也能拿到同一个值——
/// 抽之前它是 _drawHead 的局部变量，重画时只能拿配方原始色，两处不一致。
/// 判定依据必须是脸部的实际像素明度（b 里已经画好的脸），不能用配方色。
ui.Color _adaptiveEyeColor(PixelBuffer b, ui.Color eye, bool rampMode) {
  if (!rampMode) return eye;
  final faceLum = _regionLum(b, 8, 8, 8, 3);
  final eyeLum = _lumOf(eye);
  if (faceLum >= 0 && (eyeLum - faceLum).abs() < 0.12) {
    return faceLum > 0.45
        ? PixelBuffer.darken(eye, 0.55)
        : PixelBuffer.lighten(eye, 0.35);
  }
  return eye;
}

/// 描边之后重画 detailed 眼睛，抹掉描边在眼睛内部留下的黑格。
///
/// 为什么需要这一步：_strokeSeams 按「相邻明度差 > 0.34」描边，而 detailed
/// 眼睛的四档明度（睫毛 / 眼睑高光 / 虹膜 / 瞳孔）每一档都超过阈值，
/// 会被逐格描黑。那些阶梯是眼睛内部结构，不是材质交界。
///
/// 这里用与 _drawEyes 完全相同的绘制序列重画一遍，确保像素一致；
/// 脸底色取自 b 中已画好的区域，眼睛色走 _adaptiveEyeColor 保持同步。
void _repaintDetailedEyesAfterStroke(PixelBuffer b, SkinRecipe r) {
  // 从只认 detailed 扩到全部「有内部结构的眼型」：lidded / upturn / narrow /
  // dot / oval 同样是 1–3 行的阶梯结构，描边 pass 一样会把它们的眼睑明暗差
  // 判成材质交界逐格描黑。之前只有 detailed 在被重画，其余眼型的眼睑线
  // 会随时间被吃掉一半——这也是「换眼型看不出来」的隐藏原因之一。
  const structured = {
    'detailed',
    'lidded',
    'upturn',
    'narrow',
    'dot',
    'oval',
  };
  if (!structured.contains(r.head.eyeStyle)) return;
  if (r.shading != 'ramp') return;
  final eye = _adaptiveEyeColor(b, r.color(r.head.eye) ?? const ui.Color(0xFF141418), true);
  final trim = r.color('trim') ?? const ui.Color(0xFF141418);

  // 异色瞳与瞳孔样式必须原样带上，否则这里会用「单色 + 无瞳孔」重画一遍，
  // 把 `_drawHead` 里刚画好的异色瞳直接抹掉。这个函数是本项目最容易漏改的
  // 地方之一：它是一条「重画序列」，凡是影响眼睛外观的新字段都必须同步到这里。
  final hetL0 = r.color(r.head.eyeColorL);
  final hetR0 = r.color(r.head.eyeColorR);
  ui.Color? hetL, hetR;
  if (hetL0 != null && hetR0 != null && hetL0 != hetR0) {
    hetL = _adaptiveEyeColor(b, hetL0, true);
    hetR = _adaptiveEyeColor(b, hetR0, true);
    if (hetL == hetR) {
      hetL = null;
      hetR = null;
    }
  }
  _drawEyes(b, r.head.eyeStyle, eye, trim,
      pupilStyle: r.head.pupilStyle, eyeL: hetL, eyeR: hetR, seed: _eyeSeed(r));

  // 眼型轮廓同理：它在 `_drawHead` 里画在眉毛之后，这里重画眼睛之后必须
  // 再补一次，否则半个字段都不生效（实测 eyeShape 全部变体最终像素与 auto
  // 完全一致——就是被这个函数抹掉的）。
  _applyEyeShape(b, r, eye, hetL, hetR);
}

/// 在给定的矩形区间 [x, y, w, h] 内描材质交界暗边。
///
/// 判断依据是「左右相邻两个不透明像素的明度差 > [threshold]」，只在交界
/// 右侧那个像素描边——两侧都描会变成 2px 黑边，像素皮肤上显得脏。只做
/// 水平方向检测是有意的：竖向材质交界（腰带、靴口）本身就是横条，水平
/// 检测已能抓到它们的上下边缘，再加竖向检测会让同一条边被描两次。
///
/// 阈值必须按着色模式区分：
/// - flat 模式每个材质只有一个色值，材质之间的差通常 > 0.2，用 0.18 合适；
/// - ramp 模式材质内部本身就横跨 0.62–1.32 五阶，同材质相邻阶的差就能到
///   0.15 以上（尤其带纹样的地方），沿用 0.18 会把大片色阶误判成材质交界，
///   把整块区域描成一片黑——曾经整张「身体正面」被描成纯色 #0a090e。
///   所以 ramp 下阈值抬到 0.34，只抓真正跨材质的强对比（布料 vs 腰带）。
///
/// 采集与写入必须分成两遍扫描：
/// 描边色本身极暗（trim 再压 0.55）。如果边判断边写，刚描过的那个像素就会
/// 成为右侧像素的新「左邻」——它比任何材质都暗，下一列必然再次超过阈值，
/// 黑边于是从左到右连锁扩散，整块区域被刷成纯黑。astro-boy-frame 就是这样
/// 整张脸变成 #0a090e、偏离度掉到 0.02 的（眼睛连同脸部一起被吃掉）。
/// 先收集所有该描的位置、最后统一写入，判断基准就永远是原始像素。
void _strokeSeams(
  PixelBuffer b,
  List<List<int>> spans, {
  ui.Color? trim,
  double threshold = 0.18,
  List<List<int>> exclude = const [],
}) {
  final t = trim ?? const ui.Color(0xFF141418);
  final edge = PixelBuffer.darken(t, 0.55);

  double lum(int rr, int gg, int bb) =>
      (0.299 * rr + 0.587 * gg + 0.114 * bb) / 255;

  final hits = <int>[]; // 压平的像素下标，最后统一写

  bool excluded(int x, int y) {
    for (final r in exclude) {
      if (x >= r[0] && x < r[0] + r[2] && y >= r[1] && y < r[1] + r[3]) {
        return true;
      }
    }
    return false;
  }

  void edgeAt(int x, int y) {
    if (excluded(x, y)) return;
    final cur = b.get(x, y);
    if (cur == null) return;
    final cv = cur.toARGB32();
    if (((cv >> 24) & 0xFF) < 200) return;
    final left = b.get(x - 1, y);
    if (left == null) return;
    final lv = left.toARGB32();
    if (((lv >> 24) & 0xFF) < 200) return;
    final d = (lum((cv >> 16) & 0xFF, (cv >> 8) & 0xFF, cv & 0xFF) -
            lum((lv >> 16) & 0xFF, (lv >> 8) & 0xFF, lv & 0xFF))
        .abs();
    if (d > threshold) hits.add(y * b.size + x);
  }

  for (final s in spans) {
    for (var y = s[1]; y < s[1] + s[3]; y++) {
      for (var x = s[0] + 1; x < s[0] + s[2]; x++) {
        edgeAt(x, y);
      }
    }
  }

  for (final idx in hits) {
    b.set(idx % b.size, idx ~/ b.size, edge);
  }
}
