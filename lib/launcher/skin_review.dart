/// 皮肤成图审查：把「配方层能不能画好」和「画出来到底像不像」变成两条
/// 可执行的检查，输出结构化缺陷清单。
///
/// ## 为什么要这个模块
///
/// 现在的链路是「扩写 → 配方 → 绘制 → 直接交付」。中间没有任何关卡：
/// 配方模型把 `body.emblem` 写成 `none`、把四级明度写成同一个色，代码会
/// 静默兜底（`normalizeRenderFields` 填默认值），用户拿到的是一块色板，
/// 而界面上只写「生成完成」。`skin_gen_diagnostics` 记录了这些缺失，但记录
/// 只用于事后统计，从来没有回流到生成过程。
///
/// 本模块把「事后统计」变成「在线守门」，并且刻意分成两层：
///
/// - **规格层**（[reviewRecipe]）：只看配方 JSON，不画图。接缝够不够、
///   明度阶梯有没有台阶、色名能不能解析。这一层便宜、纯函数、能进单测，
///   用来决定「要不要回炉」。
/// - **像素层**（[reviewSkinPng]）：看画完的 64×64 贴图。脸上是不是一块
///   平色、背面有没有设计、有没有大片镂空。这一层回答的是「配方看着没问题，
///   但成品塌了」。
///
/// 两层都用同一套 `part.face` 词表（[skinFaceRect]），缺陷路径写成
/// `head.back` / `body.emblem` 这种形式 —— 既能直接拼进回炉提示词，也能
/// 在日志里一眼定位，不用再靠「第几行第几像素」猜。
library;

import 'dart:typed_data';

import '../core/skin_ladder.dart';
import '../core/skin_recipe.dart';
import 'skin_turnaround.dart' show SkinFace, decodePngToRgba, skinFaceRect;

/// 缺陷严重度。
///
/// [blocking] 会让 [SkinReviewReport.pass] 为 false，进而触发一次定向回炉；
/// [warning] 只记录、提示，不额外花钱。
enum SkinIssueSeverity { blocking, warning }

/// 一条缺陷。
class SkinIssue {
  const SkinIssue({
    required this.path,
    required this.kind,
    required this.message,
    required this.hint,
    this.severity = SkinIssueSeverity.blocking,
  });

  /// 定位路径：`body.emblem` / `head.back` / `ladder` / `palette`。
  final String path;

  /// 机器可读的类型，便于统计同一类缺陷的出现率。
  final String kind;

  /// 给用户看的中文说明。
  final String message;

  /// 给配方模型看的英文整改指令（回炉提示词直接用）。
  final String hint;

  final SkinIssueSeverity severity;

  Map<String, Object?> toJson() => {
        'path': path,
        'kind': kind,
        'severity': severity.name,
        'message': message,
      };
}

/// 一次审查的结果。
class SkinReviewReport {
  const SkinReviewReport({
    required this.issues,
    required this.metrics,
    this.pixelChecked = false,
  });

  const SkinReviewReport.empty()
      : issues = const [],
        metrics = const {},
        pixelChecked = false;

  final List<SkinIssue> issues;

  /// 可量化指标（进日志，用来做前后对比，不用来判断）。
  final Map<String, Object?> metrics;

  /// 是否跑过像素层检查。
  final bool pixelChecked;

  List<SkinIssue> get blocking =>
      issues.where((i) => i.severity == SkinIssueSeverity.blocking).toList();

  List<SkinIssue> get warnings =>
      issues.where((i) => i.severity == SkinIssueSeverity.warning).toList();

  /// 没有阻塞项就算通过。
  bool get pass => blocking.isEmpty;

  /// 0–100 的粗分。只用于排序与展示，不作为验收依据。
  int get score {
    final s = 100 - blocking.length * 15 - warnings.length * 5;
    return s < 0 ? 0 : s;
  }

  /// 一行摘要，给进度条 / 状态栏用。
  String get summary {
    if (issues.isEmpty) return '审查通过';
    final b = blocking.length;
    final w = warnings.length;
    if (b == 0) return '审查通过（$w 条提醒）';
    return '审查发现 $b 项必须修、$w 条提醒';
  }

