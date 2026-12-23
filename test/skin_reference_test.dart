/// 参考图链路的纯函数回归：识别结果怎么拼成配方输入、图怎么压、MIME 怎么猜。
///
/// 不碰网络：`analyzeSkinReference` 需要真实多模态接口，属于 tools/ 下的
/// 实测脚本（tools/vl_ref_e2e.dart），不进单元测试。
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_image_channel.dart'
    show SkinImagePalette;
import 'package:mc_localizer_flutter/core/skin_reference.dart';
import 'package:mc_localizer_flutter/core/vision_chat.dart';

void main() {
  const analysis = SkinReferenceAnalysis(
    subject: 'ultraman',
    descriptionEn:
        'Silver and red armored giant. White sleeveless top with red shoulder '
        'plates and gold buttons, red trousers, silver gauntlets with gold trim, '
        'black belt with gold buckle.',
    colors: {
      'skin': '#E8BD93',
      'inner_garment': '#F4F4F4',
      'outer_garment': '#C0C0C0',
      'trim': '#00008B',
      'emblem': '#FF0000',
      'boots': '', // 图上没有 —— 必须被跳过，不能当成颜色写出去
    },
    tags: ['ultraman', 'silver', 'red', 'armor'],
    genderHint: 'male',
    frameHint: 'full_body',
  );

  group('toRecipePromptClause', () {
    test('把分区色逐条写给配方模型，并点名映射到配方字段', () {
      final clause = analysis.toRecipePromptClause();
      expect(clause, contains('Silver and red armored giant.'));
      expect(clause, contains('- skin: #E8BD93'));
      expect(clause, contains('- inner garment: #F4F4F4'));
      expect(clause, contains('- outer garment: #C0C0C0'));
      // 映射关系是外层能不能画出边界的关键，缺了会退化成一块同色。
      expect(clause, contains('inner garment → body.base'));
      expect(clause, contains('outer garment → outer.jacket and outer.sleeves'));
      expect(clause, contains('Set outer.garmentStyle to "open"'));
      expect(clause, contains('never collapse'));
      // 空 hex 的靴子不能被写成一行色值。
      expect(clause, isNot(contains('- boots: ')));
    });

    test('本地采样只作偏差校正，明确禁止当成额外衣服色', () {
      const withSample = SkinReferenceAnalysis(
        subject: 'hero',
        descriptionEn: 'Red hero.',
        colors: {'inner_garment': '#FF0000'},
        tags: const [],
        genderHint: 'unknown',
        frameHint: 'full_body',
        sampled: SkinImagePalette(
          swatches: const ['#6E5D44', '#9CAEBF'],
          width: 900,
          height: 600,
        ),
      );
      final clause = withSample.toRecipePromptClause();
      expect(clause, contains('#6E5D44'));
      expect(clause, contains('not as additional garment colors'));
    });

    test('只有描述没有分区色时，不硬塞空的映射段', () {
      const descOnly = SkinReferenceAnalysis(
        subject: 'blob',
        descriptionEn: 'A blue blob.',
        colors: {},
        tags: const [],
        genderHint: 'unknown',
        frameHint: 'face_only',
      );
      final clause = descOnly.toRecipePromptClause();
      expect(clause.startsWith('A blue blob.'), isTrue);
      expect(clause, isNot(contains('Observed colors')));
      expect(descOnly.hasColors, isFalse);
      expect(descOnly.isPartialFrame, isTrue);
    });

    test('只有一层衣物时不逼配方模型造出第二层外套', () {
      const single = SkinReferenceAnalysis(
        subject: 'suit hero',
        descriptionEn: 'Silver and red armored giant in one tight suit.',
        colors: {'inner_garment': '#C0C0C0', 'trim': '#00008B'},
        tags: const [],
        genderHint: 'male',
        frameHint: 'full_body',
      );
      final clause = single.toRecipePromptClause();
      expect(clause, contains('- inner garment: #C0C0C0'));
      expect(clause, isNot(contains('- outer garment: ')));
      expect(clause, isNot(contains('outer garment → outer.jacket')));
      expect(clause, isNot(contains('never collapse')));
      expect(clause, contains('Only one garment layer is visible'));
    });
  });

  group('dropDuplicateOuterLayer', () {
    test('内外层同色时丢掉外层，按单层处理', () {
      final out = dropDuplicateOuterLayer(
        const {'inner_garment': '#C0C0C0', 'outer_garment': '#C0C0C0', 'trim': '#00008B'},
      );
      expect(out.containsKey('outer_garment'), isFalse);
      expect(out['inner_garment'], '#C0C0C0');
      expect(out['trim'], '#00008B');
    });

    test('几乎同色（单通道差 ≤10）也视为同一层', () {
      final out = dropDuplicateOuterLayer(
        const {'inner_garment': '#C0C0C0', 'outer_garment': '#C6C4C1'},
      );
      expect(out.containsKey('outer_garment'), isFalse);
    });

    test('明确不同的两层照常保留', () {
      const input = {'inner_garment': '#F4F4F4', 'outer_garment': '#C0C0C0'};
      final out = dropDuplicateOuterLayer(input);
      expect(out['outer_garment'], '#C0C0C0');
      expect(out['inner_garment'], '#F4F4F4');
    });
  });

  group('isPartialFrame', () {
    test('只看得到上半身/头时不当作全身配色', () {
      expect(
        const SkinReferenceAnalysis(
          subject: 'a',
          descriptionEn: 'a',
          colors: {},
          tags: [],
          genderHint: 'unknown',
          frameHint: 'upper_body',
        ).isPartialFrame,
        isTrue,
      );
      expect(analysis.isPartialFrame, isFalse);
      // 模型给了没见过的 frame_hint 时按"全身"处理，不误报警。
      expect(
        const SkinReferenceAnalysis(
          subject: 'a',
          descriptionEn: 'a',
          colors: {},
          tags: [],
          genderHint: 'unknown',
          frameHint: 'unknown',
        ).isPartialFrame,
        isFalse,
      );
    });
  });

  group('sniffImageMime', () {
    test('认 png / jpeg / webp 文件头，认不出时退回 png', () {
      final png = Uint8List.fromList([0x89, 0x50, 0x4E, 0x47, 13, 10, 26, 10]);
      final jpeg = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, 0, 0x10]);
      final webp = Uint8List.fromList([
        0x52, 0x49, 0x46, 0x46, 0x24, 0x00, 0x00, 0x00, //
        0x57, 0x45, 0x42, 0x50,
      ]);
      expect(sniffImageMime(png), 'image/png');
      expect(sniffImageMime(jpeg), 'image/jpeg');
      expect(sniffImageMime(webp), 'image/webp');
      expect(sniffImageMime(Uint8List.fromList([1, 2, 3])), 'image/png');
    });
  });

  group('shrinkImageForVision', () {
    test('已经够小的图原样返回，不做无谓重编码', () async {
      final small = await _solidPng(64, 64);
      final out = await shrinkImageForVision(small);
      expect(identical(out, small), isTrue);
    });

    test('超大照片按长边缩到上限内，输出仍是 PNG', () async {
      final big = await _solidPng(2400, 1600);
      final out = await shrinkImageForVision(big, maxEdge: 900);
      expect(out.length, lessThan(big.length));
      expect(sniffImageMime(out), 'image/png');
      final dims = await _decodeSize(out);
      expect(dims.$1, lessThanOrEqualTo(900));
      expect(dims.$2, lessThanOrEqualTo(900));
      // 比例要保持，不能被压变形。
      expect((dims.$1 / dims.$2 - 2400 / 1600).abs(), lessThan(0.02));
    });

    test('空字节和坏字节都不抛异常（交给服务端报错）', () async {
      expect(await shrinkImageForVision(Uint8List(0)), isEmpty);
      final junk = Uint8List.fromList(List<int>.filled(64, 7));
      expect((await shrinkImageForVision(junk)).length, 64);
    });
  });

  group('refineColorsWithSample', () {
    test('荧光概念色被拉向同色相的真实采样色', () {
      final out = refineColorsWithSample(
        {'trim': '#0000FF'},
        const ['#060628', '#191D73', '#6E5D44'],
      );
      final hsv = _hsv(out['trim']!);
      expect(hsv.$1, closeTo(240, 6), reason: '色相必须守住"这是蓝的"');
      expect(hsv.$3, lessThan(0.95),
          reason: '明度要被拉下来，否则还是荧光条');
      expect(out['trim'], isNot('#0000FF'));
    });

    test('中性色（银白盔甲）完全不碰', () {
      final out = refineColorsWithSample(
        {'outer_garment': '#C0C0C0', 'inner_garment': '#F4F4F4'},
        const ['#6E5D44', '#7D8F9B'],
      );
      expect(out['outer_garment'], '#C0C0C0');
      expect(out['inner_garment'], '#F4F4F4');
    });

    test('没有同色相的采样色时原样保留，绝不跨色相硬套', () {
      // 只有墙纸棕/背景灰：红色不能被染成棕色。
      final out = refineColorsWithSample(
        {'emblem': '#FF0000'},
        const ['#6E5D44', '#7D8F9B', '#CBBB9C'],
      );
      expect(out['emblem'], '#FF0000');
    });

    test('没有采样结果时原样返回（采样失败不该改色）', () {
      final input = {'trim': '#0000FF'};
      expect(refineColorsWithSample(input, const []), same(input));
    });

    test('非法 hex 原样透传，不崩', () {
      final out = refineColorsWithSample(
        {'trim': 'NOT_A_COLOR'},
        const ['#060628'],
      );
      expect(out['trim'], 'NOT_A_COLOR');
    });
  });

  group('missingZones / 半身像先验', () {
    const halfBody = SkinReferenceAnalysis(
      subject: 'hero',
      descriptionEn: 'Red armored hero, upper body only.',
      colors: {'inner_garment': '#F4F4F4', 'hair': '#222222'},
      tags: const [],
      genderHint: 'unknown',
      frameHint: 'upper_body',
    );

    test('缺哪些部位要能点出来', () {
      expect(halfBody.missingZones, contains('boots'));
      expect(halfBody.missingZones, contains('belt'));
      expect(halfBody.missingZones, isNot(contains('hair')));
      // 样板里模型没报 hair/eye/belt，它们就该算"没观察到"。
      expect(analysis.missingZones, contains('belt'));
      expect(analysis.missingZones, isNot(contains('inner_garment')));
    });

    test('半身像 + 已知角色：把内置配方的先验色写进提示词', () {
      final clause = halfBody.toRecipePromptClause(
        priorColors: {'boots': '#8B0000', 'belt': '#101010'},
        priorName: '钢铁侠',
      );
      expect(clause, contains('Not visible in this image'));
      expect(clause, contains('boots #8B0000'));
      expect(clause, contains('belt #101010'));
      expect(clause, contains('钢铁侠'));
    });

    test('半身像 + 未知角色：不许换色系，跟着上半身走', () {
      final clause = halfBody.toRecipePromptClause();
      expect(clause, contains('Do not invent a contrasting color scheme'));
      expect(clause, contains('dark or neutral end'));
    });

    test('全身图不写「看不到」段，避免把漏报当缺失', () {
      final clause = analysis.toRecipePromptClause(
        priorColors: {'boots': '#8B0000'},
      );
      expect(clause, isNot(contains('Not visible in this image')));
    });
  });

  group('extractJsonObject', () {
    test('能剥掉 ```json 围栏与前后废话', () {
      const raw = 'Sure, here it is:\n```json\n{"subject":"x","colors":{}}\n```\nHope it helps.';
      final json = extractJsonObject(raw);
      expect(json, isNotNull);
      expect(json!['subject'], 'x');
    });

    test('裸 JSON 直接解析', () {
      expect(extractJsonObject('{"a":1}')!['a'], 1);
    });

    test('没有 JSON 时返回 null，不会瞎造一个', () {
      expect(extractJsonObject('I cannot see the image.'), isNull);
    });
  });
}

