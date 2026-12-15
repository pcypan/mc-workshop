/// 参考图 → 皮肤配方的「看懂这张图」环节。
///
/// 与 `skin_image_channel.dart` 的分工：
///
/// - `skin_image_channel` 是**文生图**路线：让图像模型画一张新立绘，再从立绘
///   采主色。它解决的是「文字模型没见过这个角色」；
/// - 这里是**用户自带参考图**路线：图是事实，谁也不用画，只需要「看懂」。
///
/// 实测结论（决定了这里的做法）：
///
/// 1. 视觉模型能稳定给出分层描述（内层/外层/描边/靴/腰带/纹章），并且守
///    `NOT_VISIBLE` 不瞎编 —— 但它报的 hex 是**概念正色**（蓝就报 `#0000FF`），
///    不是照片实测色；
/// 2. 本地 `paletteFromPng` 在**白底立绘**上很准，在**真实照片**上会采到背景
///    墙、阴影、肤色，把衣服色挤掉。
///
/// 所以两边都要，但角色不同：**视觉模型定「哪个部位是什么色」，本地采样定
/// 「这个色到底偏多少」**。前者给分区语义，后者给偏差校正。任何一边缺了都
/// 能降级，不阻断主流程。
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'skin_image_channel.dart';
import 'vision_chat.dart';

/// 视觉模型的系统指令。
///
/// 三条硬约束都是踩过的坑：
/// - `NOT_VISIBLE`：不写这条，模型会给半身像脑补靴子和腰带；
/// - 「忽略背景与高光」：不写这条，真实照片会报出墙灰和反光白；
/// - 「只输出一个 JSON」：不写这条，模型会先夸两句再给 JSON。
const String kSkinReferenceSystemPrompt = '''
You are a visual analyst for Minecraft pixel-art skin design. You read one
reference image of a character and report what you actually see.

Rules:
1. Output ONLY one JSON object. No markdown fence, no prose before or after.
2. Describe only what is visible. If a body part is not visible in the image,
   write exactly "NOT_VISIBLE" for its text field and "" for its color field.
   Never guess a boot or belt that is not in the frame.
3. For colors, report the flat mid-tone of the part, as a 6-digit hex without
   "#". Ignore background pixels, cast shadows and specular highlights.
4. Separate inner garment from outer garment ONLY when two layers are visibly
   stacked. If the character wears a coat, jacket, cape or armor over a shirt,
   the shirt is the inner garment and the coat is the outer garment. For a
   single-layer outfit (bodysuit, jumpsuit, dress, full armor with nothing
   under it), report it as inner_garment and leave outer_garment as "" — do
   not copy the same garment into both fields.
5. Keep hex values distinct between inner and outer layers whenever the image
   shows two different fabrics; never report the same or near-identical hex
   for both. When only one layer exists, outer_garment must be "".

JSON schema:
{
  "subject": "short english name",
  "description_en": "70-95 words: hair/head, eye color, skin tone, inner garment, outer garment, trim/accent parts, boots, belt, emblem, body build",
  "tags": ["6-10 short english tags"],
  "gender_hint": "male | female",
  "frame_hint": "face_only | upper_body | full_body",
  "colors": {
    "skin": "RRGGBB",
    "hair": "RRGGBB",
    "eye": "RRGGBB",
    "inner_garment": "RRGGBB",
    "outer_garment": "RRGGBB (empty string when no second layer is visible)",
    "trim": "RRGGBB",
    "boots": "RRGGBB",
    "belt": "RRGGBB",
    "emblem": "RRGGBB"
  }
}
''';

/// 视觉模型对一张参考图的解读结果。
class SkinReferenceAnalysis {
  const SkinReferenceAnalysis({
    required this.subject,
    required this.descriptionEn,
    required this.colors,
    required this.tags,
    required this.genderHint,
    required this.frameHint,
    this.sampled,
  });

  /// 角色名（模型自己起的，只用于日志与配方 name 提示）。
  final String subject;

  /// 英文外观描述，直接作为配方模型的输入。
  final String descriptionEn;

  /// 部位 → `#RRGGBB`。缺失的部位不会出现在 map 里。
  final Map<String, String> colors;

  final List<String> tags;

  /// `male` / `female` / `unknown`。**不可直接采信**：实测女性角色也会被判
  /// male，页面上应让用户手动开关优先。
  final String genderHint;

