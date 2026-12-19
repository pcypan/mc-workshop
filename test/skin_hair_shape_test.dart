/// 发型「发长 / 发量」两个数值档的测试。
///
/// 只验证三件事：默认值不改变既有像素；两个档位真的改到了该改的区域
/// （发长→两鬓/后脑下端，发量→正面发际线）；解析与往返不掉值。
library;

import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';
import 'package:mc_localizer_flutter/launcher/skin_turnaround.dart';

const Map<String, dynamic> _palette = {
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
};

Map<String, dynamic> _recipe({double? length, double? volume}) => {
      'name': '绿林游侠',
      'shading': 'ramp',
      'noise': 0.0,
      'palette': _palette,
      'head': {
        'base': 'skin',
        'hairStyle': 'short',
        'hairHex': 'hair',
        'brow': 'hair',
        'mouth': 'trim',
        'eye': 'eye',
        'jaw': 'skinShade',
        if (length != null) 'hairLength': length,
        if (volume != null) 'hairVolume': volume,
      },
      'body': {'base': 'base', 'chest': 'light', 'lower': 'dark'},
      'arms': {'base': 'base', 'side': 'dark'},
      'legs': {'base': 'dark', 'boot': 'trim'},
      'outer': {'hat': 'none', 'jacket': 'base'},
    };

Future<({Uint8List rgba, int width, int height})> _rgba(Map<String, dynamic> json) async {
  final png = await paintPixelSkin(SkinRecipe.fromJson(json));
  return decodePngToRgba(png);
}

/// 两个版本在指定矩形内、指定行段的差异像素数。
int _diffInRows(({Uint8List rgba, int width, int height}) a,
    ({Uint8List rgba, int width, int height}) b, int x, int y, int w, int h) {
  var n = 0;
  for (var row = y; row < y + h; row++) {
    for (var col = x; col < x + w; col++) {
      final i = (row * a.width + col) * 4;
      if (a.rgba[i] != b.rgba[i] ||
          a.rgba[i + 1] != b.rgba[i + 1] ||
          a.rgba[i + 2] != b.rgba[i + 2] ||
          a.rgba[i + 3] != b.rgba[i + 3]) {
        n++;
      }
    }
  }
  return n;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('不写两个字段 / 写成 0，输出逐字节相同', () async {
    final none = await paintPixelSkin(SkinRecipe.fromJson(_recipe()));
    final zero = await paintPixelSkin(
        SkinRecipe.fromJson(_recipe(length: 0, volume: 0)));
    expect(zero, equals(none), reason: '默认值必须让旧配方像素完全不变');
  });

  test('发长只延长两鬓与后脑下端，不动正面发际线', () async {
    final short = await _rgba(_recipe());
    final long = await _rgba(_recipe(length: 1.0));

    // 两鬓 (0,8,8,8) 与 (16,8,8,8)、后脑 (24,8,8,8)：下半段必须变。
    expect(_diffInRows(short, long, 0, 12, 8, 4), greaterThan(0),
        reason: '右鬓 12~15 行应长出头发');
    expect(_diffInRows(short, long, 16, 12, 8, 4), greaterThan(0),
        reason: '左鬓 12~15 行应长出头发');
    expect(_diffInRows(short, long, 24, 12, 8, 4), greaterThan(0),
        reason: '后脑 12~15 行应长出头发');
    // 正面发际线第 8 行不该被发长动到（那是发量的活）。
    expect(_diffInRows(short, long, 8, 8, 8, 1), 0,
        reason: '发长不应改正面发际线');
  });

  test('发量只改正面发际线高度', () async {
    final flat = await _rgba(_recipe(volume: -1.0));
    final base = await _rgba(_recipe());
    final thick = await _rgba(_recipe(volume: 1.0));

    // 正面 8~11 行（发际线区域）必须有差异，且厚发比薄发盖得多。
    final up = _diffInRows(base, thick, 8, 8, 8, 4);
    final down = _diffInRows(base, flat, 8, 8, 8, 4);
    expect(up, greaterThan(0), reason: '发量 +1 应压厚正面发际线');
    expect(down, greaterThan(0), reason: '发量 -1 应露更多额头');
    // 两鬓下端不该被发量动到。
    expect(_diffInRows(base, thick, 0, 12, 8, 4), 0,
        reason: '发量不应改两鬓长度');
  });

  test('解析：字符串数值可用，越界被夹住', () {
    Map<String, dynamic> head(Object? len, Object? vol) {
      final r = _recipe();
      r['head'] = {
        'hairStyle': 'short',
        'hairHex': 'hair',
        'hairLength': len,
        'hairVolume': vol,
      };
      return r;
    }

    expect(SkinRecipe.fromJson(head(0.4, -0.5)).head.hairLength,
        closeTo(0.4, 1e-9));
    expect(SkinRecipe.fromJson(head('0.25', '-0.25')).head.hairLength,
        closeTo(0.25, 1e-9));
    expect(SkinRecipe.fromJson(head(9.0, -9.0)).head.hairLength, 1.0);
    expect(SkinRecipe.fromJson(head(9.0, -9.0)).head.hairVolume, -1.0);
    expect(SkinRecipe.fromJson(head('abc', 'abc')).head.hairLength, 0.0);
  });

  test('toJson 往返保留两个字段', () {
    final r = SkinRecipe.fromJson(_recipe(length: 0.6, volume: -0.3));
    final back = SkinRecipe.fromJson(
        jsonDecode(jsonEncode(r.toJson())) as Map<String, dynamic>);
    expect(back.head.hairLength, closeTo(0.6, 1e-9));
    expect(back.head.hairVolume, closeTo(-0.3, 1e-9));
  });

  test('同一档位两次生成完全一致（确定性）', () async {
    final a = await paintPixelSkin(
        SkinRecipe.fromJson(_recipe(length: 0.8, volume: 0.7)));
    final b = await paintPixelSkin(
        SkinRecipe.fromJson(_recipe(length: 0.8, volume: 0.7)));
    expect(a, equals(b));
  });

  test('发长发量取极值时头部贴图不出现空洞', () async {
    final r = SkinRecipe.fromJson(_recipe(length: 1.0, volume: 1.0));
    final png = await paintPixelSkin(r);
    final img = await decodePngToRgba(png);
    final rgba = img.rgba;
    expect(img.width, 64);
    expect(img.height, 64);
    // 头部五面（正面 8,8、两侧 0,8 / 16,8、后脑 24,8 共四行块 + 顶面 8,0）
    // 必须每个像素都不透明：行数被 clamp 之后若算错起始行，会出现透明的缝。
    var holes = 0;
    for (var y = 8; y < 16; y++) {
      for (var x = 0; x < 32; x++) {
        if (rgba[(y * 64 + x) * 4 + 3] != 255) holes++;
      }
    }
    for (var y = 0; y < 8; y++) {
      for (var x = 8; x < 16; x++) {
        if (rgba[(y * 64 + x) * 4 + 3] != 255) holes++;
      }
    }
    expect(holes, 0, reason: '头部 UV 各面不应出现透明像素');
  });
}