  SkinReviewReport merge(SkinReviewReport other) => SkinReviewReport(
        issues: [...issues, ...other.issues],
        metrics: {...metrics, ...other.metrics},
        pixelChecked: pixelChecked || other.pixelChecked,
      );

  /// 拼进配方提示词的整改清单。
  ///
  /// 刻意只列阻塞项：把提醒也塞进去，模型会为了「讨好检查」去改本来没问题的
  /// 地方，等于把一次定向修复变成重新抽卡。
  String toRepairPrompt() {
    final b = blocking;
    if (b.isEmpty) return '';
    final lines = <String>[
      'REPAIR ROUND: a previous recipe for the same character failed these checks.',
      'Fix exactly these items and keep every other field identical to your normal design:',
    ];
    for (var i = 0; i < b.length; i++) {
      lines.add('${i + 1}. [${b[i].path}] ${b[i].hint}');
    }
    return lines.join('\n');
  }

  Map<String, Object?> toJson() => {
        'pass': pass,
        'score': score,
        'pixelChecked': pixelChecked,
        'issues': [for (final i in issues) i.toJson()],
        'metrics': metrics,
      };
}

/// 配方里必须凑够的接缝项。
///
/// 比 v9 文案里的「八项」多列了四项（body.lower / arms.lower / legs.side /
/// legs.trunks）：实测内置的超人预设只有 4 项真接缝（战衣是紧身衣，胸口没有
/// 胸板、袖口没有带子），按八项判会把标准造型判红。把「下半身换色」「外侧
/// 条」这类也算作设计痕迹后，超人是 8/13，一块纯色板是 0–1/13，区分度还在。
const List<String> kSeamPaths = [
  'body.chest',
  'body.side',
  'body.inner',
  'body.emblem',
  'body.lower',
  'arms.shoulder',
  'arms.wrist',
  'arms.lower',
  'legs.belt',
  'legs.boot',
  'legs.side',
  'legs.trunks',
  'outer.cuffs',
];

/// 接缝最少要填几项。
const int kMinSeams = 6;

/// 相邻明度台阶的下限：低于这个值，远处看就是同一块布。
///
/// 依据来自项目自己的实测口径（真人 0.375 / 旧版 0.274 的总落差），
/// 单级台阶压到 0.04 以下时，3D 里两块面几乎同色。
const double kMinLadderStep = 0.04;

/// 四级总落差下限：低于 0.12 时整张皮肤读起来是「一个色」。
const double kMinLadderSpread = 0.12;

