/// 复刻豆包流程：JSON 配方解析 + 按 UV 精确绘制 64×64 硬边皮肤。
library;

import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('parseRecipeColor', () {
    test('支持 #RRGGBB / #RGB / 色名 / 调色板键', () {
      expect(parseRecipeColor('#C8CCD4').toARGB32(), 0xFFC8CCD4);
      expect(parseRecipeColor('#abc').toARGB32(), 0xFFAABBCC);
      expect(parseRecipeColor('red').toARGB32(), 0xFFC4182C);
      expect(parseRecipeColor('base').toARGB32(), 0xFFC8CCD4);
      expect(parseRecipeColor('#RRGGBB').toARGB32(), 0xFF808080); // 非法回退
      expect(parseRecipeColor(null).toARGB32(), 0xFF808080);
    });
  });

  group('parseRecipeResponse', () {
    test('从 markdown 代码围栏里提取 JSON', () {
      final raw = '''
Here is the skin recipe:
```json
{"name":"迪迦","palette":{"base":"#C8CCD4"},"head":{"crest":"accent"}}
```
''';
      final r = parseRecipeResponse(raw);
      expect(r.name, '迪迦');
      expect(r.palette['base'], '#C8CCD4');
      expect(r.head.crest, 'accent');
    });

    test('容忍尾随逗号', () {
      final raw = '{"name":"X","palette":{"base":"#123456",},}';
      final r = parseRecipeResponse(raw);
      expect(r.name, 'X');
      expect(r.palette['base'], '#123456');
    });

    test('无 JSON 对象抛 FormatException', () {
      expect(() => parseRecipeResponse('hello world'), throwsFormatException);
    });

    test('缺字段时用默认值', () {
      final r = parseRecipeResponse('{"name":"minimal"}');
      expect(r.palette, equals(kDefaultPalette));
      expect(r.head.eyeStyle, 'oval');
      expect(r.body.emblem, 'glow');
      expect(r.legs.center, 'accent');
    });
  });

  group('SkinRecipe.color', () {
    test('none 返回 null；色名走调色板；未知色名走颜色解析', () {
      final r = parseRecipeResponse('{"palette":{"base":"#112233"}}');
      expect(r.color('none'), isNull);
      expect(r.color('base')!.toARGB32(), 0xFF112233);
      expect(r.color('#445566')!.toARGB32(), 0xFF445566);
    });
  });

  group('paintPixelSkin', () {
    test('默认配方（迪迦基准）输出合法 64×64 PNG', () async {
      final png = await paintPixelSkin(const SkinRecipe());
      expect(png.sublist(0, 8), equals([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]));
      final codec = await ui.instantiateImageCodec(png);
      final frame = await codec.getNextFrame();
      expect(frame.image.width, 64);
      expect(frame.image.height, 64);
    });

    test('UV 坐标精确：头正面(8,8)基色、身体正面(20,20)胸板红、腿中央红条', () async {
      final r = parseRecipeResponse('''
      {
        "palette": {"base":"#C8CCD4","dark":"#969CA6","light":"#E4E7EC",
                    "accent":"#C4182C","accent2":"#6A3D9A","eye":"#F5D547",
                    "glow":"#3EC6FF","trim":"#141418"},
        "head": {"base":"base","crest":"none","foreheadGem":"none",
                 "eyeStyle":"none","jaw":"dark"},
        "body": {"base":"base","chest":"accent","side":"accent2",
                 "inner":"accent","emblem":"none","lower":"dark"},
        "arms": {"base":"base","shoulder":"none","side":"none",
                 "wrist":"none","lower":"dark"},
        "legs": {"base":"base","center":"accent","side":"none","boot":"dark"}
      }
      ''');
      final png = await paintPixelSkin(r);
      final codec = await ui.instantiateImageCodec(png);
      final frame = await codec.getNextFrame();
      final bytes = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final px = bytes!.buffer.asUint8List();

      ColorAt colorAt(int x, int y) {
        final i = (y * 64 + x) * 4;
        return ColorAt(px[i], px[i + 1], px[i + 2]);
      }

      // 头正面 8,8 应为银色基色。
      expect(colorAt(10, 12).toHex(), '#C8CCD4');
      // 身体正面 (20,20) 顶部 2 行是红色胸板。
      expect(colorAt(24, 21).toHex(), '#C4182C');
      // 身体两侧紫色条纹。
      expect(colorAt(20, 25).toHex(), '#6A3D9A');
      // 腿正面中央红色竖条（x=5,6）。
      expect(colorAt(5, 25).toHex(), '#C4182C');
      // 腿外侧银色。
      expect(colorAt(4, 25).toHex(), '#C8CCD4');
      // 背面头 (24,8) 应该是银色（无头冠）。
      expect(colorAt(26, 10).toHex(), '#C8CCD4');
    });

    test('眼睛/头冠/胸灯按开关精确落位', () async {
      final r = parseRecipeResponse('''
      {
        "head": {"base":"base","crest":"accent","crestStyle":"center",
                 "foreheadGem":"glow","eyeStyle":"oval","eye":"eye","jaw":"dark"},
        "body": {"base":"base","chest":"none","side":"accent2","inner":"none",
                 "emblem":"glow","lower":"dark"}
      }
      ''');
      final png = await paintPixelSkin(r);
      final codec = await ui.instantiateImageCodec(png);
      final frame = await codec.getNextFrame();
      final bytes = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final px = bytes!.buffer.asUint8List();
      String hex(int x, int y) {
        final i = (y * 64 + x) * 4;
        return '#${px[i].toRadixString(16).padLeft(2, '0').toUpperCase()}'
            '${px[i + 1].toRadixString(16).padLeft(2, '0').toUpperCase()}'
            '${px[i + 2].toRadixString(16).padLeft(2, '0').toUpperCase()}';
      }

      // 头正面：中轴红冠 (11,8)、额头水晶 (11,9)、黄眼 (9,11)。
      expect(hex(11, 8), '#C4182C');
      expect(hex(11, 9), '#3EC6FF');
      expect(hex(9, 11), '#F5D547');
      // 胸口计时器 (23,23) 2×2 蓝色。
      expect(hex(23, 23), '#3EC6FF');
    });

    test('不同配方产生不同 PNG（模型配色确实生效）', () async {
      final red = await paintPixelSkin(parseRecipeResponse(
        '{"palette":{"base":"#FF0000"}}',
      ));
      final blue = await paintPixelSkin(parseRecipeResponse(
        '{"palette":{"base":"#0000FF"}}',
      ));
      expect(red, isNot(equals(blue)));
    });
  });
}

/// 测试辅助：取 RGB 三通道。
class ColorAt {
  const ColorAt(this.r, this.g, this.b);
  final int r;
  final int g;
  final int b;

  String toHex() => '#${r.toRadixString(16).padLeft(2, '0').toUpperCase()}'
      '${g.toRadixString(16).padLeft(2, '0').toUpperCase()}'
      '${b.toRadixString(16).padLeft(2, '0').toUpperCase()}';
}
