part of 'recipe_generator.dart';

/// 兼容旧名：只做花纹色自动选取（不含恒定字段注入）。
///
/// 保留是因为已有单测与调用点提到这个名字；新代码请用 [normalizeRenderFields]。
SkinRecipe autoPickPatternColors(SkinRecipe r) {
  final json = r.toJson();
  for (final part in ['body', 'arms', 'legs']) {
    final map = json[part] as Map<String, dynamic>;
    if ((map['pattern'] as String? ?? 'none') == 'none') continue;
    final baseName = map['base'] as String? ?? 'base';
    final picked = pickPatternColorName(
      r.palette,
      baseName: baseName,
      current: map['patternColor'] as String? ?? 'accent',
    );
    map['patternColor'] = picked;
  }
  return SkinRecipe.fromJson(json);
}

/// 按区分度从调色板里挑花纹色，返回**色名**（不返回 hex，便于日志阅读）。
///
/// [baseName] 是部位的底色色名；解析不到就退回 [current] 原值。
/// 所有候选项都区分不出时同样退回 [current]，保证「至少不会更差」。
String pickPatternColorName(
  Map<String, String> palette, {
  required String baseName,
  String current = 'accent',
}) {
  // 语义上不适合做花纹色的键：肤色像裸露皮肤，眼色属于脸部。
  const candidates = ['accent', 'accent2', 'glow', 'light', 'trim', 'dark', 'hair'];

  final baseHex = palette[baseName] ?? palette['base'];
  if (baseHex == null) return current;

  var bestName = '';
  var bestScore = double.negativeInfinity;
  for (final name in candidates) {
    final hex = palette[name];
    if (hex == null || hex == baseHex) continue;
    final s = _patternContrastScore(baseHex, hex);
    if (s > bestScore) {
      bestScore = s;
      bestName = name;
    }
  }
  // 区分度不够（所有候选都糊在底色上）时保留原值，不要为了「自动」而降级。
  if (bestName.isEmpty || bestScore <= 0) return current;
  return bestName;
}

/// 花纹色区分度打分。返回 <=0 表示「看不出是花纹」或「不该当花纹」。
///
/// 三条判据，缺一条都会选出看着不对的颜色：
///
/// ① **可辨下限**：明度差 28 或色相差 25° 是肉眼在 4×12 窄面上还能分辨的
///    大致下限；两者都不达标直接淘汰，避免选出「和底色几乎一样」的花纹色。
///
/// ② **不能比底色暗太多**：花纹是叠在布面上的图案，不是破洞。实测
///    `Honey Cardigan`（底色亮土黄 #D9A44C）会选到 `trim` 极黑 #141418，
///    纯按明度差它能拿 236.8 分——但画出来是满身黑色格子，把开衫压成了
///    棋盘，实测可辨对比占比反而从 39.3% 掉到 34.4%。深色只允许比底色
///    暗到「仍是同一种布料」的程度，超过就淘汰。
///
/// ③ **同色相只靠明度差要打折**：那种组合读起来是「脏」而不是花纹。
double _patternContrastScore(String baseHex, String candHex) {
  // parseRecipeColor 自带 fallback（无效串 → 灰 #808080），不返回 null，
  // 所以不必判空。若两个 hex 都解析失败，它们会同时变成同一个灰，
  // 打分自然算出「无区分度」并淘汰候选，最终保留原值——是安全行为。
  final b = parseRecipeColor(baseHex);
  final c = parseRecipeColor(candHex);

  double lum(Color x) =>
      0.2126 * (x.r * 255) + 0.7152 * (x.g * 255) + 0.0722 * (x.b * 255);
  double sat(Color x) {
    final mx = [x.r, x.g, x.b].reduce((p, q) => p > q ? p : q);
    final mn = [x.r, x.g, x.b].reduce((p, q) => p < q ? p : q);
    return mx <= 0 ? 0 : (mx - mn) / mx;
  }

  double hue(Color x) {
    final mx = [x.r, x.g, x.b].reduce((p, q) => p > q ? p : q);
    final mn = [x.r, x.g, x.b].reduce((p, q) => p < q ? p : q);
    final d = mx - mn;
    if (d <= 0) return 0;
    final r = x.r * 255, g = x.g * 255, bl = x.b * 255;
    double h;
    if (mx == x.r) {
      h = 60 * (((g - bl) / (d * 255)) % 6);
    } else if (mx == x.g) {
      h = 60 * (((bl - r) / (d * 255)) + 2);
    } else {
      h = 60 * (((r - g) / (d * 255)) + 4);
    }
    return h < 0 ? h + 360 : h;
  }

  final lb = lum(b);
  final dlSigned = lum(c) - lb;
  final dl = dlSigned.abs();
  final hb = hue(b);
  final hc = hue(c);
  var dh = (hb - hc).abs();
  if (dh > 180) dh = 360 - dh;
  final sc = sat(c);

  if (dl < 28 && dh < 25) return -1;

  // 判据②：过暗的候选不当花纹。
  // 允许「往下走」的空间比「往上走」小——深色格子比浅色格子更容易读成
  // 破洞/描边，而浅色图案天然像布上的印花。相对亮度 -0.55 倍以内视为
  // 可接受（#D9A44C→#141418 是 -0.93 倍，会被这里拦掉）。
  if (dlSigned < 0 && lb > 0 && -dlSigned / lb > 0.55) return -1;

  var v = dl * 0.5 + dh * 1.0;
  // 判据③：同色相只靠明度差，打折。
  if (dh < 20) v *= 0.55;
  // 高饱和优先：花纹要跳出来。上限 30 分，避免压过明度/色相这两个主判据。
  v += sc * 30;
  return v;
}

/// 对外暴露花纹色打分，仅供离线审计脚本（`tools/skin_pattern_audit.dart` 等）
/// 诊断用。生产代码不要直接调——用 [normalizeRenderFields] 走完整流程。
double debugPatternScore(String baseHex, String candHex) =>
    _patternContrastScore(baseHex, candHex);

String _shadeHex(int argb, double factor) {
  final r = ((argb >> 16) & 0xFF) * factor;
  final g = ((argb >> 8) & 0xFF) * factor;
  final b = (argb & 0xFF) * factor;
  String h(num v) =>
      v.round().clamp(0, 255).toInt().toRadixString(16).padLeft(2, '0');
  return '#${h(r)}${h(g)}${h(b)}'.toUpperCase();
}

String _hexOf(int argb) =>
    '#${((argb >> 16) & 0xFF).toRadixString(16).padLeft(2, '0')}${((argb >> 8) & 0xFF).toRadixString(16).padLeft(2, '0')}${(argb & 0xFF).toRadixString(16).padLeft(2, '0')}'
        .toUpperCase();

/// 提亮主色；纯白等无法再亮时退回压暗版本，保证仍有层次。
String _liftHex(int argb) {
  final lifted = _shadeHex(argb, 1.22);
  return lifted == _hexOf(argb) ? _shadeHex(argb, 0.78) : lifted;
}
