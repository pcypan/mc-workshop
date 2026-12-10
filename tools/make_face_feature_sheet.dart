// 验证 v12 面部特征（A 组填空白行 + B 组眼型结构化）**真的画出了差异**。
//
// 为什么需要这个脚本：字段接上但渲染分支不生效，是这个项目最容易犯的错
// （见 `skin_edge_light_audit.dart` 的教训——那种「看起来改了但没生效」
// 的方案只有量化验证才能戳穿）。单元测试只能证明「字段为默认值时像素不变」，
// 证明不了「字段为非默认值时像素变了」。
//
// 做法：拿一份基准配方，逐个叠加单个新字段渲染，统计正面脸 8×8 区域的
// 像素变化数。变化数为 0 = 该字段没生效，直接判失败。
//
// 输出：`D:/MCWorkshop/_skin_face_feature.png`
//   每行一个变体：原图 | 改后 | 正面脸放大 8 倍
//
// 用法：flutter test tools/make_face_feature_sheet.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const int _scale = 6;
const int _faceScale = 16;
const int _pad = 8;
const String _out = 'D:/MCWorkshop/_skin_face_feature.png';

/// 正面脸 UV 区：x 8..15, y 8..15。
const int _fx = 8;
const int _fy = 8;
const int _fw = 8;
const int _fh = 8;

/// 基准配方：一个"干净"的可见人脸角色——ramp 着色、detailed 结构眼、
/// 无面罩、无发冠，便于观察面部特征的单独效果。
Map<String, dynamic> _baseRecipe() => {
      'name': 'Face Base',
      'palette': {
        'base': '#7A8CA8',
        'dark': '#3A4354',
        'light': '#C9D4E2',
        'accent': '#E0B45C',
        'accent2': '#5C87C0',
        'eye': '#3FA9D8',
        'glow': '#F5E27A',
        'trim': '#232833',
        'skin': '#E8BC96',
        'hair': '#3B2E28',
        'cloth': '#5A6B82',
      },
      'head': {
        'base': 'skin',
        'crest': 'none',
        'crestStyle': 'none',
        'foreheadGem': 'none',
        'eyeStyle': 'detailed',
        'eye': 'eye',
        'jaw': '#C99A76',
        'brow': 'trim',
        'mouth': 'trim',
        'mouthStyle': 'line',
        'blush': 'none',
        'nose': 'none',
        'scar': 'none',
        'beard': 'none',
      },
      'body': {
        'base': 'cloth',
        'chest': 'accent2',
        'side': 'dark',
        'inner': 'none',
        'emblem': 'accent',
        'lower': 'dark',
        'pattern': 'none',
      },
      'arms': {'base': 'cloth', 'shoulder': 'dark', 'side': 'dark'},
      'legs': {'base': 'cloth', 'center': 'none', 'side': 'dark'},
      'outer': {
        'hat': 'none',
        'hatStyle': 'none',
        'jacket': 'none',
        'sleeves': 'none',
        'pants': 'none',
        'glasses': 'none',
        'rampSteps': 5,
      },
      'cape': {'enabled': false},
    };

SkinRecipe _parse(Map<String, dynamic> json) => normalizeRenderFields(
      ensurePatternFromDescription(
        normalizeEnumFields(
          ensureInnerDetail(parseRecipeResponse(jsonEncode(json))),
        ),
        json['name'] as String? ?? '',
      ),
    );

/// 在基准配方上叠加一组头部覆盖字段。
SkinRecipe _with(Map<String, dynamic> overrides) {
  final j = _baseRecipe();
  final head = Map<String, dynamic>.from(j['head'] as Map);
  head.addAll(overrides);
  j['head'] = head;
  return _parse(j);
}

final List<({String label, Map<String, dynamic> ov})> _variants = [
  (label: 'base', ov: const {}),
  (label: 'faceAccent', ov: const {'faceAccent': 'glow'}),
  (label: 'jaw round', ov: const {'jawStyle': 'round'}),
  (label: 'jaw jawline', ov: const {'jawStyle': 'jawline'}),
  (label: 'jaw chin', ov: const {'jawStyle': 'chin'}),
  (label: 'eye almond', ov: const {'eyeShape': 'almond'}),
  (label: 'eye wide', ov: const {'eyeShape': 'wide'}),
  (label: 'eye half', ov: const {'eyeShape': 'half'}),
  (label: 'eye sharp', ov: const {'eyeShape': 'sharp'}),
  (label: 'eye round', ov: const {'eyeShape': 'round'}),
  (label: 'pupil vertical', ov: const {'pupilStyle': 'vertical'}),
  (label: 'pupil round', ov: const {'pupilStyle': 'round'}),
  (label: 'pupil none', ov: const {'pupilStyle': 'none'}),
  (label: 'heterochromia', ov: const {'eyeColorL': 'glow', 'eyeColorR': 'accent'}),
];

