import 'dart:math' as math;
import 'dart:ui' show Color;

import 'skin_recipe.dart';

/// 明度阶梯（ladder）的派生与审计。
///
/// **为什么是派生而不是配方字段**：提示词里的 `ladder` 从来不是配方字段，
/// 它只是一条写作指令（"head>body>limbs>boots - name the actual colors per
/// level"），模型据此去挑 palette 里的色，最终落地的是 `palette` + 各部位
/// 的色名引用。所以 ladder 的真实数据一直都在配方里，只是没人把它读出来。
///
/// 这个文件把那条写作指令变成可测量的东西：从配方直接算出四级明度，
/// 于是"四级阶梯到底有没有拉开"从主观判断变成一条数值，可以进体检、可以
/// 进单测、可以按批次统计（`tools/ladder_audit.dart`）。
///
/// 口径与 `tools/skin_baseline.py` 的 meanLum 对齐：0.299/0.587/0.114，
/// 归一化到 0..1。两边数字可以直接对比，不需要换算。
class LadderStep {
  const LadderStep({
    required this.level,
    required this.colorName,
    required this.color,
    required this.luminance,
  });

  /// 层级名：head / body / limbs / boots。
  final String level;

  /// 配方里引用的色名（可能是 palette 键，也可能是 #RRGGBB）。
  final String colorName;

  /// 解析后的颜色；色名无效时为空。
  final Color? color;

  /// 0..1 的相对亮度；颜色无效时为 0。
  final double luminance;

  /// 无效引用（色名解析不到，渲染时会静默变灰）。
  bool get unresolved => color == null;
}

/// 一条配方的明度阶梯体检结果。
class LadderReport {
  const LadderReport({
    required this.steps,
    required this.deltas,
    required this.unresolvedCount,
  });

  /// 四级（head/body/limbs/boots），顺序固定。
  final List<LadderStep> steps;

  /// 相邻两级的高差（steps[i] - steps[i+1]），正值＝向下变暗。
  final List<double> deltas;

  /// 解析不到颜色的层级数。
  final int unresolvedCount;

  /// 单调下降（每一级都不比上一级亮）。
  bool get monotonic => deltas.every((d) => d >= -0.02);

  /// 相邻两级引用了同一个色名 —— 也就是说这一级不是「台阶」，
  /// 而是被归一化合并成了同一块布。
  ///
  /// 现实情况：`normalizeRenderFields` 会把 `body.base` / `arms.base` /
  /// `legs.base` 统一成同一个衣服色（208 份配方全都这么写，模型从没分开给过），
  /// 所以四级阶梯里 **躯干→四肢这一段天然是 0 落差**。算台阶深浅时不能把
  /// 这一段算进去，否则每条配方的 minStep 都恒等于 0，指标就废了。
  List<bool> get mergedPairs {
    final out = <bool>[];
    for (var i = 0; i + 1 < steps.length; i++) {
      out.add(steps[i].colorName == steps[i + 1].colorName);
    }
    return out;
  }

  /// 只保留「真的换了颜色」的相邻落差。
  List<double> get freeDeltas {
    final merged = mergedPairs;
    final out = <double>[];
    for (var i = 0; i < deltas.length; i++) {
      if (!merged[i]) out.add(deltas[i]);
    }
    return out;
  }

  /// 最小相邻落差（跳过同色对）；阶梯是否"看得出台阶"就看这个。
  double get minStep {
    final f = freeDeltas;
    return f.isEmpty ? 0 : f.reduce((a, b) => a < b ? a : b);
  }

  /// 自由台阶的平均落差。
  double get meanStep {
    final f = freeDeltas;
    return f.isEmpty ? 0 : f.reduce((a, b) => a + b) / f.length;
  }

  /// 首尾总落差（头顶到靴子）。
  double get spread => steps.isEmpty
      ? 0
      : steps.first.luminance - steps.last.luminance;

  /// 四级亮度的标准差，衡量阶梯是否"均匀"而不是一头沉。
  double get evenness {
    if (steps.length < 2) return 0;
    final mean =
        steps.map((s) => s.luminance).reduce((a, b) => a + b) / steps.length;
    final v = steps
            .map((s) => (s.luminance - mean) * (s.luminance - mean))
            .reduce((a, b) => a + b) /
        steps.length;
    return math.sqrt(v);
  }

  /// 自由台阶数量（3 = 四级各不相同）。
  int get freeStepCount => freeDeltas.length;

  /// 一句话结论，给审计工具和日志用。
  String get verdict {
    if (unresolvedCount > 0) return '有 $unresolvedCount 级色名解析不到';
    if (freeStepCount < 2) return '阶梯退化（同色合并后不足三级）';
    if (!monotonic) return '阶梯断裂（有层级比上一级更亮）';
    if (minStep < 0.04) return '台阶过浅（相邻差 < 0.04）';
    return '正常';
  }
}

/// 从配方派生四级明度阶梯。
///
/// 取色优先级严格按提示词里的 `head>body>limbs>boots`：
/// - head：外层头发/帽子（`outer.hat`）> 内层头部主色（`head.base`）；
///   帽子是 `auto` 时它是自动补的头发色，真正决定画面明度，所以排在前面。
/// - body：`body.base`（躯干主色）。
/// - limbs：`arms.base`（手臂主色，等同袖子色底盘）。
/// - boots：`legs.boot` > `legs.base`。
LadderReport deriveLadder(SkinRecipe r) {
  String headName = r.outer.hat;
  if (headName == 'auto' || headName == 'none' || headName.isEmpty) {
    headName = r.head.base;
  }
  String bootName = r.legs.boot;
  if (bootName == 'none' || bootName.isEmpty) bootName = r.legs.base;

  final raw = <(String, String)>[
    ('head', headName),
    ('body', r.body.base),
    ('limbs', r.arms.base),
    ('boots', bootName),
  ];

  final steps = <LadderStep>[];
  var unresolved = 0;
  for (final (level, name) in raw) {
    final c = r.color(name);
    if (c == null) unresolved++;
    steps.add(LadderStep(
      level: level,
      colorName: name,
      color: c,
      luminance: c == null ? 0 : luminanceOf(c),
    ));
  }

  final deltas = <double>[];
  for (var i = 0; i + 1 < steps.length; i++) {
    deltas.add(steps[i].luminance - steps[i + 1].luminance);
  }
  return LadderReport(
    steps: steps,
    deltas: deltas,
    unresolvedCount: unresolved,
  );
}

/// 与 `tools/skin_baseline.py` 完全一致的亮度公式（0..1）。
double luminanceOf(Color c) {
  final v = c.toARGB32();
  final r = (v >> 16) & 0xFF;
  final g = (v >> 8) & 0xFF;
  final b = v & 0xFF;
  return (0.299 * r + 0.587 * g + 0.114 * b) / 255.0;
}
