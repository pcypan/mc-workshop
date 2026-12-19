/// 成图观感审查：把四视图交给视觉模型，只问三个能二元判定的问题。
///
/// ## 为什么不用文字描述式评审
///
/// 「你觉得这张皮肤怎么样」这类开放提问，模型会给出通顺但无法执行的评语
/// （"整体不错，细节可以更丰富"），既不能变成像素改动，也无法统计。所以这里
/// 把问题压到三个**看图片就能点头/摇头**的判定，每个判定直接对应一条缺陷：
///
/// | 判定 | 不通过时 | 为什么值得拦 |
/// |---|---|---|
/// | `head_shape_ok` | 后脑/两侧是光头方块 | 远处只看剪影，头是最大的辨识点 |
/// | `back_designed` | 背面是一块平色 | 多人游戏里玩家一半时间背对镜头 |
/// | `flat_block` | 某一大块是纯色没细节 | 「色板型失败」的直接症状 |
///
/// 刻意不问「像不像某个角色」：那是配色先验的问题，属于参考图/图像模型那条
/// 线，视觉模型在这件事上没有稳定判断力，问了只会引入噪声。
library;

import 'dart:convert';
import 'dart:typed_data';

import '../core/skin_part_flat.dart' show flatSkinParts;
import '../core/vision_chat.dart'
    show VisionChatConfig, VisionChatException, chatWithImage;
import 'skin_review.dart' show SkinIssue, SkinReviewReport;
import 'skin_turnaround.dart' show SkinTurnaround;

/// 视觉审查的 system prompt。
///
/// 三条硬约束都是为了让输出可解析：
/// - 只输出一个 JSON，不写评语；
/// - 三个字段必须是 true/false；
/// - 不确定时按「通过」判 —— 宁可漏拦，也不要用误判去驱动回炉。
const String kSkinLookSystem = '''
You are a quality inspector for Minecraft skins. You receive ONE image: a
turnaround sheet of the same skin in four orthographic views, left to right:
FRONT, BACK, RIGHT PROFILE, LEFT PROFILE. The model is a blocky humanoid
(Steve/Alex). Judge only what is visible.

Answer exactly three yes/no questions:
1. head_shape_ok - does the head read as a designed character head (hair, hat,
   hood, helmet or crest covering the top and sides), rather than a bare
   single-color cube?
2. back_designed - does the BACK view show deliberate design (hair covering the
   back of the head, clothing seams, belt, cape, or panels), rather than one
   flat color?
3. flat_block - is any MAJOR body area (torso, an arm, a leg) a single flat
   color with no shading or detail at all? (true means yes, it is flat)

Rules:
- Output ONLY one JSON object, no markdown fence, no prose.
- All three values must be true or false.
- A sheet that is one uniform color everywhere is never a pass: set
  head_shape_ok false, back_designed false, flat_block true.
- Any torso / arm / leg painted in exactly one color, top to bottom, counts as
  flat even if the color itself looks nice.
- If you cannot tell from the image, answer true (pass). Do not guess.
- "note" is at most 20 English words naming the worst area, or "none".

Schema:
{"head_shape_ok": true, "back_designed": true, "flat_block": false, "worst_part": "none", "note": "none"}
''';

/// 三个判定的结果。
class SkinLookVerdict {
  const SkinLookVerdict({
    required this.headShapeOk,
    required this.backDesigned,
    required this.flatBlock,
    this.worstPart = 'none',
    this.note = '',
  });

  final bool headShapeOk;
  final bool backDesigned;
  final bool flatBlock;
  final String worstPart;
  final String note;

  Map<String, Object?> toJson() => {
        'head_shape_ok': headShapeOk,
        'back_designed': backDesigned,
        'flat_block': flatBlock,
        'worst_part': worstPart,
        'note': note,
      };
}