  /// `face_only` / `upper_body` / `full_body`。半身像时下半身配色靠猜。
  final String frameHint;

  /// 本地像素采样结果（校正用，可能为 null）。
  final SkinImagePalette? sampled;

  bool get hasColors => colors.isNotEmpty;

  /// 图上明确看不到下半身 —— 此时不应让模型的「靴子/腰带」猜测主导配色。
  bool get isPartialFrame => frameHint == 'face_only' || frameHint == 'upper_body';

  /// 图上没有观察到的部位（`NOT_VISIBLE` 或模型干脆没报）。
  ///
  /// 这份清单必须显式交给配方模型，否则它会「礼貌地」自己编一套靴子和腰带：
  /// 实测半身人像的产出常常是「上半身对得上、下半身突然换了个色系」。
  List<String> get missingZones => [
        for (final zone in zoneLabels.keys)
          if (!colors.containsKey(zone)) zone,
      ];

  /// 部位名 → 中文，用于日志与提示。
  static const Map<String, String> zoneLabels = {
    'skin': '肤色',
    'hair': '头发',
    'eye': '眼睛',
    'inner_garment': '内层衣物',
    'outer_garment': '外层衣物',
    'trim': '描边/镶边',
    'boots': '靴子',
    'belt': '腰带',
    'emblem': '纹章',
  };

