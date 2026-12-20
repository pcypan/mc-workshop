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
      expect(r.body.emblem, 'none');
      expect(r.legs.center, 'none');
    });

    test('外层配件缺字段时默认 auto（v10：外层默认全开）', () {
      // v10 起 `outer` 缺字段不再是 "none"。老语义下模型拿不准就全填 none，
      // 生成出来的皮肤只有贴身内层，3D 里就是一颗光方块；现在默认按内层
      // 同材质补一层壳，只有明确写 none 才不画。
      final r = parseRecipeResponse('{"name":"old"}');
      expect(r.outer.hat, 'auto');
      expect(r.outer.hatStyle, 'auto');
      expect(r.outer.jacket, 'auto');
      expect(r.outer.sleeves, 'auto');
      expect(r.outer.pants, 'auto');
      expect(r.outer.garmentStyle, 'auto');
    });

    test('解析外层配件字段', () {
      final r = parseRecipeResponse('''
      {"outer":{"hat":"dark","hatStyle":"hair","hatTrim":"accent",
                "jacket":"base","sleeves":"accent","pants":"none",
                "glasses":"trim","glassesStyle":"round","cuffs":"accent"}}
      ''');
      expect(r.outer.hat, 'dark');
      expect(r.outer.hatStyle, 'hair');
      expect(r.outer.hatTrim, 'accent');
      expect(r.outer.jacket, 'base');
      expect(r.outer.sleeves, 'accent');
      expect(r.outer.pants, 'none');
      expect(r.outer.glasses, 'trim');
      expect(r.outer.glassesStyle, 'round');
      expect(r.outer.cuffs, 'accent');
    });

    test('眼镜/袖口缺字段默认 none（旧配方兼容）', () {
      final r = parseRecipeResponse('{"name":"old"}');
      expect(r.outer.glasses, 'none');
      expect(r.outer.glassesStyle, 'round');
      expect(r.outer.cuffs, 'none');
    });

    test('披风配方：默认关闭，支持布尔与字符串 enabled', () {
      final none = parseRecipeResponse('{"name":"x"}');
      expect(none.cape.enabled, isFalse);
      final cape = parseRecipeResponse('''
      {"cape":{"enabled":true,"base":"accent","trim":"trim",
               "emblem":"glow","style":"emblem"}}
      ''');
      expect(cape.cape.enabled, isTrue);
      expect(cape.cape.base, 'accent');
      expect(cape.cape.emblem, 'glow');
      expect(cape.cape.style, 'emblem');
      final str = parseRecipeResponse('{"cape":{"enabled":"yes"}}');
      expect(str.cape.enabled, isTrue);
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
      // flat（无 shading）是「旧配方外观冻结」档：脸不做纵向渐变，就是 palette
      // 里的纯 #C8CCD4。脸渐变只在 ramp 模式生效——否则旧皮肤会静默改外观。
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
        "name": "demo",
        "palette": {"base":"#C8CCD4","dark":"#969CA6","accent":"#C4182C",
                    "glow":"#3EC6FF","eye":"#F5D547"},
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

      // 头正面：中轴红冠 (11,8)、额头水晶 (11,9)。
      expect(hex(11, 8), '#C4182C');
      expect(hex(11, 9), '#3EC6FF');
      // 眼睛走「紧凑五官脸」布局：虹膜 1 格在眼外侧 (9,11)/(14,11)，
      // 眼白 1 格在鼻侧 (10,11)/(13,11)。虹膜是瞳孔色乘 0.25 的暗版
      // （#F5D547 → #3D3512），眼白是肤色提亮 0.30（#C8CCD4 → #D9DBE1）。
      // 依据是 544 张真人皮肤：8×8 的脸只有 1 行眼，2 行高会读成两块色斑。
      // 这里只断言「虹膜暗于眼白」这种结构关系，不再钉死 #D9DCE2：flat 档
      // 脸不做纵向渐变，眼白基准就是纯基色，眼白色会随基色差一位抖动。
      expect(hex(9, 11), '#3D3512');
      expect(hex(14, 11), '#3D3512');
      expect(hex(10, 11), '#D9DBE1');
      expect(hex(13, 11), '#D9DBE1');
      // 眉每边 1 格（肤色压 0.62 → #94979D）、鼻影 2 格、嘴 2 格。
      expect(hex(9, 10), '#94979D');
      expect(hex(14, 10), '#94979D');
      expect(hex(11, 12), '#B8BCC3');
      expect(hex(11, 13), '#808388');
      // 胸口计时器 (23,23) 2×2 蓝色。
      expect(hex(23, 23), '#3EC6FF');
    });

    test('外层头盔按外层 UV 落位，眼部窗口保持透明', () async {
      final r = parseRecipeResponse('''
      {
        "palette": {"base":"#C8CCD4","dark":"#969CA6","accent":"#C4182C"},
        "head": {"base":"base","crest":"none","foreheadGem":"none",
                 "eyeStyle":"none","jaw":"dark"},
        "outer": {"hat":"accent","hatStyle":"helmet","hatTrim":"none"}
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
      int alpha(int x, int y) => px[(y * 64 + x) * 4 + 3];

      // 头外层正面 (40,8) 应为红色头盔（避开眼部窗口取 (42,14)）。
      expect(hex(42, 14), '#C4182C');
      // 内层头正面 (10,12)：flat 档脸不做纵向渐变，是纯基色。
      expect(hex(10, 12), '#C8CCD4');
      // 头盔眼部窗口 (41,11) 与 (45,11) 被挖成透明，
      // 3D 渲染时这些透明像素会露出内层模型的眼睛。
      expect(alpha(41, 11), 0);
      expect(alpha(45, 11), 0);
      // 未使用的外层区域保持全透明。
      expect(alpha(0, 0), 0);
    });

    test('外层夹克/袖子/裤腿按外层 UV 落位', () async {
      final r = parseRecipeResponse('''
      {
        "palette": {"base":"#C8CCD4","dark":"#969CA6","accent":"#C4182C"},
        "outer": {"hat":"none","jacket":"accent","sleeves":"dark","pants":"accent"}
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
      // 身外层正面 (20,36) 红色夹克。
      expect(hex(24, 40), '#C4182C');
      // 右臂外层正面 (44,36) 深色袖子。
      expect(hex(46, 40), '#969CA6');
      // 左腿外层正面 (4,52,4,12) 红色裤腿：新版腿部只有窄条/裤脚/膝带，
      // 且按名字哈希有 38% 不画，所以断「颜色落到了外层腿上」而不是某个固定格。
      var legHit = 0;
      for (var y = 52; y < 64; y++) {
        for (var x = 4; x < 8; x++) {
          if (hex(x, y) == '#C4182C') legHit++;
        }
      }
      expect(legHit, greaterThan(0), reason: '腿外层应出现裤色像素');
      // 内层身体 (24,25) 不受夹克影响。
      expect(hex(24, 25), '#C8CCD4');
    });

    test('外层衣物 outline 画法：只留边缘，中间镂空透出内层', () async {
      final r = parseRecipeResponse('''
      {
        "palette": {"base":"#C8CCD4"},
        "outer": {"hat":"none","jacket":"base","garmentStyle":"outline"}
      }
      ''');
      final png = await paintPixelSkin(r);
      final codec = await ui.instantiateImageCodec(png);
      final frame = await codec.getNextFrame();
      final bytes = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final px = bytes!.buffer.asUint8List();
      bool solid(int x, int y) => px[(y * 64 + x) * 4 + 3] >= 200;

      // 身外层正面 (20,36,8,12)：上下各 1 行、左右各 1 列是实边。
      for (var x = 20; x < 28; x++) {
        expect(solid(x, 36), isTrue, reason: '上沿 x=$x 应为实边');
        expect(solid(x, 47), isTrue, reason: '下沿 x=$x 应为实边');
      }
      for (var y = 36; y < 48; y++) {
        expect(solid(20, y), isTrue, reason: '左沿 y=$y 应为实边');
        expect(solid(27, y), isTrue, reason: '右沿 y=$y 应为实边');
      }
      // 中间 6×10 = 60 格镂空，透出内层（内层身体单独绘制，与此无关）。
      var hollow = 0;
      for (var y = 37; y < 47; y++) {
        for (var x = 21; x < 27; x++) {
          if (!solid(x, y)) hollow++;
        }
      }
      expect(hollow, 60, reason: 'outline 中间应整片镂空');
      // 侧面整面铺满：4 像素宽的面挖环只剩 2 列悬空在外层壳上，
      // 渲染出来是一根根竖条（护栏感），所以窄面不做镂空。
      for (var y = 36; y < 48; y++) {
        for (var x = 16; x < 20; x++) {
          expect(solid(x, y), isTrue, reason: '侧面 x=$x y=$y 应铺满');
        }
      }
      // 底面在 (28,32) 起 8×4：非 full 时只留 1 格环边，中间 6×2=12 格镂空。
      // （`_fillGarment` 的注释写明了底面镂空是为了仰视角度不出现突兀实心板。）
      var bottomHollow = 0;
      for (var y = 33; y < 35; y++) {
        for (var x = 29; x < 35; x++) {
          if (!solid(x, y)) bottomHollow++;
        }
      }
      expect(bottomHollow, 12, reason: '底面中段应镂空，只留环边');
      // 顶面在 (20,32) 起 8×4，必须实心（否则头顶破洞）。
      var topFilled = 0;
      for (var y = 32; y < 36; y++) {
        for (var x = 20; x < 28; x++) {
          if (solid(x, y)) topFilled++;
        }
      }
      expect(topFilled, 32, reason: '顶面必须实心');
    });

    test('外层衣物 full 画法保持旧行为：六面全填', () async {
      final r = parseRecipeResponse('''
      {
        "palette": {"base":"#C8CCD4"},
        "outer": {"hat":"none","jacket":"base","garmentStyle":"full"}
      }
      ''');
      final png = await paintPixelSkin(r);
      final codec = await ui.instantiateImageCodec(png);
      final frame = await codec.getNextFrame();
      final bytes = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final px = bytes!.buffer.asUint8List();
      bool solid(int x, int y) => px[(y * 64 + x) * 4 + 3] >= 200;

      // 正面 8×12 = 96 格全填。
      var filled = 0;
      for (var y = 36; y < 48; y++) {
        for (var x = 20; x < 28; x++) {
          if (solid(x, y)) filled++;
        }
      }
      expect(filled, 96, reason: 'full 正面应整面填满');
      // 侧面前后四列全填。
      for (var x = 16; x < 20; x++) {
        expect(solid(x, 40), isTrue, reason: 'full 侧面 x=$x 应填满');
      }
      // 顶面 (20,32) 与底面 (28,32) 各 8×4 都实心。
      var topFilled = 0;
      var bottomFilled = 0;
      for (var y = 32; y < 36; y++) {
        for (var x = 20; x < 28; x++) {
          if (solid(x, y)) topFilled++;
        }
        for (var x = 28; x < 36; x++) {
          if (solid(x, y)) bottomFilled++;
        }
      }
      expect(topFilled, 32, reason: 'full 顶面应实心');
      expect(bottomFilled, 32, reason: 'full 底面应实心');
    });

    test('外层衣物 open 画法：领口/下摆/两襟不透明，中间镂空', () async {
      final r = parseRecipeResponse('''
      {
        "palette": {"base":"#C8CCD4"},
        "outer": {"hat":"none","jacket":"base","garmentStyle":"open"}
      }
      ''');
      final png = await paintPixelSkin(r);
      final codec = await ui.instantiateImageCodec(png);
      final frame = await codec.getNextFrame();
      final bytes = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final px = bytes!.buffer.asUint8List();
      bool solid(int x, int y) => px[(y * 64 + x) * 4 + 3] >= 200;

      // 领口 2 行（y=36..37）整行不透明。
      for (var x = 20; x < 28; x++) {
        expect(solid(x, 36), isTrue, reason: '领口 x=$x 应不透明');
        expect(solid(x, 37), isTrue, reason: '领口 x=$x 应不透明');
      }
      // 下摆 2 行（y=46..47）不透明，比 outline 的 1 行更厚。
      for (var x = 20; x < 28; x++) {
        expect(solid(x, 46), isTrue, reason: '下摆 x=$x 应不透明');
        expect(solid(x, 47), isTrue, reason: '下摆 x=$x 应不透明');
      }
      // 两襟各 2 列（x=20..21 与 x=26..27）整列不透明。
      //
      // 门襟从 1 列加厚到 2 列：1 列时 8×12 的胸口只剩一个 6×9 的大洞，
      // 外套变成一圈细框，渲染出来是「护栏」而不是「敞怀的外套」。
      for (var y = 36; y < 48; y++) {
        for (final x in [20, 21, 26, 27]) {
          expect(solid(x, y), isTrue, reason: '门襟 x=$x y=$y 应不透明');
        }
      }
      // 胸口 4×8 = 32 格镂空（列 22..25，行 38..45）。
      var hollow = 0;
      for (var y = 38; y < 46; y++) {
        for (var x = 22; x < 26; x++) {
          if (!solid(x, y)) hollow++;
        }
      }
      expect(hollow, 32, reason: 'open 胸口应镂空');
    });

    test('眼镜按外层头 UV 落位，镜片中心透明露出眼睛', () async {
      final r = parseRecipeResponse('''
      {
        "palette": {"base":"#C8CCD4","trim":"#141418","eye":"#F5D547"},
        "head": {"base":"base","crest":"none","foreheadGem":"none",
                 "eyeStyle":"oval","eye":"eye","jaw":"dark"},
        "outer": {"glasses":"trim","glassesStyle":"square"}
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
      int alpha(int x, int y) => px[(y * 64 + x) * 4 + 3];
      // 外层头正面 (40,8)：眼镜上沿 (40,11) 应为深色镜框。
      expect(hex(40, 11), '#141418');
      // 镜片中心挖空，呈透明（露出内层眼睛由 3D 渲染处理）。
      expect(alpha(41, 12), 0);
    });

    test('袖口画在双臂外层末端', () async {
      final r = parseRecipeResponse('''
      {
        "palette": {"base":"#C8CCD4","accent":"#C4182C"},
        "outer": {"sleeves":"base","cuffs":"accent"}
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
      // 右臂外层正面 (44,36) h12，末端两行 y=46,47 为袖口：
      // 下缘保持纯袖口色，上缘是 1px 硬高光（比袖口色更亮，见 painter 里的
      // 「袖口上缘 1px 硬高光」——内层降到 2 阶后靠这道亮线补回局部硬细节）。
      expect(hex(46, 47), '#C4182C');
      // 袖子上部 (46,40) 仍是银色。
      expect(hex(46, 40), '#C8CCD4');
    });

    test('body/arms lower 与 legs trunks/belt 按 UV 落位（超人不再纯色）', () async {
      final r = parseRecipeResponse('''
      {
        "palette": {"base":"#2B5FC8","dark":"#1D3F8A","accent":"#C4182C",
                    "accent2":"#FFD700"},
        "body": {"base":"base","chest":"none","side":"dark","inner":"none",
                 "emblem":"none","lower":"dark"},
        "arms": {"base":"base","shoulder":"none","side":"dark","wrist":"none",
                 "lower":"dark"},
        "legs": {"base":"base","center":"none","side":"dark","boot":"accent",
                 "trunks":"accent","belt":"accent2"}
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

      // 身体下半段 (20,20) 起 row>=8 的中央区域应变成暗蓝，而不是纯蓝。
      expect(hex(24, 29), '#1D3F8A');
      // 手臂下半段同样使用 arms.lower。
      expect(hex(46, 29), '#1D3F8A');
      // 右腿正面：红短裤 (y20-21) → 黄腰带 (y22) → 蓝战衣 → 红靴。
      expect(hex(5, 20), '#C4182C');
      expect(hex(5, 22), '#FFD700');
      expect(hex(5, 25), '#2B5FC8');
      expect(hex(5, 30), '#C4182C');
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

  group('paintCape', () {
    test('输出合法 64×32 PNG，outside 面在 (1,1)', () async {
      final r = parseRecipeResponse('''
      {
        "palette": {"accent":"#C4182C","trim":"#141418","glow":"#3EC6FF"},
        "cape": {"enabled":true,"base":"accent","trim":"trim",
                 "emblem":"glow","style":"plain"}
      }
      ''');
      final png = await paintCape(r);
      expect(png.sublist(0, 8), equals([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]));
      final codec = await ui.instantiateImageCodec(png);
      final frame = await codec.getNextFrame();
      expect(frame.image.width, 64);
      expect(frame.image.height, 32);
      final bytes = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
      final px = bytes!.buffer.asUint8List();
      String hex(int x, int y) {
        final i = (y * 64 + x) * 4;
        return '#${px[i].toRadixString(16).padLeft(2, '0').toUpperCase()}'
            '${px[i + 1].toRadixString(16).padLeft(2, '0').toUpperCase()}'
            '${px[i + 2].toRadixString(16).padLeft(2, '0').toUpperCase()}';
      }
      int alpha(int x, int y) => px[(y * 64 + x) * 4 + 3];
      // outside 面 (1,1) 10×16 主色（别人看到的面）。
      expect(hex(5, 5), '#C4182C');
      // inside 面 (12,1) 同样主色。
      expect(hex(15, 5), '#C4182C');
      // 顶部边条 (1,0) 描边色。
      expect(hex(5, 0), '#141418');
      // 底部边条 (11,0) 描边色。
      expect(hex(15, 0), '#141418');
      // 64×32 右下角未使用区域保持透明。
      expect(alpha(63, 31), 0);
    });

    test('emblem 样式在 outside 正面 (1..10) 画中央徽记', () async {
      final r = parseRecipeResponse('''
      {
        "palette": {"accent":"#3C6EC6","trim":"#C4182C","glow":"#FFD700"},
        "cape": {"enabled":true,"base":"accent","trim":"trim",
                 "emblem":"glow","style":"emblem"}
      }
      ''');
      final png = await paintCape(r);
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
      // outside 面 x=1..10 中心列是 5，徽记中心 (5,8) 应是金色。
      expect(hex(5, 8), '#FFD700');
      // 徽记放大到 7 行后，纵向尖端 (5,5) 与 (5,11) 也应点亮。
      expect(hex(5, 5), '#FFD700');
      expect(hex(5, 11), '#FFD700');
      // 横向最宽处 (x=2..8) 在中心行 y=8 应都是金色。
      expect(hex(2, 8), '#FFD700');
      expect(hex(8, 8), '#FFD700');
      // 徽记外 (10,12) 仍是蓝色主色（在 outside 面 1..10 / 1..16 内）。
      expect(hex(10, 12), '#3C6EC6');
      // 徽记不能越界到 inside 面 (12..21)，那面保持纯主色。
      expect(hex(15, 8), '#3C6EC6');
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