/// 解析模型输出（容忍代码围栏与前后废话）。
SkinLookVerdict? parseLookVerdict(String raw) {
  var s = raw.trim();
  final fence = s.indexOf('{');
  final last = s.lastIndexOf('}');
  if (fence < 0 || last <= fence) return null;
  s = s.substring(fence, last + 1);
  final Map<String, dynamic> map;
  try {
    final decoded = jsonDecode(s);
    if (decoded is! Map<String, dynamic>) return null;
    map = decoded;
  } catch (_) {
    return null;
  }
  bool? flag(String key) {
    final v = map[key];
    if (v is bool) return v;
    if (v is String) {
      final t = v.trim().toLowerCase();
      if (t == 'true' || t == 'yes') return true;
      if (t == 'false' || t == 'no') return false;
    }
    return null;
  }

  final head = flag('head_shape_ok');
  final back = flag('back_designed');
  final flat = flag('flat_block');
  if (head == null || back == null || flat == null) return null;
  return SkinLookVerdict(
    headShapeOk: head,
    backDesigned: back,
    flatBlock: flat,
    worstPart: '${map['worst_part'] ?? 'none'}'.trim(),
    note: '${map['note'] ?? ''}'.trim(),
  );
}

/// 一次观感审查的结果。
///
/// [report] 为 null 表示「没审成」，原因在 [skipReason]。**调用方必须把原因
/// 展示出来**：静默跳过是真实踩过的坑 —— 开关开着、日志一个字没有，用户只会
/// 觉得「审查在跑但没什么用」，实际是一次都没调用成功（多半是视觉模型名没配上）。
///
/// [configIssue] 为 true 表示是配置层面的问题（没 Key / 没视觉模型），
/// 值得用醒目提示而不是普通日志 —— 这种不会自己好，必须人去改。
class SkinLookOutcome {
  const SkinLookOutcome.skipped(String reason, {this.configIssue = false})
      : report = null,
        skipReason = reason;

  const SkinLookOutcome.reviewed(SkinReviewReport this.report)
      : skipReason = '',
        configIssue = false;

  final SkinReviewReport? report;
  final String skipReason;
  final bool configIssue;

  bool get skipped => report == null;
}

/// 四视图的配色统计，给「糊图预检」用。
///
/// 为什么要预检：实机验证时喂一张纯灰四视图给 Qwen3-VL，它回的是三个
/// 全通过（prompt 里那句「不确定判 true」被它当成了保险），于是「一片平色」
/// 这种最典型的失败根本拦不住。模型判断可以被绕，像素不会 —— 所以先用
/// 颜色分布兜底，再问模型。
class SkinSheetColorStats {
  const SkinSheetColorStats({required this.distinct, required this.topShare});

  /// 不透明像素里出现过多少种颜色。
  final int distinct;

  /// 最多的那一种颜色占全部不透明像素的比例（0～1）。
  final double topShare;

  /// 一眼就知道是糊图：几乎没有配色，或者一片颜色盖住全图。
  bool get looksBlank => distinct <= 2 || topShare >= 0.97;
}

SkinSheetColorStats skinSheetColorStats(Uint8List rgba) {
  final counts = <int, int>{};
  var opaque = 0;
  for (var i = 0; i + 3 < rgba.length; i += 4) {
    if (rgba[i + 3] < 8) continue;
    opaque++;
    final key = (rgba[i] << 16) | (rgba[i + 1] << 8) | rgba[i + 2];
    counts[key] = (counts[key] ?? 0) + 1;
  }
  if (opaque == 0) return const SkinSheetColorStats(distinct: 0, topShare: 1);
  var top = 0;
  for (final v in counts.values) {
    if (v > top) top = v;
  }
  return SkinSheetColorStats(distinct: counts.length, topShare: top / opaque);
}