  /// 拼给配方模型的输入串。
  ///
  /// 关键点：**不能只给描述**。只给描述时配方模型会把 `garmentStyle` 留在
  /// `auto`，款式靠猜；把分区色明确写出来，并点名「内层/外层必须是两个色」，
  /// 外层才会从「一块同色」变成「一件有边界的衣服」。
  ///
  /// [priorColors]：已知角色（命中内置标准配方）缺失部位的先验色。半身像
  /// 看不到靴子时，与其让模型自由发挥，不如告诉它「这个角色的靴子是 #xxxxxx」。
  /// [priorName]：先验来源的角色名，只用于让提示词读起来有指代。
  /// [fullPrior]：全量软先验开关 —— 为 true 且给了 [priorColors] 时，把该角色
  /// 内置标准配方的整份配色（所有部位，不只缺失部位）都写进提示词，作为
  /// 「拿不准时往这儿靠」的软参考；图上明确观察到的颜色仍然优先。
  String toRecipePromptClause({
    Map<String, String>? priorColors,
    String? priorName,
    bool fullPrior = false,
  }) {
    final buf = StringBuffer();
    buf.writeln(descriptionEn.trim());

    if (colors.isNotEmpty) {
      buf.writeln();
      buf.writeln('Observed colors in the reference image (hex):');
      for (final zone in zoneLabels.keys) {
        final hex = colors[zone];
        if (hex == null || hex.isEmpty) continue;
        buf.writeln('- ${zone.replaceAll('_', ' ')}: $hex');
      }
      buf.writeln();
      // 分区色只写图上真正观察到的部位：给缺失部位也留一行映射，模型会顺手
      // 给它编个颜色（半身像的靴子、单层衣物的外层都是这么来的）。
      void mapLine(String zone, String text) {
        final hex = colors[zone];
        if (hex == null || hex.isEmpty) return;
        buf.writeln(text);
      }

      buf.writeln('Map these observations into the recipe:');
      mapLine('inner_garment', '- inner garment → body.base (and palette.base)');
      mapLine('outer_garment', '- outer garment → outer.jacket and outer.sleeves');
      mapLine('trim', '- trim → palette.accent / palette.trim / outer.hatTrim');
      mapLine('boots', '- boots → legs.boot');
      mapLine('belt', '- belt → legs.belt and outer.belt, buckle from trim');
      mapLine('emblem', '- emblem → body.emblem');
      mapLine('hair', '- hair → palette.hair, outer.hat by hatStyle');
      mapLine('skin', '- skin → palette.skin / palette.skinShade');

      final hasInner = colors['inner_garment']?.isNotEmpty == true;
      final hasOuter = colors['outer_garment']?.isNotEmpty == true;
      if (hasInner && hasOuter) {
        buf.writeln(
          'Set outer.garmentStyle to "open" when the outer garment is worn open '
          'over the inner one, "panel" when it is closed but trimmed, and '
          '"outline" when only edges of it are visible.',
        );
        buf.writeln(
          'Inner and outer garment must stay two different colors; never collapse '
          'them into one.',
        );
      } else if (hasInner || hasOuter) {
        buf.writeln(
          'Only one garment layer is visible: do not invent a second contrasting '
          'garment. Leave outer.garmentStyle at "auto" (or "full" for a tight '
          'suit) and outer.jacket/outer.sleeves at "auto" or the same family as '
          'the one garment colour.',
        );
      }
    }

    final swatches = sampled?.swatches ?? const <String>[];
    if (swatches.isNotEmpty) {
      buf.writeln();
      buf.writeln(
        'A local pixel sample of the same image found these hues '
        '(${swatches.join(', ')}). They include background and skin tones, so '
        'use them only to judge how far the observed colors above should be '
        'shaded — not as additional garment colors.',
      );
    }

    // —— 图上没有的部位：先验优先，其次才是「跟着上半身走」 ——
    //
    // 只在**半身像/头像**时写这一段。全身图里模型偶尔漏报某个部位（比如没提
    // 纹章），那不是"看不到"，写进提示词反而误导。
    //
    // 不写这一段的后果很具体：半身像看不到靴子、腰带、裤腿，模型会各显神通
    // 地编，常见结果是下半身换了一个完全不同的色系（上半身冷灰、下半身暖棕）。
    const priorZones = [
      'boots',
      'belt',
      'inner_garment',
      'outer_garment',
      'trim',
      'hair',
    ];
    final missing = isPartialFrame
        ? [
            for (final zone in priorZones)
              if (!colors.containsKey(zone)) zone,
          ]
        : const <String>[];
    if (missing.isNotEmpty) {
      final prior = priorColors ?? const <String, String>{};
      final usable = <String>[];
      for (final zone in missing) {
        final hex = prior[zone];
        if (hex != null && hex.trim().isNotEmpty) usable.add('$zone $hex');
      }
      buf.writeln();
      buf.writeln(
        'Not visible in this image: ${missing.map((z) => z.replaceAll('_', ' ')).join(', ')}.',
      );
      if (usable.isNotEmpty) {
        final who = (priorName ?? '').trim();
        buf.writeln(
          'This character${who.isEmpty ? '' : ' ($who)'} has a known canonical '
          'design; use these colors for the parts the image does not show: '
          '${usable.join(', ')}. Keep every other field consistent with the '
          'observed colors above.',
        );
      } else {
        buf.writeln(
          'Do not invent a contrasting color scheme for them: continue the '
          'observed palette, using its dark or neutral end for boots and belt, '
          'and keep garmentStyle consistent with the upper body.',
        );
      }
    }

    // —— 全量软先验（可选开关）——
    //
    // 默认只在半身像的缺失部位用先验；开了这个开关（且角色命中内置配方）时，
    // 把整套标准配色都摊给配方模型，让它对「看不太清」的部位（阴影、遮挡、
    // 反光）有处可依。措辞必须压住模型：图上看清的色优先，先验只兜底。
    if (fullPrior && priorColors != null && priorColors.isNotEmpty) {
      final entries = <String>[];
      for (final zone in zoneLabels.keys) {
        final hex = priorColors[zone]?.trim() ?? '';
        if (hex.isNotEmpty) entries.add('${zone.replaceAll('_', ' ')} $hex');
      }
      if (entries.isNotEmpty) {
        final who = (priorName ?? '').trim();
        buf.writeln();
        buf.writeln(
          'The character${who.isEmpty ? '' : ' ($who)'} has a known canonical '
          'design. As a soft prior only, its palette is: ${entries.join(', ')}. '
          'Where the reference image clearly shows a part, the observed color '
          'above wins; use the canonical color only for parts the image does '
          'not show or leaves unclear (shadows, highlights, occlusion).',
        );
      }
    }
    return buf.toString().trim();
  }

  @override
  String toString() =>
      'SkinReferenceAnalysis($subject, colors=${colors.length}, '
      'frame=$frameHint, gender=$genderHint)';
}

