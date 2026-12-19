/// 皮肤生成链路埋点：记录每次生成的「输入 → 扩写 → 配方 → 绘制」全过程。
///
/// ## 为什么要有这个模块
///
/// 此前所有画质判断都建立在开发期造出来的 208 个测试配方上，真实用户数据是空的
/// （`<userdata>/skins/library.json` 只有 41 字节）。在这种前提下继续调提示词、
/// 调默认值，等于盲猜。本模块只做一件事：**把真实发生的生成过程记下来**，
/// 让后续优化有基准可依。
///
/// ## 记录什么（以及为什么是这些）
///
/// 1. **阶段耗时与文本长度** —— 扩写和配方各花了多久、产出多长。扩写字数策略
///    改过（按内容定长，不再设死限），需要真实分布来验证是否真的没注水。
/// 2. **模型在哪些字段上「没给值」** —— 这是最有价值的一项。`normalizeRenderFields()`
///    会在渲染侧补齐 `shading` / 三个 `base` / `trimOutline` / `patternColor`。
///    对比「模型原始输出」与「补全后的配方」，就能精确统计模型把哪些字段留空、
///    哪些给了无效值。**猜错率高的字段才值得进决策槽**，这是槽位设计的原始依据，
///    但现在有真实数据可以复核，不再是拍脑袋。
/// 3. **重试与兜底次数** —— 配方失败后用原输入重试、纹样被本地清空、披风被强制开关。
///    这些是「模型没做到、代码兜了底」的信号，同样反映提示词的薄弱处。
///
/// ## 设计约束（与 [TranslationLogSink] 一致）
///
/// - 纯 Dart，零 Flutter 依赖，便于 package:test 直接覆盖。
/// - **任何磁盘异常都静默降级**：埋点绝不能让皮肤生成崩掉或变慢。
/// - jsonl 追加写，单行一条，便于 `tail` / `jq` / 脚本统计。
/// - 行数上限 [maxLines]，超出后攒一批再截断，不每条都重写整个文件。
library;

import 'dart:convert';
import 'dart:io';

import '../skin_recipe.dart';

/// 一次生成触发的来源，决定「这条记录该不该进统计」。
enum SkinGenTrigger {
  /// 用户首次生成。
  create('生成'),

  /// 点「换一批」：复用已扩写文本重新出配方。
  regenerate('换一批'),

  /// 配方失败后用原输入重试。
  retry('重试'),

  /// 微调配色后重绘。
  tune('微调');

  const SkinGenTrigger(this.label);

  final String label;

  static SkinGenTrigger fromName(String? name) => SkinGenTrigger.values
      .firstWhere((e) => e.name == name, orElse: () => SkinGenTrigger.create);
}

/// 模型「没给值」的字段归类。判定口径与 [normalizeRenderFields] 的补全逻辑一致：
/// 留空、写成占位符 `base`、或者值本身不合法，都算没给。
enum SkinFieldGap {
  /// `shading` 没写（提示词已移除该字段，理论上恒为空）。
  shading,

  /// `body.base` 留空 / 写 `base` / 无效。
  bodyBase,

  /// `arms.base` 同上。
  armsBase,

  /// `legs.base` 同上。
  legsBase,

  /// `outer.trimOutline` 没写。
  trimOutline,

  /// 启用了纹样但没给 `patternColor`（或给了但被自动选取改写）。
  patternColor;

  static SkinFieldGap? fromName(String? name) =>
      SkinFieldGap.values.where((e) => e.name == name).firstOrNull;
}

/// 一条生成记录。字段全部可空/带默认，保证旧数据也能 fromJson。
class SkinGenRecord {
  final String id;
  final DateTime time;
  final SkinGenTrigger trigger;

  /// 用户原始输入（截断到 [maxInputChars]，避免超长 prompt 撑爆日志）。
  final String input;

  /// 实际喂给配方模型的文本（扩写后，或回退到原输入）。
  final String recipePrompt;

  /// 是否走了扩写。canonical 角色、关掉自动扩写、扩写失败都会是 false。
  final bool expanded;

  /// 扩写失败时的原因（成功为空）。
  final String? expandError;

  /// 使用的模型（扩写与配方共用一个，见 `skinDesignModel`）。
  final String model;

  /// 扩写耗时与字数；未扩写为 null。
  final int? expandMs;
  final int? expandChars;

  /// 配方接口耗时。
  final int? recipeMs;

  /// 配方是否来自本地 canonical 预设（跳过模型，不参与猜错率统计）。
  final bool fromPreset;

  /// 本次生成里模型没给值的字段。
  final List<SkinFieldGap> gaps;

  /// 纹样被本地清空的部位数（模型脑补花纹被兜底）。
  final int patternCleared;

