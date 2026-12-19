/// 皮肤批量生成：一次提示词并发请求 N 份独立配方，供用户在历史里挑一张。
///
/// 为什么要自己封装而不是在页面里 `Future.wait`：
/// - **错误隔离**：一份配方失败不能拖垮其它份。`Future.wait` 默认 eagerError=false
///   但仍会把第一个错误抛给调用方；这里把每张的成败封进 [SkinBatchOutcome]，
///   调用方逐张处理，部分成功也能拿到图。
/// - **进度可见**：每张返回都回调一次，页面能把「第几张完成」显示出来。
/// - **canonical 降级**：内置标准配色的角色（如超人）每次请求返回的是同一份
///   本地配方，并发没有意义还白白占 N 个历史位，直接降为 1 张。
///
/// 并发度由调用方给定并按 1–3 钳制：上限 3 是平衡「一次能挑几张」与
/// 「瞬间 N 倍额度 + 供应商限流」的折中，调大很容易撞 429/402。
library;

import 'package:http/http.dart' as http;

import 'engines.dart' show EngineConfig;
import 'recipe_generator.dart' show canonicalRecipeFor, generateRecipeFromEngine;
import 'skin_diversity.dart'
    show diversifyBatch, kSkinBatchMinDistance, measurePair;
import 'skin_recipe.dart' show SkinRecipe;

/// 批量里单张配方的结果。失败时 [recipe] 为空、[error] 为原因。
class SkinBatchOutcome {
  const SkinBatchOutcome({
    required this.index,
    this.recipe,
    this.raw,
    this.error,
    required this.elapsedMs,
    required this.fromPreset,
    this.repaired = false,
    this.nudged = false,
  });

  /// 在本批中的序号（从 0 开始），与历史顺序一致。
  final int index;
  final SkinRecipe? recipe;

  /// `normalizeRenderFields()` 之前的模型原始配方，供埋点对比字段缺口。
  final SkinRecipe? raw;
  final Object? error;
  final int elapsedMs;
  final bool fromPreset;

  /// 这一张是审查回炉后的产物（不是模型第一次给出的设计）。
  final bool repaired;

  /// 这一张为了和同批兄弟拉开，在本地被「推」过一次（换剪影 / 转色相 /
  /// 拨形状档），不再是模型的原始设计。UI 可以据此提示「已自动差异化」。
  final bool nudged;

  bool get ok => recipe != null && error == null;
}

/// 一次请求并发产出 [count] 份配方。
///
/// [count] 会被钳制到 1–3。canonical 角色跳过模型、只出 1 份。
/// [onProgress] 每完成一份回调一次（done, total），无论成败。
///
/// 本函数**不抛异常**：每张的失败都收进 [SkinBatchOutcome.error]，
/// 让部分成功也能交付。只有参数本身非法（如空角色）才会抛。
Future<List<SkinBatchOutcome>> generateSkinBatch(
  EngineConfig engine,
  String character, {
  required int count,
  String modelOverride = '',
  bool slim = false,
  /// 是否允许命中本地 canonical 预设（内置标准配色）。
  ///
  /// 带参考图时必须为 false：图是事实，而 canonical 是「我们认为这个角色
  /// 长什么样」。用户传了一张钢铁侠照片却拿到内置那份，看起来在跑，其实
  /// 图被静默忽略了 —— 这类失败最难排查。
  bool allowPreset = true,
  /// 定向回炉的整改清单；非空时跳过 canonical 并拼进用户消息。
  String repairHints = '',
  http.Client? client,
  Duration timeout = const Duration(seconds: 90),
  void Function(int done, int total)? onProgress,
}) async {
  final text = character.trim();
  if (text.isEmpty) throw ArgumentError.value(character, 'character', '不能为空');

  final total = count.clamp(1, 3);
  final fromPreset =
      allowPreset && repairHints.trim().isEmpty && canonicalRecipeFor(text) != null;
  // canonical 角色每次拿到的都是同一份本地配方，并发只会灌满历史。
  final actual = fromPreset ? 1 : total;
  var done = 0;

  final futures = List<Future<SkinBatchOutcome>>.generate(actual, (i) async {
    SkinRecipe? raw;
    final watch = Stopwatch()..start();
    try {
      final recipe = await generateRecipeFromEngine(
        engine,
        text,
        modelOverride: modelOverride,
        slim: slim,
        allowPreset: allowPreset,
        repairHints: repairHints,
        client: client,
        timeout: timeout,
        onRawRecipe: (value) => raw = value,
      );
      return SkinBatchOutcome(
        index: i,
        recipe: recipe,
        raw: raw,
        elapsedMs: watch.elapsedMilliseconds,
        fromPreset: fromPreset,
      );
    } catch (e) {
      return SkinBatchOutcome(
        index: i,
        error: e,
        elapsedMs: watch.elapsedMilliseconds,
        fromPreset: fromPreset,
      );
    } finally {
      done++;
      onProgress?.call(done, actual);
    }
  });

  final results = await Future.wait(futures);
  return diversifyOutcomes(results);
}

/// 收尾：把同批里「长得一样」的候选推到彼此拉开。
///
/// 三张并发是三次独立调用，模型常给出同一套设计只换个色号；这里在本地做
/// 一次差异化，**不重新请求模型**（用户对额外额度敏感）。
///
/// 规则：
/// - 第一张永远原样保留，它是模型的首选设计；
/// - 只推动「与已保留的某张距离 < [minDistance]」的那几张；
/// - 推动后仍拉不开就取差距最大的一版，宁可稍怪也不交付三胞胎。
List<SkinBatchOutcome> diversifyOutcomes(
  List<SkinBatchOutcome> outcomes, {
  double minDistance = kSkinBatchMinDistance,
}) {
  final okIdx = [
    for (var i = 0; i < outcomes.length; i++)
      if (outcomes[i].ok) i,
  ];
  if (okIdx.length < 2) return outcomes;

  final originals = [for (final i in okIdx) outcomes[i].recipe!];
  final adjusted = diversifyBatch(
    originals,
    minDistance: minDistance,
    fixed: {0},
  );

  final out = <SkinBatchOutcome>[...outcomes];
  for (var k = 1; k < okIdx.length; k++) {
    final before = originals[k];
    final after = adjusted[k];
    // 距离为 0 说明这一次「推」没生效，不标 nudged。
    if (measurePair(before, after).total < 1e-6) continue;
    final src = outcomes[okIdx[k]];
    out[okIdx[k]] = SkinBatchOutcome(
      index: src.index,
      recipe: after,
      raw: src.raw,
      elapsedMs: src.elapsedMs,
      fromPreset: src.fromPreset,
      repaired: src.repaired,
      nudged: true,
    );
  }
  return out;
}