/// 把参考图缩到视觉模型友好的尺寸并统一成 PNG。
///
/// 为什么要缩：手机照片 13.8MB，直接 base64 是 19MB，网关必然拒绝；
/// 缩到长边 900 后实测只有几百 KB，识别质量没有肉眼可见的差别。
/// 已经够小的图原样返回，避免无谓的重编码。
Future<Uint8List> shrinkImageForVision(
  Uint8List bytes, {
  int maxEdge = 900,
}) async {
  if (bytes.isEmpty) return bytes;
  ui.Image? probe;
  try {
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    probe = frame.image;
  } catch (_) {
    // 解不开就原样发，让服务端去报错，至少错误信息更准确。
    return bytes;
  }
  final w = probe.width;
  final h = probe.height;
  probe.dispose();
  if (w <= maxEdge && h <= maxEdge) return bytes;

  final longest = w > h ? w : h;
  final scale = maxEdge / longest;
  final tw = (w * scale).round().clamp(1, maxEdge);
  final th = (h * scale).round().clamp(1, maxEdge);
  try {
    final codec =
        await ui.instantiateImageCodec(bytes, targetWidth: tw, targetHeight: th);
    final frame = await codec.getNextFrame();
    final data = await frame.image.toByteData(format: ui.ImageByteFormat.png);
    frame.image.dispose();
    if (data == null) return bytes;
    return data.buffer.asUint8List();
  } catch (_) {
    return bytes;
  }
}

/// 按文件头猜 MIME。视觉接口对 `data:` 前缀的类型很挑，猜错会被 400。
String sniffImageMime(Uint8List bytes) {
  if (bytes.length >= 8 &&
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4E &&
      bytes[3] == 0x47) {
    return 'image/png';
  }
  if (bytes.length >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8) {
    return 'image/jpeg';
  }
  if (bytes.length >= 12 &&
      bytes[0] == 0x52 &&
      bytes[1] == 0x49 &&
      bytes[2] == 0x46 &&
      bytes[3] == 0x46 &&
      bytes[8] == 0x57 &&
      bytes[9] == 0x45 &&
      bytes[10] == 0x42 &&
      bytes[11] == 0x50) {
    return 'image/webp';
  }
  return 'image/png';
}

/// 看懂一张参考图：视觉描述 + 分区色 + 本地采样。
///
/// 失败语义分两级：
/// - 视觉调用失败 → 抛 [VisionChatException]，由调用方决定是否回退到纯文字；
/// - 本地采样失败 → 只是 [SkinReferenceAnalysis.sampled] 为 null，不影响返回。
Future<SkinReferenceAnalysis> analyzeSkinReference(
  VisionChatConfig cfg, {
  required Uint8List imageBytes,
  String? hintText,
  Duration timeout = const Duration(seconds: 120),
}) async {
  final shrunk = await shrinkImageForVision(imageBytes);
  final mime = sniffImageMime(shrunk);

  final userText = StringBuffer(
    'Analyze this character for a Minecraft pixel skin.',
  );
  final hint = (hintText ?? '').trim();
  if (hint.isNotEmpty) {
    // 用户写的角色名往往是「这是什么角色」的唯一线索，必须带给模型；
    // 但要提醒它别拿先验覆盖图上看到的东西。
    userText.write(
      '\nThe user calls this character: $hint. Use it only to name the subject; '
      'the colors must still come from the image itself.',
    );
  }

  final raw = await chatWithImage(
    cfg,
    imageBytes: shrunk,
    mimeType: mime,
    systemPrompt: kSkinReferenceSystemPrompt,
    userText: userText.toString(),
    timeout: timeout,
  );

  final json = extractJsonObject(raw);
  if (json == null) {
    throw const VisionChatException(
      '视觉模型没有返回可解析的 JSON，请换一个多模态模型再试。',
    );
  }

  final rawColors = <String, String>{};
  final rawColorsJson = json['colors'];
  if (rawColorsJson is Map) {
    for (final entry in rawColorsJson.entries) {
      final key = '${entry.key}'.trim().toLowerCase();
      if (!SkinReferenceAnalysis.zoneLabels.containsKey(key)) continue;
      final hex = _normalizeHex(entry.value);
      if (hex != null) rawColors[key] = hex;
    }
  }

  final description = _stringOr(json['description_en'], '');
  if (description.isEmpty && rawColors.isEmpty) {
    throw const VisionChatException(
      '视觉模型认出了图，但没给出可用的外观描述或配色。',
    );
  }

  final tags = <String>[];
  final rawTags = json['tags'];
  if (rawTags is List) {
    for (final t in rawTags) {
      final s = '$t'.trim();
      if (s.isNotEmpty) tags.add(s);
    }
  }

  SkinImagePalette? sampled;
  try {
    // 采样只是校正参考，失败不影响主流程。
    sampled = await paletteFromPng(imageBytes);
  } catch (_) {
    sampled = null;
  }

  // 视觉模型报的 hex 是概念正色（蓝就报 #0000FF），直接用会渲染出荧光条纹；
  // 本地采样拿到的是这张图真实的明暗与饱和度。两者结合才是「图上是什么色」。
  final colors = dropDuplicateOuterLayer(
    Map<String, String>.from(
      refineColorsWithSample(
        rawColors,
        sampled?.swatches ?? const <String>[],
      ),
    ),
  );

  return SkinReferenceAnalysis(
    subject: _stringOr(json['subject'], ''),
    descriptionEn: description,
    colors: colors,
    tags: tags,
    genderHint: _genderOf(json['gender_hint']),
    frameHint: _frameOf(json['frame_hint']),
    sampled: sampled,
  );
}