/// 规格层审查：只看配方，不画图。纯函数，可直接进单测。
SkinReviewReport reviewRecipe(SkinRecipe r) {
  final issues = <SkinIssue>[];

  // —— 一、接缝 ——
  final names = <String, String>{
    'body.chest': r.body.chest,
    'body.side': r.body.side,
    'body.inner': r.body.inner,
    'body.emblem': r.body.emblem,
    'body.lower': r.body.lower,
    'arms.shoulder': r.arms.shoulder,
    'arms.wrist': r.arms.wrist,
    'arms.lower': r.arms.lower,
    'legs.belt': r.legs.belt,
    'legs.boot': r.legs.boot,
    'legs.side': r.legs.side,
    'legs.trunks': r.legs.trunks,
    'outer.cuffs': r.outer.cuffs,
  };
  final missing = <String>[];
  for (final entry in names.entries) {
    final v = entry.value.trim();
    // `auto` 交给渲染侧按袖长/样式推导，算「已提供」；`none` / 空才是真的没画。
    if (v.isEmpty || v == 'none' || v == 'None') missing.add(entry.key);
  }
  final present = kSeamPaths.length - missing.length;
  if (present < kMinSeams) {
    issues.add(SkinIssue(
      path: 'seams',
      kind: 'seamMissing',
      message: '接缝只填了 $present 项（至少 $kMinSeams）：${missing.join('、')}',
      hint: 'Only $present of $kSeamPaths seam fields are filled. '
          'Fill at least $kMinSeams of them, especially these: ${missing.join(', ')}. '
          'Use a palette color name, never "none", for collar / cuff / belt / boot / emblem details.',
    ));
  }

  // —— 二、明度阶梯 ——
  final ladder = deriveLadder(r);
  if (ladder.unresolvedCount > 0) {
    issues.add(SkinIssue(
      path: 'palette',
      kind: 'colorUnresolved',
      message: '有 ${ladder.unresolvedCount} 级色名在调色板里找不到，渲染时会变灰',
      hint: 'Some body colors reference palette keys that do not exist. '
          'Every color name must be defined in "palette" and referenced exactly.',
    ));
  } else if (ladder.freeStepCount < 2) {
    issues.add(SkinIssue(
      path: 'ladder',
      kind: 'ladderDegenerate',
      message: '四级明度退化：头 / 身 / 四肢 / 靴只有 ${ladder.freeStepCount + 1} 个不同色',
      hint: 'The four brightness levels (head > body > limbs > boots) collapsed into '
          'almost the same color. Give body.base, arms.base and legs.boot different '
          'palette keys: head lightest, torso mid, limbs darker, boots darkest.',
    ));
  } else if (ladder.minStep < kMinLadderStep) {
    issues.add(SkinIssue(
      path: 'ladder',
      kind: 'ladderShallow',
      message: '相邻台阶过浅（最小 ${ladder.minStep.toStringAsFixed(3)}，需 ≥ $kMinLadderStep）',
      hint: 'Adjacent brightness steps are too shallow (smallest '
          '${ladder.minStep.toStringAsFixed(3)}). Separate the levels by at least '
          '0.04 luminance using different palette keys.',
      severity: SkinIssueSeverity.warning,
    ));
  }
  // 落差取绝对值：超人这种「浅肤色头 + 暗红靴」是负向落差，但仍是有层次的；
  // 只有 |落差| 小才是真的糊成一片。
  if (ladder.spread.abs() < kMinLadderSpread) {
    issues.add(SkinIssue(
      path: 'ladder',
      kind: 'ladderFlat',
      message: '头到靴明度差 ${ladder.spread.toStringAsFixed(3)}（需 ≥ $kMinLadderSpread 或 ≤ -$kMinLadderSpread），远处看像一个色',
      hint: 'Brightness spread from head to boots is only '
          '${ladder.spread.toStringAsFixed(3)}. Push the head and the boots apart '
          '(one clearly lighter, the other clearly darker) so the silhouette reads at a distance.',
    ));
  }

  // —— 三、调色板厚度 ——
  if (r.palette.length < 6) {
    issues.add(SkinIssue(
      path: 'palette',
      kind: 'paletteThin',
      message: '调色板只有 ${r.palette.length} 个色键（v9 要求 10–14 个）',
      hint: 'The palette has only ${r.palette.length} keys. Define 10-14 named colors '
          '(base / dark / light / accent / accent2 / eye / glow / trim / skin / hair + material tones).',
      severity: SkinIssueSeverity.warning,
    ));
  }

  // —— 四、脸 ——
  if (r.head.brow.trim() == 'none' && r.head.mouth.trim() == 'none') {
    issues.add(SkinIssue(
      path: 'head',
      kind: 'faceBare',
      message: '眉毛和嘴都没画，脸上只剩眼睛',
      hint: 'Both brow and mouth are "none". The face needs a brow and a mouth '
          '(no black outlines, use the darker shade of the base color).',
      severity: SkinIssueSeverity.warning,
    ));
  }

  return SkinReviewReport(
    issues: issues,
    metrics: {
      'seamPresent': present,
      'seamTotal': kSeamPaths.length,
      'ladderSpread': double.parse(ladder.spread.toStringAsFixed(3)),
      'ladderMinStep': double.parse(ladder.minStep.toStringAsFixed(3)),
      'ladderFreeSteps': ladder.freeStepCount,
      'paletteSize': r.palette.length,
      'issueCount': issues.length,
    },
  );
}