  /// 披风被本地强制改写：`forcedOn` / `forcedOff` / null。
  final String? capeOverride;

  /// 最终调色板色数（判断是否色板过小/过大）。
  final int paletteCount;

  /// 配方输出字符数（判断模型是否话痨）。
  final int? recipeChars;

  /// 整体是否成功走完配方+绘制。
  final bool ok;

  /// 失败阶段与原因（成功为空）。
  final String? failPhase;
  final String? failReason;

  /// 成图审查结论：null = 没审（老记录 / 关掉了审查）。
  final bool? reviewPass;

  /// 阻塞项数量。
  final int? reviewBlocking;

  /// 缺陷类型（`seamMissing` / `faceFlat` / `lookBackBlank` …），只留类型不留文案。
  final List<String> reviewKinds;

  /// 这一张是否走过定向回炉。
  final bool repaired;

  const SkinGenRecord({
    required this.id,
    required this.time,
    required this.trigger,
    required this.input,
    required this.recipePrompt,
    required this.expanded,
    required this.model,
    required this.fromPreset,
    required this.gaps,
    required this.patternCleared,
    required this.paletteCount,
    required this.ok,
    this.expandError,
    this.expandMs,
    this.expandChars,
    this.recipeMs,
    this.capeOverride,
    this.recipeChars,
    this.failPhase,
    this.failReason,
    this.reviewPass,
    this.reviewBlocking,
    this.reviewKinds = const [],
    this.repaired = false,
  });

  /// 输入日志前截断，避免一条记录几十 KB。
  static const int maxInputChars = 400;
  static const int maxPromptChars = 1200;

  /// 单行 JSON。空值用 `?x` 写法省略，日志更短。
  Map<String, dynamic> toJson() => {
        'id': id,
        'time': time.toIso8601String(),
        'trigger': trigger.name,
        'input': _clip(input, maxInputChars),
        'recipePrompt': _clip(recipePrompt, maxPromptChars),
        'expanded': expanded,
        'model': model,
        'fromPreset': fromPreset,
        'gaps': gaps.map((e) => e.name).toList(),
        'patternCleared': patternCleared,
        'paletteCount': paletteCount,
        'ok': ok,
        'expandError': ?expandError,
        'expandMs': ?expandMs,
        'expandChars': ?expandChars,
        'recipeMs': ?recipeMs,
        'capeOverride': ?capeOverride,
        'recipeChars': ?recipeChars,
        'failPhase': ?failPhase,
        'failReason': ?failReason,
        'reviewPass': ?reviewPass,
        'reviewBlocking': ?reviewBlocking,
        if (reviewKinds.isNotEmpty) 'reviewKinds': reviewKinds,
        'repaired': repaired,
      };

  factory SkinGenRecord.fromJson(Map<String, dynamic> json) => SkinGenRecord(
        id: '${json['id'] ?? ''}',
        time: DateTime.tryParse('${json['time'] ?? ''}') ?? DateTime.now(),
        trigger: SkinGenTrigger.fromName('${json['trigger'] ?? ''}'),
        input: '${json['input'] ?? ''}',
        recipePrompt: '${json['recipePrompt'] ?? ''}',
        expanded: json['expanded'] == true,
        model: '${json['model'] ?? ''}',
        fromPreset: json['fromPreset'] == true,
        gaps: (json['gaps'] is List)
            ? (json['gaps'] as List)
                .map((e) => SkinFieldGap.fromName('$e'))
                .whereType<SkinFieldGap>()
                .toList()
            : const [],
        patternCleared:
            json['patternCleared'] is int ? json['patternCleared'] as int : 0,
        paletteCount: json['paletteCount'] is int ? json['paletteCount'] as int : 0,
        ok: json['ok'] == true,
        expandError: json['expandError'] == null ? null : '${json['expandError']}',
        expandMs: json['expandMs'] is int ? json['expandMs'] as int : null,
        expandChars: json['expandChars'] is int ? json['expandChars'] as int : null,
        recipeMs: json['recipeMs'] is int ? json['recipeMs'] as int : null,
        capeOverride:
            json['capeOverride'] == null ? null : '${json['capeOverride']}',
        recipeChars: json['recipeChars'] is int ? json['recipeChars'] as int : null,
        failPhase: json['failPhase'] == null ? null : '${json['failPhase']}',
        failReason: json['failReason'] == null ? null : '${json['failReason']}',
        reviewPass: json['reviewPass'] is bool ? json['reviewPass'] as bool : null,
        reviewBlocking:
            json['reviewBlocking'] is int ? json['reviewBlocking'] as int : null,
        reviewKinds: (json['reviewKinds'] is List)
            ? (json['reviewKinds'] as List).map((e) => '$e').toList()
            : const [],
        repaired: json['repaired'] == true,
      );

