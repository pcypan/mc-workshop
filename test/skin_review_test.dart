/// 成图审查的守卫：规格层、像素层、四视图渲染、观感判定解析。
///
/// 守四件事：
/// 1. 一份「按 v9 规则写全」的配方能通过规格审查（阈值别把人正常设计判红）；
/// 2. 退化成一块色板的配方会被拦下，且整改清单里带得出路径；
/// 3. 画出来是纯色的贴图会被像素层抓到；
/// 4. 四视图把左臂画在正确的一侧（镜像几何不能反）。
library;

import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';
import 'package:mc_localizer_flutter/launcher/skin_look_review.dart';
import 'package:mc_localizer_flutter/launcher/skin_review.dart';
import 'package:mc_localizer_flutter/launcher/skin_turnaround.dart';

/// 一份「规则写全」的配方：10 个色键、四级明度、接缝八项以上。
Map<String, dynamic> goodRecipeJson() => {
      'name': 'Test Ranger',
      'palette': {
        'skin': '#E8BD93',
        'skinShade': '#C79A72',
        'base': '#2E6B4F',
        'dark': '#1F4A36',
        'light': '#3F8663',
        'accent': '#D9A441',
        'accent2': '#8C3B2E',
        'eye': '#1A2A22',
        'glow': '#F2E2B8',
        'trim': '#14211B',
        'hair': '#4A3325',
      },
      'head': {
        'base': 'skin',
        'hairStyle': 'bob',
        'hairHex': 'hair',
        'brow': 'hair',
        'mouth': 'trim',
        'eye': 'eye',
        'jaw': 'skinShade',
      },
      'body': {
        'base': 'base',
        'chest': 'light',
        'side': 'dark',
        'inner': 'dark',
        'emblem': 'accent',
        'lower': 'dark',
      },
      'arms': {
        'base': 'base',
        'shoulder': 'accent',
        'side': 'dark',
        'wrist': 'accent2',
        'lower': 'dark',
      },
      'legs': {
        'base': 'dark',
        'center': 'trim',
        'side': 'dark',
        'boot': 'trim',
        'belt': 'accent2',
      },
      'outer': {
        'hat': 'none',
        'jacket': 'base',
        'cuffs': 'accent2',
      },
    };