/// `#RRGGBB` → (h, s, v)，与 lib 里同一套口径，供断言用。
(double, double, double) _hsv(String hex) {
  final t = hex.replaceAll('#', '');
  final r = int.parse(t.substring(0, 2), radix: 16) / 255;
  final g = int.parse(t.substring(2, 4), radix: 16) / 255;
  final b = int.parse(t.substring(4, 6), radix: 16) / 255;
  final max = [r, g, b].reduce((x, y) => x > y ? x : y);
  final min = [r, g, b].reduce((x, y) => x < y ? x : y);
  final d = max - min;
  var h = 0.0;
  if (d > 0) {
    if (max == r) {
      h = 60 * (((g - b) / d) % 6);
    } else if (max == g) {
      h = 60 * ((b - r) / d + 2);
    } else {
      h = 60 * ((r - g) / d + 4);
    }
  }
  if (h < 0) h += 360;
  return (h, max == 0 ? 0 : d / max, max);
}

/// 造一张纯色 PNG（尺寸可控），用于压图测试。
Future<Uint8List> _solidPng(int w, int h) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble()),
    Paint()..color = const Color(0xFF3366CC),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(w, h);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return data!.buffer.asUint8List();
}

Future<(int, int)> _decodeSize(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  final w = frame.image.width;
  final h = frame.image.height;
  frame.image.dispose();
  return (w, h);
}