/// 丢掉与内层同色的外层衣物色。
///
/// 视觉模型偶尔把同一身连体衣/全身装甲同时写进内层和外层（实测奥特曼：
/// 两层都是 `#C0C0C0`）。同色外层没有独立信息，交给配方反而会多盖一层
/// 同色壳，平白生出明暗条纹；这种输入按「只有一层衣物」处理。
///
/// 只在两色几乎一致（单通道差 ≤ 10）时才丢；明确不同的两件衣服照常保留。
Map<String, String> dropDuplicateOuterLayer(Map<String, String> colors) {
  final inner = colors['inner_garment'];
  final outer = colors['outer_garment'];
  if (inner == null || outer == null) return colors;
  if (!_hexesClose(inner, outer, tolerance: 10)) return colors;
  return Map<String, String>.from(colors)..remove('outer_garment');
}

bool _hexesClose(String a, String b, {required int tolerance}) {
  final ha = a.trim().replaceAll('#', '');
  final hb = b.trim().replaceAll('#', '');
  if (ha.length != 6 || hb.length != 6) return false;
  for (var i = 0; i < 6; i += 2) {
    final ca = int.tryParse(ha.substring(i, i + 2), radix: 16);
    final cb = int.tryParse(hb.substring(i, i + 2), radix: 16);
    if (ca == null || cb == null) return false;
    if ((ca - cb).abs() > tolerance) return false;
  }
  return true;
}

String _stringOr(Object? v, String fallback) {
  if (v is String) {
    final t = v.trim();
    if (t.isNotEmpty && t.toUpperCase() != 'NOT_VISIBLE') return t;
  }
  return fallback;
}

/// `#aabbcc` / `aabbcc` / `AABBCC` / `"NOT_VISIBLE"` → `#AABBCC` 或 null。
String? _normalizeHex(Object? v) {
  if (v is! String) return null;
  var t = v.trim().replaceAll('#', '').toUpperCase();
  if (t.length == 3) {
    // 简写 rgb → rrggbb
    t = t.split('').map((c) => '$c$c').join();
  }
  if (!RegExp(r'^[0-9A-F]{6}$').hasMatch(t)) return null;
  return '#$t';
}