  static String _clip(String s, int max) =>
      s.length <= max ? s : '${s.substring(0, max)}…';

  @override
  String toString() =>
      '[${trigger.label}] ${ok ? '成功' : '失败'} · $paletteCount 色'
      '${gaps.isEmpty ? '' : ' · 缺 ${gaps.map((e) => e.name).join(',')}'}';
}

/// 皮肤生成日志：`<dataDir>/skin_gen_log.jsonl`，每行一条 [SkinGenRecord]。
///
/// 写入策略与 [TranslationLogSink] 一致：行数缓存 + 超限批量截断，
/// 不做「每条都读整个文件」的同步 IO。
class SkinGenLogSink {
  final String path;

  /// 保留行数。皮肤生成频率远低于汉化，2000 行足够覆盖数月使用。
  static const int maxLines = 2000;

  /// 超出后再攒 25% 才截一次，摊薄重写成本。
  static int get _compactThreshold => maxLines + maxLines ~/ 4;

  SkinGenLogSink(this.path);

  int? _lineCount;
  bool _parentReady = false;

  bool get enabled => path.isNotEmpty;

  void append(SkinGenRecord record) {
    if (!enabled) return;
    try {
      final f = File(path);
      if (!_parentReady) {
        f.parent.createSync(recursive: true);
        _parentReady = true;
      }
      f.writeAsStringSync(
        '${jsonEncode(record.toJson())}\n',
        mode: FileMode.append,
      );
      var count = (_lineCount ??= _countLines(f)) + 1;
      if (count > _compactThreshold) {
        final kept = f.readAsLinesSync().skip(count - maxLines).toList();
        f.writeAsStringSync('${kept.join('\n')}\n');
        count = kept.length;
      }
      _lineCount = count;
    } catch (_) {
      // 埋点失败静默：写不进日志不该影响用户生成皮肤。
    }
  }