/// 跑一次观感审查。
///
/// 失败一律降级成「跳过 + 原因」，绝不能让审查本身把生成搞失败。
Future<SkinLookOutcome> reviewSkinLook(
  VisionChatConfig cfg,
  SkinTurnaround sheet, {
  bool slim = false,
  /// 原始 64×64 皮肤贴图。给了就做「逐部件单色」预检：整张四视图的兜底拦不住
  /// 「头画得细、躯干一整块纯色」这种最常见的失败。
  Uint8List? skinRgba,
  Duration timeout = const Duration(seconds: 60),
}) async {
  if (cfg.baseUrl.trim().isEmpty) {
    return const SkinLookOutcome.skipped('翻译接口还没填地址', configIssue: true);
  }
  if (cfg.apiKey.trim().isEmpty) {
    return const SkinLookOutcome.skipped('翻译接口还没填 Key', configIssue: true);
  }
  if (cfg.model.trim().isEmpty) {
    return const SkinLookOutcome.skipped(
      '没有可用的视觉模型（这家接口推不出默认值，翻译模型也不是多模态）',
      configIssue: true,
    );
  }
  final stats = skinSheetColorStats(sheet.rgba);
  if (stats.looksBlank) {
    final pct = (stats.topShare * 100).round();
    return SkinLookOutcome.reviewed(SkinReviewReport(
      issues: [
        SkinIssue(
          path: 'texture',
          kind: 'lookBlankSheet',
          message: '整张四视图只有 ${stats.distinct} 种颜色，其中一种占 $pct%，'
              '基本是一片平色',
          hint: 'The whole sheet is nearly one color. Give the skin a real '
              'palette (base / secondary / accent) and a 3-step shading ramp on '
              'every major area before rendering again.',
        ),
      ],
      metrics: {
        'source': 'precheck',
        'distinctColors': stats.distinct,
        'topShare': stats.topShare,
        'issueCount': 1,
      },
      pixelChecked: true,
    ));
  }
  // —— 逐部件预检：整张兜底之上再挑「某一大块没画」 ——
  if (skinRgba != null) {
    final flats = flatSkinParts(skinRgba);
    if (flats.isNotEmpty) {
      final worst = flats.first;
      final parts = flats.map((f) => f.label).join('、');
      return SkinLookOutcome.reviewed(SkinReviewReport(
        issues: [
          SkinIssue(
            path: 'texture',
            kind: 'flatPart',
            message: '${flats.length} 个部位是一整块平色（$parts；'
                '${worst.label} 只有 ${worst.distinct} 种颜色、'
                '一种占 ${(worst.topShare * 100).round()}%）',
            hint: 'These areas are one flat color with no shading: $parts. '
                'Paint a 3-step shading ramp (base / shade / highlight) plus a '
                'seam or panel line on each of them before rendering again.',
          ),
        ],
        metrics: {
          'source': 'precheck',
          'flatParts': flats.map((f) => f.label).toList(),
          'flatCount': flats.length,
          'issueCount': 1,
        },
        pixelChecked: true,
      ));
    }
  }
  Uint8List png;
  try {
    png = await sheet.toPng();
  } catch (e) {
    return SkinLookOutcome.skipped('四视图渲染失败：$e');
  }
  String raw;
  try {
    raw = await chatWithImage(
      cfg,
      imageBytes: png,
      systemPrompt: kSkinLookSystem,
      userText: 'Body type: ${slim ? 'slim (Alex)' : 'classic (Steve)'}. '
          'Inspect this turnaround sheet and answer the three questions.',
      temperature: 0,
      maxTokens: 300,
      timeout: timeout,
    );
  } on VisionChatException catch (e) {
    return SkinLookOutcome.skipped(e.message);
  } catch (e) {
    return SkinLookOutcome.skipped('视觉接口调用失败：$e');
  }
  final verdict = parseLookVerdict(raw);
  if (verdict == null) {
    return SkinLookOutcome.skipped(
      '视觉模型没按要求回三个 true/false（该模型可能不支持看图）',
    );
  }

  final issues = <SkinIssue>[];
  if (!verdict.headShapeOk) {
    issues.add(const SkinIssue(
      path: 'head.silhouette',
      kind: 'lookHeadBare',
      message: '头部剪影是光头方块，头发/帽子没包住头顶和两侧',
      hint: 'The rendered head reads as a bare cube. Make hair or a hat cover the '
          'top, the sides and the back of the head (outer layer), so the silhouette '
          'is recognizable from a distance.',
    ));
  }
  if (!verdict.backDesigned) {
    issues.add(const SkinIssue(
      path: 'body.back',
      kind: 'lookBackBlank',
      message: '背面是一块平色，没有设计',
      hint: 'The back view is flat. Design the back: hair over the back of the head, '
          'a back seam, belt line, or the same panel structure as the front.',
    ));
  }
  if (verdict.flatBlock) {
    issues.add(SkinIssue(
      path: verdict.worstPart == 'none' ? 'texture' : verdict.worstPart,
      kind: 'lookFlatBlock',
      message: '${verdict.worstPart == 'none' ? '某一大块' : verdict.worstPart} 是纯色没有细节',
      hint: 'A major area is a single flat color with no shading. Add a 3-4 step '
          'ramp (highlight / base / shadow) and one structural detail there.',
    ));
  }
  return SkinLookOutcome.reviewed(SkinReviewReport(
    issues: issues,
    metrics: {
      'source': 'vision',
      'worstPart': verdict.worstPart,
      'note': verdict.note,
      'issueCount': issues.length,
    },
    pixelChecked: true,
  ));
}