void main() {
  test('面部新字段必须真实改变正面脸像素', () async {
    final baseImg = await _render(_with(const {}));
    final report = <String, int>{};

    for (final v in _variants) {
      final img = await _render(_with(v.ov));
      final diff = _faceDiffCount(baseImg, img);
      report[v.label] = diff;
      // ignore: avoid_print
      print('${v.label.padRight(18)} 正面脸变化像素 = $diff');
      if (v.label != 'base') {
        expect(diff, greaterThan(0), reason: '${v.label} 没有改变正面脸任何像素，字段未生效');
      } else {
        expect(diff, 0, reason: 'base 变体不该有差异');
      }
    }

    await _writeSheet(baseImg, report.keys.toList());
    // ignore: avoid_print
    print('\n对照图已写出：$_out');
  }, timeout: const Timeout(Duration(minutes: 10)));
}

/// 只用正面脸 8×8 区域比对——身体/外层的变化不该计入面部字段的效果。
int _faceDiffCount(Uint8List a, Uint8List b) {
  var n = 0;
  for (var y = _fy; y < _fy + _fh; y++) {
    for (var x = _fx; x < _fx + _fw; x++) {
      final i = (y * 64 + x) * 4;
      for (var c = 0; c < 3; c++) {
        if (a[i + c] != b[i + c]) {
          n++;
          break;
        }
      }
    }
  }
  return n;
}

Future<Uint8List> _render(SkinRecipe r) async {
  final png = await paintPixelSkin(r);
  final codec = await ui.instantiateImageCodec(Uint8List.fromList(png));
  final frame = await codec.getNextFrame();
  final data = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  frame.image.dispose();
  return data!.buffer.asUint8List();
}

Future<void> _writeSheet(Uint8List baseImg, List<String> labels) async {
  // 每行：整体原尺寸 | 改后原尺寸 | 正面脸放大
  final tileW = 64 * _scale;
  final faceW = _fw * _faceScale;
  final rowH = 64 * _scale + _pad;
  final rowW = _pad + tileW + _pad + tileW + _pad + faceW + _pad;
  final sheetW = rowW;
  final sheetH = (_pad + rowH) * labels.length + _pad;

  final sheet = Uint8List(sheetW * sheetH * 4);
  for (var i = 0; i < sheet.length; i += 4) {
    sheet[i] = 24;
    sheet[i + 1] = 26;
    sheet[i + 2] = 30;
    sheet[i + 3] = 255;
  }

  void blitRect(Uint8List src, int ox, int oy, int sx0, int sy0, int sw, int sh,
      int scale) {
    for (var y = 0; y < sh * scale; y++) {
      final sy = sy0 + y ~/ scale;
      for (var x = 0; x < sw * scale; x++) {
        final sx = sx0 + x ~/ scale;
        if (sx >= 64 || sy >= 64) continue;
        final si = (sy * 64 + sx) * 4;
        final dx = ox + x;
        final dy = oy + y;
        if (dx >= sheetW || dy >= sheetH) continue;
        final di = (dy * sheetW + dx) * 4;
        sheet[di] = src[si];
        sheet[di + 1] = src[si + 1];
        sheet[di + 2] = src[si + 2];
        sheet[di + 3] = 255;
      }
    }
  }

  for (var i = 0; i < labels.length; i++) {
    final oy = _pad + rowH * i;
    final cur = await _render(_with(_variants[i].ov));
    // 左：基准原尺寸
    blitRect(baseImg, _pad, oy, 0, 0, 64, 64, _scale);
    // 中：当前变体原尺寸
    blitRect(cur, _pad + tileW + _pad, oy, 0, 0, 64, 64, _scale);
    // 右：当前变体正面脸放大
    blitRect(cur, _pad + tileW + _pad + tileW + _pad, oy, _fx, _fy, _fw, _fh,
        _faceScale);
  }

  final png = await _encodePng(sheet, sheetW, sheetH);
  File(_out).writeAsBytesSync(png);
}

Future<Uint8List> _encodePng(Uint8List rgba, int w, int h) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  final img = await _decodeRaw(rgba, w, h);
  canvas.drawImage(img, ui.Offset.zero, ui.Paint());
  img.dispose();
  final pic = recorder.endRecording();
  final out = await pic.toImage(w, h);
  final bytes = await out.toByteData(format: ui.ImageByteFormat.png);
  out.dispose();
  pic.dispose();
  return bytes!.buffer.asUint8List();
}

Future<ui.Image> _decodeRaw(Uint8List rgba, int w, int h) {
  final c = Completer<ui.Image>();
  ui.decodeImageFromPixels(rgba, w, h, ui.PixelFormat.rgba8888, c.complete);
  return c.future;
}
