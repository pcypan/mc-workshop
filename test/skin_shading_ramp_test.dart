/// 着色色阶（ramp）回归测试。
///
/// 背景：用户反馈「生成的皮肤层次不够分明」。实测发现根因是每个材质只用
/// 一个纯色填充，整张皮肤只有 8–12 种颜色，而真实手绘皮肤有 124–672 种。
/// 这里锁住改进后的关键性质，防止后续重构悄悄退回平涂。
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

/// 从 PNG 解出 RGBA 与尺寸。
Future<(List<int>, int, int)> _decode(List<int> png) async {
  final codec = await ui.instantiateImageCodec(Uint8List.fromList(png));
  final frame = await codec.getNextFrame();
  final data =
      await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  return (data!.buffer.asUint8List().toList(), frame.image.width,
      frame.image.height);
}

/// 画一张皮肤并返回 PNG 字节。
Future<List<int>> _exportPng(SkinRecipe r) async {
  final png = await paintPixelSkin(r);
  return png.toList();
}

/// 测试里序列化配方用（避免直接依赖 dart:convert 的导出符号）。
String parseJsonEncodeForTest(Map<String, dynamic> m) {
  final buf = StringBuffer('{');
  var first = true;
  m.forEach((k, v) {
    if (!first) buf.write(',');
    first = false;
    buf.write('"$k":');
    if (v is Map) {
      buf.write(parseJsonEncodeForTest(v.cast<String, dynamic>()));
    } else if (v is String) {
      buf.write('"${v.replaceAll('"', r'\"')}"');
    } else {
      buf.write('$v');
    }
  });
  buf.write('}');
  return buf.toString();
}

/// 统计不透明像素的唯一颜色数。
int _colorCount(List<int> px, int w, int h) {
  final s = <int>{};
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = (y * w + x) * 4;
      if (px[i + 3] < 8) continue;
      s.add((px[i] << 16) | (px[i + 1] << 8) | px[i + 2]);
    }
  }
  return s.length;
}

const _baseRecipe = '''
{
  "palette": {"skin":"#E8BD93","steel":"#8A9BB0","trim":"#22262E"},
  "head": {"base":"skin","eyeStyle":"normal","eye":"trim","jaw":"skin"},
  "body": {"base":"steel","chest":"steel","lower":"steel"},
  "arms": {"base":"steel","lower":"steel"},
  "legs": {"base":"steel","boot":"steel"}
}''';