/// 用本地像素采样给视觉模型报的色「降调」。
///
/// 为什么必须有这一步：视觉模型报的是**概念正色** —— 蓝就报 `#0000FF`、
/// 红就报 `#FF0000`。这套色直接进配方，64×64 上会渲染成荧光条纹，跟照片
/// 里那件深海军蓝的衣服完全不是一回事（实测奥特曼立绘：`#0000FF` 描边
/// 渲染出来是几道亮蓝条）。
///
/// 做法是有意保守的：
/// - 只在**色相接近**（≤20°）的采样色之间找参照，绝不跨色相硬套 ——
///   真实照片的采样里混着墙纸棕、背景灰，跨色相套会把衣服染成背景色；
/// - 只把饱和度与明度往采样值拉一半（并夹在 `S≤0.82`、`V∈[0.26,0.80]`），
///   色相仍用视觉模型的判断。任一边单独都不够可信，各退一步最稳；
/// - 采样色是中性灰（S<0.15）时**完全不碰**：银白盔甲、白衬衫就该是银白，
///   拉向"画面平均色"只会把它染脏。
///
/// [swatches] 为空、没有色相接近的采样色、或者原色本身是中性色时，原样返回。
Map<String, String> refineColorsWithSample(
  Map<String, String> colors,
  List<String> swatches,
) {
  if (colors.isEmpty || swatches.isEmpty) return colors;
  final samples = <_Hsv>[];
  for (final s in swatches) {
    final hsv = _parseHsv(s);
    if (hsv != null) samples.add(hsv);
  }
  if (samples.isEmpty) return colors;

  final out = <String, String>{};
  for (final entry in colors.entries) {
    final hsv = _parseHsv(entry.value);
    // 中性色（银/白/黑/灰）不动：这类"没有色相"的颜色最容易被采样带偏。
    if (hsv == null || hsv.s < 0.15) {
      out[entry.key] = entry.value;
      continue;
    }
    _Hsv? best;
    var bestDist = double.infinity;
    for (final s in samples) {
      if (s.s < 0.12) continue; // 采样里的灰不是这件衣服的色
      final dh = _hueDistance(hsv.h, s.h);
      if (dh > 20) continue;
      if (dh < bestDist) {
        bestDist = dh;
        best = s;
      }
    }
    if (best == null) {
      out[entry.key] = entry.value;
      continue;
    }
    final s = (((hsv.s + best.s) / 2).clamp(0.0, 0.82));
    final v = (((hsv.v + best.v) / 2).clamp(0.26, 0.80));
    out[entry.key] = _toHex(_Hsv(hsv.h, s, v));
  }
  return out;
}

/// 色相环上的最短距离（0–180°）。
double _hueDistance(double a, double b) {
  final d = (a - b).abs() % 360;
  return d > 180 ? 360 - d : d;
}

class _Hsv {
  const _Hsv(this.h, this.s, this.v);
  final double h; // 0–360
  final double s; // 0–1
  final double v; // 0–1
}

_Hsv? _parseHsv(String hex) {
  var t = hex.trim().replaceAll('#', '');
  if (t.length == 3) t = t.split('').map((c) => '$c$c').join();
  if (!RegExp(r'^[0-9A-Fa-f]{6}$').hasMatch(t)) return null;
  final r = int.parse(t.substring(0, 2), radix: 16) / 255;
  final g = int.parse(t.substring(2, 4), radix: 16) / 255;
  final b = int.parse(t.substring(4, 6), radix: 16) / 255;
  final max = [r, g, b].reduce((x, y) => x > y ? x : y);
  final min = [r, g, b].reduce((x, y) => x < y ? x : y);
  final delta = max - min;
  var h = 0.0;
  if (delta > 0) {
    if (max == r) {
      h = 60 * (((g - b) / delta) % 6);
    } else if (max == g) {
      h = 60 * ((b - r) / delta + 2);
    } else {
      h = 60 * ((r - g) / delta + 4);
    }
  }
  if (h < 0) h += 360;
  return _Hsv(h, max == 0 ? 0 : delta / max, max);
}

String _toHex(_Hsv c) {
  final v = c.v;
  final s = c.s;
  final i = (c.h / 60).floor();
  final f = c.h / 60 - i;
  final p = v * (1 - s);
  final q = v * (1 - s * f);
  final t = v * (1 - s * (1 - f));
  final (r, g, b) = switch (i % 6) {
    0 => (v, t, p),
    1 => (q, v, p),
    2 => (p, v, t),
    3 => (p, q, v),
    4 => (t, p, v),
    _ => (v, p, q),
  };
  String h2(double x) =>
      (x * 255).round().clamp(0, 255).toRadixString(16).padLeft(2, '0').toUpperCase();
  return '#${h2(r)}${h2(g)}${h2(b)}';
}

String _genderOf(Object? v) {
  final t = '${v ?? ''}'.trim().toLowerCase();
  if (t == 'male' || t == 'female') return t;
  return 'unknown';
}

String _frameOf(Object? v) {
  final t = '${v ?? ''}'.trim().toLowerCase();
  if (t == 'face_only' || t == 'upper_body' || t == 'full_body') return t;
  return 'unknown';
}