  /// 读取全部记录（旧在前）。文件损坏时返回已解析出来的部分。
  List<SkinGenRecord> readAll() {
    try {
      final f = File(path);
      if (!f.existsSync()) return const [];
      final out = <SkinGenRecord>[];
      for (final line in f.readAsLinesSync()) {
        if (line.trim().isEmpty) continue;
        try {
          final data = jsonDecode(line);
          if (data is Map) {
            out.add(SkinGenRecord.fromJson(Map<String, dynamic>.from(data)));
          }
        } catch (_) {
          // 单行坏了跳过，不影响其余记录。
        }
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  void clear() {
    try {
      if (File(path).existsSync()) File(path).writeAsStringSync('');
      _lineCount = 0;
    } catch (_) {}
  }

  static int _countLines(File f) {
    try {
      if (!f.existsSync()) return 0;
      var n = 0;
      for (final _ in f.readAsLinesSync()) {
        n++;
      }
      return n;
    } catch (_) {
      return 0;
    }
  }
}

/// 一份汇总统计，供界面「诊断」页展示，也供我的脚本直接读。
class SkinGenSummary {
  final int total;
  final int okCount;
  final int presetCount;
  final int expandedCount;
  final int expandFailed;

  /// 各字段缺失次数（只统计走过模型的记录，canonical 预设不计）。
  final Map<SkinFieldGap, int> gapCounts;

  /// 只统计走过模型的分母，用于算缺失率。
  final int modelRuns;

  final int patternClearedTotal;
  final int capeForcedOn;
  final int capeForcedOff;

  /// 扩写字数分布（走过扩写的才有）。
  final List<int> expandChars;

  /// 模型名 → 次数。
  final Map<String, int> modelCounts;

  const SkinGenSummary({
    required this.total,
    required this.okCount,
    required this.presetCount,
    required this.expandedCount,
    required this.expandFailed,
    required this.gapCounts,
    required this.modelRuns,
    required this.patternClearedTotal,
    required this.capeForcedOn,
    required this.capeForcedOff,
    required this.expandChars,
    required this.modelCounts,
  });

  /// 某字段的缺失率（0–1）。分母为走模型的总次数。
  double gapRate(SkinFieldGap gap) =>
      modelRuns == 0 ? 0 : (gapCounts[gap] ?? 0) / modelRuns;

  /// 由记录列表聚合。
  static SkinGenSummary fromRecords(List<SkinGenRecord> list) {
    var ok = 0, preset = 0, expanded = 0, expandFailed = 0, modelRuns = 0;
    var patternCleared = 0, capeOn = 0, capeOff = 0;
    final gaps = <SkinFieldGap, int>{};
    final chars = <int>[];
    final models = <String, int>{};

    for (final r in list) {
      if (r.ok) ok++;
      if (r.fromPreset) {
        preset++;
        // canonical 预设不经过模型，不进猜错率分母。
        continue;
      }
      modelRuns++;
      if (r.expanded) expanded++;
      if (r.expandError != null) expandFailed++;
      if (r.expandChars != null) chars.add(r.expandChars!);
      patternCleared += r.patternCleared;
      if (r.capeOverride == 'forcedOn') capeOn++;
      if (r.capeOverride == 'forcedOff') capeOff++;
      final m = r.model.trim();
      if (m.isNotEmpty) models[m] = (models[m] ?? 0) + 1;
      for (final g in r.gaps) {
        gaps[g] = (gaps[g] ?? 0) + 1;
      }
    }
    chars.sort();
    return SkinGenSummary(
      total: list.length,
      okCount: ok,
      presetCount: preset,
      expandedCount: expanded,
      expandFailed: expandFailed,
      gapCounts: gaps,
      modelRuns: modelRuns,
      patternClearedTotal: patternCleared,
      capeForcedOn: capeOn,
      capeForcedOff: capeOff,
      expandChars: chars,
      modelCounts: models,
    );
  }
}

/// 对比「模型原始配方」与「归一化后的配方」，找出模型没给值的字段。
///
/// 判定口径必须与 [normalizeRenderFields] 的补全逻辑严格一致，否则统计出来的
/// 「缺失」和代码实际补的东西对不上：
/// - `shading`：提示词已移除该字段，只要原始值不是 `ramp` 就算没给；
/// - 三个 `base`：留空 / 写占位符 `base` / 非字符串，都算没给
///   （注意 `skin` 是真实决策，不算缺失）；
/// - `trimOutline`：原始值不是 `true` 就算没给；
/// - `patternColor`：部位启用了纹样、但没给 `patternColor` 或与原值不同。
///
/// [raw] 是**归一化之前**的配方，[normalized] 是 `normalizeRenderFields` 之后的结果。
List<SkinFieldGap> detectFieldGaps(SkinRecipe raw, SkinRecipe normalized) {
  final gaps = <SkinFieldGap>[];

  if (raw.shading != 'ramp') gaps.add(SkinFieldGap.shading);

  // base 的判定要区分「没给」与「给了真实值」：`skin` 是裸露上身的真实决策，
  // 不能被算成缺失，否则会错误地把这类角色统计成「模型老是漏字段」。
  bool missingBase(String v) => v.isEmpty || v == 'base';

  if (missingBase(raw.body.base)) gaps.add(SkinFieldGap.bodyBase);
  if (missingBase(raw.arms.base)) gaps.add(SkinFieldGap.armsBase);
  if (missingBase(raw.legs.base)) gaps.add(SkinFieldGap.legsBase);

  // trimOutline 的默认值是 `true`，所以**从 SkinRecipe 对象层面永远判不出
  // 「模型没给」**——缺失字段会被默认值悄悄填上，与模型真给了 true 无法区分。
  // 这是本埋点的已知盲区，如实保留而不假装能测：`shading` / 三个 `base` 能测，
  // `trimOutline` 不能。要补这个盲区必须在 parse 阶段记下原始 JSON 键是否存在，
  // 代价是为一个「恒为 true」的字段改解析层，不值得。
  // 因此这里只在明确为 false 时记一条（模型主动写了 false，被归一化改成 true）。
  if (!raw.outer.trimOutline) gaps.add(SkinFieldGap.trimOutline);

  // 纹样色：判定必须以**最终配方**（normalized）是否启用纹样为准，不能看 raw。
  //
  // 踩过的坑：起初用 `raw.body.pattern != 'none'` 判定，但纹样会在
  // `ensurePatternFromDescription` 里被本地清空（描述没点名花纹时兜底关闭）。
  // 清空之后 `patternColor` 根本不会被渲染用到，把它记成「模型缺失」是假信号——
  // 实际统计出来会发现 patternColor 缺失率虚高，而真相是那些配方的纹样被有意关掉了。
  //
  // 正确口径：只有**最终仍然启用纹样**的部位，才谈得上「花纹色选得对不对」。
  bool patternColorChanged(String rawPattern, String rawColor,
          String normPattern, String normColor) =>
      normPattern != 'none' && (rawPattern != 'none' && rawColor != normColor);

  if (patternColorChanged(raw.body.pattern, raw.body.patternColor,
          normalized.body.pattern, normalized.body.patternColor) ||
      patternColorChanged(raw.arms.pattern, raw.arms.patternColor,
          normalized.arms.pattern, normalized.arms.patternColor) ||
      patternColorChanged(raw.legs.pattern, raw.legs.patternColor,
          normalized.legs.pattern, normalized.legs.patternColor)) {
    gaps.add(SkinFieldGap.patternColor);
  }

  return gaps;
}