void main() {
  group('着色模式解析', () {
    test('缺省 shading 为 flat（旧配方外观不变）', () {
      expect(parseRecipeResponse(_baseRecipe).shading, 'flat');
    });

    test('shading=ramp 被识别', () {
      final r = parseRecipeResponse(
          _baseRecipe.replaceFirst('{', '{"shading":"ramp",'));
      expect(r.shading, 'ramp');
    });

    test('非法 shading 值降级为 flat（不让脏数据改变外观）', () {
      for (final bad in ['rampx', 'RAMP?', '1', 'yes']) {
        final r = parseRecipeResponse(
            '{"shading":"$bad",${_baseRecipe.substring(1)}');
        expect(r.shading, 'flat', reason: '值 $bad 应降级');
      }
    });

    test('noise 缺失为 0，非法为 0，超上限被夹到 0.2', () {
      expect(parseRecipeResponse(_baseRecipe).noise, 0);
      expect(
          parseRecipeResponse('{"noise":"abc",${_baseRecipe.substring(1)}')
              .noise,
          0);
      expect(
          parseRecipeResponse('{"noise":9.9,${_baseRecipe.substring(1)}').noise,
          0.2);
      expect(
          parseRecipeResponse('{"noise":0.08,${_baseRecipe.substring(1)}').noise,
          0.08);
    });

    test('toJson 往返保留 shading 与 noise', () {
      final r = parseRecipeResponse(
          '{"shading":"ramp","noise":0.07,${_baseRecipe.substring(1)}');
      final back = parseRecipeResponse(
          parseJsonEncodeForTest(r.toJson()));
      expect(back.shading, 'ramp');
      expect(back.noise, closeTo(0.07, 1e-9));
    });
  });

  group('色阶绘制', () {
    test('ramp 模式颜色数远超 flat（本次改进的核心）', () async {
      final flat = parseRecipeResponse(_baseRecipe);
      final ramp = parseRecipeResponse(
          '{"shading":"ramp","noise":0.08,${_baseRecipe.substring(1)}');

      final (fp, fw, fh) = await _decode(await _exportPng(flat));
      final (rp, rw, rh) = await _decode(await _exportPng(ramp));
      final fc = _colorCount(fp, fw, fh);
      final rc = _colorCount(rp, rw, rh);

      expect(fc, lessThan(20), reason: 'flat 应保持少色（约 10 种）');
      expect(rc, greaterThan(150), reason: 'ramp 应产生大量过渡色');
      expect(rc, greaterThan(fc * 10), reason: '提升应是数量级的');
    });

    test('ramp 模式下六面朝向有明度差（体积感）', () async {
      final ramp = parseRecipeResponse(
          '{"shading":"ramp","noise":0,${_baseRecipe.substring(1)}');
      final (px, w, h) = await _decode(await _exportPng(ramp));

      double lumAt(int x, int y) {
        final i = (y * w + x) * 4;
        return (0.299 * px[i] + 0.587 * px[i + 1] + 0.114 * px[i + 2]) / 255;
      }

      // 头部：顶面(8,0) 应明显亮于 底面(16,0)。
      final top = lumAt(12, 4);
      final bottom = lumAt(20, 4);
      expect(top, greaterThan(bottom + 0.05),
          reason: '头顶应亮于头底（顶面受光最强）');

      // 头部：正面(8,8) 应亮于 侧面(0,8)。
      // 取样避开第 11–12 行：那里是眼睛（深色），会把明度拉成 0.08。
      final front = lumAt(12, 9);
      final side = lumAt(4, 9);
      expect(front, greaterThan(side + 0.03),
          reason: '正面应亮于侧面（侧面受光最少）');
    });

    test('同配方同噪声两次生成像素完全一致（可复现）', () async {
      final r = parseRecipeResponse(
          '{"shading":"ramp","noise":0.09,${_baseRecipe.substring(1)}');
      final a = await _exportPng(r);
      final b = await _exportPng(r);
      expect(a, equals(b), reason: '噪声必须是确定性哈希，不能每次不同');
    });

    test('noise=0 时仍是确定且无抖动', () async {
      final r = parseRecipeResponse(
          '{"shading":"ramp","noise":0,${_baseRecipe.substring(1)}');
      final a = await _exportPng(r);
      final b = await _exportPng(r);
      expect(a, equals(b));
    });

    test('ramp 不改 UV 布局：头正面(8,8)仍是脸部区域', () async {
      final r = parseRecipeResponse(
          '{"shading":"ramp","noise":0.05,${_baseRecipe.substring(1)}');
      final (px, w, h) = await _decode(await _exportPng(r));
      // 脸部中央（第 9 行额头，避开眼睛与嘴）应为可见肤色系。
      final i = (9 * w + 12) * 4;
      expect(px[i + 3], greaterThan(200), reason: '面部不应被画成透明');
      expect(px[i] + px[i + 1] + px[i + 2], greaterThan(120),
          reason: '面部不应被画成纯黑');
    });
  });

  group('色阶工具', () {
    test('ShadeRamp 9 阶由暗到亮单调递增', () {
      // 5 → 9 阶：旧 5 阶（0.62/0.78/1.00/1.16/1.32）跨度太窄，最亮 1.32 在
      // 明度 0.55 的主色上只到 0.69，出不了近白高光，躯干明度跨度只有 0.24，
      // 而真人手绘中位数 0.64。现取 0.40..1.58 共 9 阶，跨度落在 0.75 上下，
      // 与手绘同一档，同时步长压到 ~0.15 一档，段与段之间还能看出台阶。
      final ramp = ShadeRamp(const ui.Color(0xFF808080));
      expect(ramp.length, 9);
      var prev = -1.0;
      for (var i = 0; i < ramp.length; i++) {
        final v = ramp.step(i).toARGB32();
        final lum = ((v >> 16) & 0xFF) + ((v >> 8) & 0xFF) + (v & 0xFF);
        expect(lum, greaterThan(prev), reason: '第 $i 阶应亮于前一阶');
        prev = lum.toDouble();
      }
    });

    test('forLight 端点取到最暗/最亮阶', () {
      final ramp = ShadeRamp(const ui.Color(0xFF808080));
      expect(ramp.forLight(0).toARGB32(), ramp.darkest.toARGB32());
      expect(ramp.forLight(1).toARGB32(), ramp.brightest.toARGB32());
    });

    test('forLight 越界输入被夹住，不抛异常', () {
      final ramp = ShadeRamp(const ui.Color(0xFF808080));
      expect(() => ramp.forLight(-5), returnsNormally);
      expect(() => ramp.forLight(99), returnsNormally);
    });

    test('FaceLight 朝向系数合理（顶>正>侧>底）', () {
      expect(FaceLight.top, greaterThan(FaceLight.front));
      expect(FaceLight.front, greaterThan(FaceLight.side));
      expect(FaceLight.side, greaterThan(FaceLight.bottom));
      expect(FaceLight.bottom, greaterThanOrEqualTo(0));
      expect(FaceLight.top, lessThanOrEqualTo(1));
    });
  });
}