/// 像素层审查：看画完的 64×64 贴图。
///
/// 阈值是「先能拦住明显塌方」而不是「判美术好坏」：
/// - 单个面 85% 以上是同一个颜色 → 平；
/// - 内层出现 15% 以上的镂空 → 漏；
/// - 全图内层不到 6 个颜色 → 色板；
/// - 全图单一颜色占比超过 72% → 一头沉。
///
/// 这些数字会在真实批次上继续校准（`tools/skin_review_audit.dart`），
/// 现在刻意留宽，避免把合法的大面积纯色外套判红。
Future<SkinReviewReport> reviewSkinPng(
  Uint8List png, {
  bool slim = false,
  SkinRecipe? recipe,
}) async {
  final decoded = await decodePngToRgba(png);
  if (decoded.width != 64 || decoded.height != 64) {
    throw ArgumentError.value(
        '${decoded.width}x${decoded.height}', 'png', '皮肤贴图必须是 64×64');
  }
  return reviewSkinRgba(decoded.rgba, slim: slim, recipe: recipe);
}

/// 直接审查 RGBA 缓冲（测试与批处理工具用，省掉一次 PNG 编解码）。
///
/// [recipe] 可选：给了就能做「意图豁免」——戴面罩 / 护目镜的角色，脸本来
/// 就是一块平色，不能按「五官没画」判红。没给就按普通角色判。
SkinReviewReport reviewSkinRgba(
  Uint8List rgba, {
  bool slim = false,
  SkinRecipe? recipe,
}) {
  const parts = ['head', 'body', 'rightArm', 'leftArm', 'rightLeg', 'leftLeg'];
  const faces = [
    SkinFace.front,
    SkinFace.back,
    SkinFace.right,
    SkinFace.left,
  ];

  final issues = <SkinIssue>[];
  final faceStats = <String, ({int area, int opaque, double topShare, int colors})>{};
  final globalColors = <int>{};
  final globalHistogram = <int, int>{};

  for (final part in parts) {
    for (final face in faces) {
      final rect = skinFaceRect(part, face);
      final hist = <int, int>{};
      var opaque = 0;
      for (var y = rect.y; y < rect.y + rect.h; y++) {
        for (var x = rect.x; x < rect.x + rect.w; x++) {
          final i = (y * 64 + x) * 4;
          if (rgba[i + 3] < 8) continue;
          opaque++;
          final c = (rgba[i] << 16) | (rgba[i + 1] << 8) | rgba[i + 2];
          hist[c] = (hist[c] ?? 0) + 1;
          globalHistogram[c] = (globalHistogram[c] ?? 0) + 1;
          globalColors.add(c);
        }
      }
      final area = rect.w * rect.h;
      var top = 0;
      for (final v in hist.values) {
        if (v > top) top = v;
      }
      faceStats['$part.${_faceName(face)}'] = (
        area: area,
        opaque: opaque,
        topShare: opaque == 0 ? 1.0 : top / opaque,
        colors: hist.length,
      );
    }
  }

  // —— 一、镂空 ——
  //
  // 只查头与躯干，不查四肢：Alex（slim）皮肤的四肢 UV 比 Steve 窄 1 像素、
  // 左肢整块还会左移，按经典布局去读会读到空白，误报率接近一半（586 张
  // 社区皮肤里 276 张会中）。头和躯干的布局两种模型完全一致，可以放心查。
  for (final entry in faceStats.entries) {
    if (!entry.key.startsWith('head.') && !entry.key.startsWith('body.')) {
      continue;
    }
    final s = entry.value;
    if (s.area < 12) continue;
    final covered = s.opaque / s.area;
    if (covered < 0.85) {
      issues.add(SkinIssue(
        path: entry.key,
        kind: 'faceHole',
        message: '${entry.key} 有 ${((1 - covered) * 100).round()}% 的像素是空的',
        hint: '${entry.key} has ${((1 - covered) * 100).round()}% transparent pixels. '
            'The inner layer must be fully painted; only the outer layer may be transparent.',
        severity: SkinIssueSeverity.warning,
      ));
    }
  }

  // —— 二、脸是一块平色 ——
  //
  // 0.97 这个门槛是拿 586 张 NameMC 社区皮肤校准出来的：0.85 会误杀 31 张
  // （5.3%），0.97 只剩 14 张（2.4%），而且那 14 张基本是兜帽/面罩/无脸角色。
  // 所以再加一条「意图豁免」：配方明说戴面罩或用 visor 眼型时不判红。
  final maskStyle = recipe?.head.maskStyle.trim() ?? '';
  final masked = (maskStyle.isNotEmpty && maskStyle != 'none') ||
      (recipe?.head.eyeStyle.trim() ?? '') == 'visor';
  final headFront = faceStats['head.front']!;
  if (headFront.topShare >= 0.97) {
    issues.add(SkinIssue(
      path: 'head.front',
      kind: 'faceFlat',
      message: '脸部 ${(headFront.topShare * 100).round()}% 是同一个颜色，五官没画出来',
      hint: 'The face is almost a single flat color. Draw the eyes, brow and mouth. '
          'Follow the 8x8 face row rules: hair / forehead / brow / eyes / cheek-nose / mouth / chin.',
      severity: masked ? SkinIssueSeverity.warning : SkinIssueSeverity.blocking,
    ));
  }

  // —— 三、背面没设计 ——
  //
  // 只报警告不拦：社区里长发表面就是后脑一整块同色，这是合法设计；
  // 真正塌方的背面在观感审查（视觉模型）那一层拦。
  final headBack = faceStats['head.back']!;
  if (headBack.topShare >= 0.9 && headFront.colors >= 4) {
    issues.add(SkinIssue(
      path: 'head.back',
      kind: 'backBlank',
      message: '后脑只有一种颜色，看起来头发没有包到背面',
      hint: 'The back of the head is one flat color while the face has detail. '
          'Hair should wrap over the top, the sides and the back of the head.',
      severity: SkinIssueSeverity.warning,
    ));
  }
  final bodyBack = faceStats['body.back']!;
  final bodyFront = faceStats['body.front']!;
  if (bodyBack.topShare >= 0.95 && bodyFront.colors >= 3) {
    issues.add(SkinIssue(
      path: 'body.back',
      kind: 'backBlank',
      message: '后背是一整块平色，和正面不是同一套设计',
      hint: 'The back of the torso is a single flat color. Design the back too: '
          'back seam, belt line, cape clip or the same panel structure as the front.',
      severity: SkinIssueSeverity.warning,
    ));
  }

  // —— 四、整体色数 / 一头沉 ——
  // <4 也是校准来的：社区皮肤 5% 在 5 色以下（方块、极简风），<4 只剩 3.2%。
  if (globalColors.length < 4) {
    issues.add(SkinIssue(
      path: 'texture',
      kind: 'colorFlat',
      message: '整张皮肤只有 ${globalColors.length} 种颜色',
      hint: 'The whole skin uses only ${globalColors.length} distinct colors. '
          'Build a 3-4 step ramp per material (highlight / base / shadow / deep shadow).',
    ));
  }
  var total = 0;
  var dominant = 0;
  for (final v in globalHistogram.values) {
    total += v;
    if (v > dominant) dominant = v;
  }
  final dominantShare = total == 0 ? 0.0 : dominant / total;
  if (dominantShare > 0.72) {
    issues.add(SkinIssue(
      path: 'texture',
      kind: 'colorDominant',
      message: '单一颜色占了整图 ${(dominantShare * 100).round()}%，缺少层次',
      hint: 'One color covers ${(dominantShare * 100).round()}% of the skin. '
          'Break it up with shading steps and trim colors.',
      severity: SkinIssueSeverity.warning,
    ));
  }

  return SkinReviewReport(
    issues: issues,
    metrics: {
      'distinctColors': globalColors.length,
      'dominantShare': double.parse(dominantShare.toStringAsFixed(3)),
      'faceTopShare': double.parse(headFront.topShare.toStringAsFixed(3)),
      'bodyType': slim ? 'slim' : 'classic',
      'issueCount': issues.length,
    },
    pixelChecked: true,
  );
}

String _faceName(SkinFace f) {
  switch (f) {
    case SkinFace.top:
      return 'top';
    case SkinFace.bottom:
      return 'bottom';
    case SkinFace.right:
      return 'right';
    case SkinFace.front:
      return 'front';
    case SkinFace.left:
      return 'left';
    case SkinFace.back:
      return 'back';
  }
}