SkinRecipe buildGood() => SkinRecipe.fromJson(goodRecipeJson());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('规格审查', () {
    test('写全的配方通过，且没有阻塞项', () {
      final r = reviewRecipe(buildGood());
      expect(r.blocking, isEmpty, reason: r.issues.map((i) => i.message).join(' / '));
      expect(r.pass, isTrue);
      expect(r.metrics['seamPresent'], greaterThanOrEqualTo(kMinSeams));
    });

    test('接缝全空 + 四级同色 → 拦下并给出路径', () {
      final bad = SkinRecipe.fromJson({
        'name': 'Flat',
        'palette': {
          'only': '#808080',
          'eye': '#000000',
        },
        'head': {'base': 'only', 'brow': 'none', 'mouth': 'none'},
        'body': {'base': 'only'},
        'arms': {'base': 'only'},
        'legs': {'base': 'only'},
        'outer': {'hat': 'none', 'jacket': 'none', 'cuffs': 'none'},
      });
      final r = reviewRecipe(bad);
      expect(r.pass, isFalse);
      final kinds = r.blocking.map((i) => i.kind).toSet();
      expect(kinds, contains('seamMissing'));
      expect(kinds, contains('ladderDegenerate'));

      final prompt = r.toRepairPrompt();
      expect(prompt, contains('REPAIR ROUND'));
      expect(prompt, contains('body.emblem'));
    });

    test('预警项不进整改清单', () {
      final good = buildGood();
      // 只制造一条 warning：调色板砍到 5 个（其余引用变成解析不到 → blocking，
      // 所以这里直接手工造一份 report）。
      const report = SkinReviewReport(
        issues: [
          SkinIssue(
            path: 'palette',
            kind: 'paletteThin',
            message: '薄',
            hint: 'thin',
            severity: SkinIssueSeverity.warning,
          ),
        ],
        metrics: {},
      );
      expect(report.pass, isTrue);
      expect(report.toRepairPrompt(), isEmpty);
      expect(good.palette.length, greaterThan(5));
    });
  });

  group('像素审查', () {
    test('纯色贴图会被判成色板和平脸', () {
      final rgba = Uint8List(64 * 64 * 4);
      for (var i = 0; i < rgba.length; i += 4) {
        rgba[i] = 0x88;
        rgba[i + 1] = 0x88;
        rgba[i + 2] = 0x88;
        rgba[i + 3] = 0xFF;
      }
      final r = reviewSkinRgba(rgba);
      final kinds = r.issues.map((i) => i.kind).toSet();
      expect(kinds, contains('colorFlat'));
      expect(kinds, contains('faceFlat'));
      expect(r.pass, isFalse);
      expect(r.metrics['distinctColors'], 1);
    });

    test('按 UV 画出来的正常皮肤不会被判成平脸', () async {
      final png = await paintPixelSkin(buildGood());
      final r = await reviewSkinPng(png);
      expect(r.pixelChecked, isTrue);
      expect(
        r.issues.where((i) => i.kind == 'faceFlat'),
        isEmpty,
        reason: '正常配方画出来的脸不应该是纯色',
      );
    });
  });

  group('四视图渲染', () {
    test('左臂的正面画在正视图右侧、背面画在背视图左侧', () {
      final skin = Uint8List(64 * 64 * 4);
      // 左臂的正面和背面都涂红：正视图读 front 面，背视图读 back 面。
      for (final face in [SkinFace.front, SkinFace.back]) {
        final rect = skinFaceRect('leftArm', face);
        for (var y = rect.y; y < rect.y + rect.h; y++) {
          for (var x = rect.x; x < rect.x + rect.w; x++) {
            final i = (y * 64 + x) * 4;
            skin[i] = 0xFF; // R
            skin[i + 3] = 0xFF;
          }
        }
      }
      const scale = 12;
      final sheet = renderTurnaroundRgba(skin, scale: scale);
      expect(sheet.width, greaterThan(0));

      int pixelAt(int logicalX, int logicalY) {
        final px = logicalX * scale + 2;
        final py = logicalY * scale + 2;
        final i = (py * sheet.width + px) * 4;
        return sheet.rgba[i];
      }

      // 正视图面板从 x=1 起；左臂在 dx=12，所以逻辑 x 13–16。
      expect(pixelAt(14, 12), 0xFF, reason: '正视图右侧应是左臂');
      // 背视图面板从 1+16+2=19 起；左臂在 dx=0，逻辑 x 19–22。
      expect(pixelAt(20, 12), 0xFF, reason: '背视图左侧应是左臂');
    });
  });

  group('观感判定解析', () {
    test('容忍代码围栏与前后废话', () {
      final v = parseLookVerdict('''
Sure, here it is:
```json
{"head_shape_ok": true, "back_designed": false, "flat_block": false, "worst_part": "body", "note": "back is flat"}
```
''');
      expect(v, isNotNull);
      expect(v!.headShapeOk, isTrue);
      expect(v.backDesigned, isFalse);
      expect(v.worstPart, 'body');
    });

    test('字符串 true/false 也认，缺字段返回 null', () {
      expect(parseLookVerdict('{"head_shape_ok":"true","back_designed":"no","flat_block":"false"}'),
          isNotNull);
      expect(parseLookVerdict('{"head_shape_ok":true}'), isNull);
      expect(parseLookVerdict('not json'), isNull);
    });

    test('JSON 可往返', () {
      const v = SkinLookVerdict(
          headShapeOk: false, backDesigned: true, flatBlock: true);
      final round =
          parseLookVerdict(jsonEncode(v.toJson()));
      expect(round!.headShapeOk, isFalse);
      expect(round.flatBlock, isTrue);
    });
  });

  test('PNG 编解码往返保持尺寸', () async {
    final skin = Uint8List(64 * 64 * 4);
    for (var i = 0; i < skin.length; i += 4) {
      skin[i + 3] = 0xFF;
    }
    final turn = SkinTurnaround(skin, 64, 64);
    final png = await turn.toPng();
    final back = await decodePngToRgba(png);
    expect(back.width, 64);
    expect(back.rgba.length, 64 * 64 * 4);
    // 顺带确认 dart:ui 解码路径可用（审查依赖它）。
    expect(back.rgba[3], 0xFF);
    expect(ui.PixelFormat.rgba8888, isNotNull);
  });
}
