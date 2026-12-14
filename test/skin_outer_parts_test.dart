/// 外层「局部部件层」：肩甲/斜挎带/腰带/腰扣/翻领/胸徽 + 四肢造型 + auto 配色解耦。
///
/// 这一层解决「外层特征单一」：旧版外层只有挖空(garmentStyle/hemCut)和
/// 着色(ramp/recess/edgeLight)，全是「减法」，任何角色都是一块带明暗的
/// 矩形壳。辨识部件此前都画在内层，被外层一盖就没了。v11 把它们提到
/// 外层之上，默认全 none（老配方外观逐像素不变），由配方按描述自由开启。
library;

import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

/// 名字用 kDefaultSkinName，隔离掉「按名字哈希的覆盖率分档」——这组测的是
/// 绘制逻辑（部件/配色/造型），不该被外层覆盖率随机策略干扰。
const String _base = '''
{
  "name": "角色皮肤",
  "palette": {"base":"#3A5A7A","dark":"#1E2E3E","light":"#6C8EAE",
              "accent":"#C4182C","accent2":"#2A3A48","eye":"#F5D547",
              "glow":"#3EC6FF","trim":"#101418","skin":"#D8AE86"},
  "head": {"base":"skin","brow":"dark","mouth":"dark","eyeStyle":"detailed"},
  "body": {"base":"base"},
  "arms": {"base":"base"},
  "legs": {"base":"base"},
  "shading": "ramp"
}
''';

Future<List<int>> _paint(String json) async {
  final png = await paintPixelSkin(normalizeEnumFields(parseRecipeResponse(json)));
  final codec = await ui.instantiateImageCodec(png);
  final frame = await codec.getNextFrame();
  final bytes = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  return bytes!.buffer.asUint8List();
}

/// 在配方 JSON 里塞一个 outer 对象（用字符串替换，保持其它字段不变）。
String _withOuter(String outerJson) =>
    _base.replaceFirst('"shading": "ramp"', '"outer": $outerJson,\n  "shading": "ramp"');

int _rgbAt(List<int> px, int x, int y) {
  final i = (y * 64 + x) * 4;
  return (px[i] << 16) | (px[i + 1] << 8) | px[i + 2];
}

int _alphaAt(List<int> px, int x, int y) => px[(y * 64 + x) * 4 + 3];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('字段默认值与序列化', () {
    test('六个部件默认 none，cuffStyle=band，四肢造型 auto', () {
      const o = RecipeOuter();
      expect(o.shoulder, 'none');
      expect(o.sash, 'none');
      expect(o.belt, 'none');
      expect(o.buckle, 'none');
      expect(o.collar, 'none');
      expect(o.chestEmblem, 'none');
      expect(o.cuffStyle, 'band');
      expect(o.armStyle, 'auto');
      expect(o.legStyle, 'auto');
    });

    test('部件字段 fromJson/toJson 往返一致', () {
      final r = parseRecipeResponse(_withOuter('''
        {"shoulder":"accent","sash":"accent2","belt":"dark","buckle":"glow",
         "collar":"light","chestEmblem":"glow","cuffStyle":"frill",
         "armStyle":"full","legStyle":"open"}
      '''));
      expect(r.outer.shoulder, 'accent');
      expect(r.outer.sash, 'accent2');
      expect(r.outer.belt, 'dark');
      expect(r.outer.buckle, 'glow');
      expect(r.outer.collar, 'light');
      expect(r.outer.chestEmblem, 'glow');
      expect(r.outer.cuffStyle, 'frill');
      expect(r.outer.armStyle, 'full');
      expect(r.outer.legStyle, 'open');
      final roundTrip = parseRecipeResponse(_withOuter('{}'));
      // toJson 必须带上全部新键，否则下游丢失部件配置。
      final keys = r.outer.toJson();
      for (final k in [
        'shoulder', 'sash', 'belt', 'buckle', 'collar', 'chestEmblem',
        'cuffStyle', 'armStyle', 'legStyle'
      ]) {
        expect(keys.containsKey(k), isTrue, reason: 'toJson 缺键 $k');
      }
      expect(roundTrip.outer.shoulder, 'none');
    });
  });

  group('老配方外观不变', () {
    test('部件默认 none 时，渲染与显式全 none 逐像素一致', () async {
      final implicit = await _paint(_base);
      final explicit = await _paint(_withOuter('''
        {"shoulder":"none","sash":"none","belt":"none","buckle":"none",
         "collar":"none","chestEmblem":"none","cuffStyle":"band",
         "armStyle":"auto","legStyle":"auto"}
      '''));
      expect(implicit, equals(explicit),
          reason: '部件默认 none 不能改变任何老配方像素');
    });
  });

  group('部件真的画出来了', () {
    test('腰带 + 腰扣：腰部出现腰带色与更亮的扣', () async {
      final off = await _paint(_base);
      final on = await _paint(_withOuter(
          '{"garmentStyle":"outline","belt":"accent","buckle":"glow"}'));
      // 躯干外层正面 y36..48，腰带落在 y44..45。
      final by = 36 + 12 - 4;
      expect(_rgbAt(on, 20, by), isNot(_rgbAt(off, 20, by)),
          reason: '腰带应改变腰部像素');
      // 腰扣在正中 (23,44)，应比腰带两侧更亮/更偏青。
      final buckle = _rgbAt(on, 23, by + 1);
      final beltSide = _rgbAt(on, 21, by + 1);
      expect(buckle, isNot(beltSide), reason: '腰扣应与腰带区分');
      expect(_alphaAt(on, 23, by + 1), greaterThanOrEqualTo(200));
    });

    test('胸徽：胸口出现徽记色块', () async {
      final off = await _paint(_base);
      final on = await _paint(_withOuter(
          '{"garmentStyle":"outline","chestEmblem":"glow"}'));
      // 胸徽落在躯干正面 (23,39) 附近。
      expect(_rgbAt(on, 23, 39), isNot(_rgbAt(off, 23, 39)),
          reason: '胸徽应改变胸口像素');
    });

    test('肩甲：双臂顶端出现覆盖', () async {
      final off = await _paint(_base);
      final on =
          await _paint(_withOuter('{"garmentStyle":"outline","shoulder":"accent"}'));
      // 右臂外层正面 x44..48 y36..48，肩甲覆盖顶部 3 行。
      var changed = 0;
      for (var x = 44; x < 48; x++) {
        for (var y = 36; y < 39; y++) {
          if (_rgbAt(on, x, y) != _rgbAt(off, x, y)) changed++;
        }
      }
      expect(changed, greaterThan(0), reason: '肩甲应改变手臂顶部像素');
    });

    test('翻领：领口两侧出现 V 形', () async {
      final off = await _paint(_base);
      final on = await _paint(_withOuter(
          '{"garmentStyle":"outline","collar":"accent"}'));
      expect(_rgbAt(on, 20, 36), isNot(_rgbAt(off, 20, 36)),
          reason: '翻领应改变领口像素');
    });

    test('斜挎带：躯干正面出现对角像素', () async {
      final off = await _paint(_base);
      final on = await _paint(_withOuter('{"garmentStyle":"full","sash":"accent"}'));
      var changed = 0;
      for (var y = 36; y < 48; y++) {
        for (var x = 20; x < 28; x++) {
          if (_rgbAt(on, x, y) != _rgbAt(off, x, y)) changed++;
        }
      }
      expect(changed, greaterThanOrEqualTo(6), reason: '斜挎带应跨越整个躯干');
    });
  });

  group('auto 配色解耦', () {
    // 用 full 造型取一个实心内部点比较（避开描边）：auto 应派生出明度
    // 错开的色，显式写 jacket=base 则与内层完全同色。二者必须不同。
    String coatRecipe(String hex, String jacket) => '''
      {"name":"角色皮肤","palette":{"base":"$hex","dark":"$hex","light":"$hex",
       "accent":"#C4182C"},
       "head":{"base":"base"},"body":{"base":"base"},"arms":{"base":"base"},
       "legs":{"base":"base"},
       "outer":{"jacket":"$jacket","garmentStyle":"full","trimOutline":false},
       "shading":"ramp"}
      ''';

    Future<double> coatLum(String hex, String jacket) async {
      final px = await _paint(coatRecipe(hex, jacket));
      return _lum(_rgbAt(px, 23, 42)); // 躯干正面内部，远离描边
    }

    test('auto 衣物色与内层同色相但明度错开（亮内层→压暗）', () async {
      final autoLum = await coatLum('#B8C8D8', 'auto');
      final sameLum = await coatLum('#B8C8D8', 'base');
      expect(autoLum, lessThan(sameLum),
          reason: '亮内层的 auto 外套应压暗一档（${autoLum.toStringAsFixed(1)}'
              ' < ${sameLum.toStringAsFixed(1)}）');
    });

    test('暗内层 auto 外套提亮，不与内层糊成一团', () async {
      final autoLum = await coatLum('#22303A', 'auto');
      final sameLum = await coatLum('#22303A', 'base');
      expect(autoLum, greaterThan(sameLum),
          reason: '暗内层的 auto 外套应提亮一档（${autoLum.toStringAsFixed(1)}'
              ' > ${sameLum.toStringAsFixed(1)}）');
    });
  });

  group('四肢造型可指定', () {
    test('显式 armStyle=outline 在 4px 手臂上挖出袖筒，auto 保持铺满', () async {
      final autoArm = await _paint(_withOuter('{"garmentStyle":"open"}'));
      final outlineArm = await _paint(
          _withOuter('{"garmentStyle":"open","armStyle":"outline"}'));
      // 右臂外层正面 x44..47，镂空列在 x + w~/2 = 44 + 2 = 46。
      var autoSolid = 0, outlineSolid = 0;
      for (var y = 37; y < 47; y++) {
        if (_alphaAt(autoArm, 46, y) >= 200) autoSolid++;
        if (_alphaAt(outlineArm, 46, y) >= 200) outlineSolid++;
      }
      expect(autoSolid, greaterThan(outlineSolid),
          reason: '显式 outline 应在窄面挖出袖筒（$autoSolid > $outlineSolid）');
    });

    test('armStyle 非法值归一化回 auto', () {
      final r = normalizeEnumFields(parseRecipeResponse(
          _withOuter('{"armStyle":"dragon","legStyle":"full"}')));
      expect(r.outer.armStyle, 'auto');
      expect(r.outer.legStyle, 'full');
    });
  });

  group('部件字段归一化兜底', () {
    test('幻觉色名与竖线说明串被清理为 none', () {
      final r = normalizeEnumFields(parseRecipeResponse(_withOuter('''
        {"shoulder":"detailed|none","sash":"a|b","belt":"glow",
         "collar":"accent|none","chestEmblem":"none|glow","cuffStyle":"magic"}
      ''')));
      expect(r.outer.shoulder, 'none', reason: '带竖线的说明串不是合法色名');
      expect(r.outer.sash, 'none');
      expect(r.outer.belt, 'glow', reason: '合法色名应保留');
      expect(r.outer.collar, 'none');
      expect(r.outer.chestEmblem, 'none');
      expect(r.outer.cuffStyle, 'band', reason: '非法袖口样式回退 band');
    });
  });

  group('panel 造型（新的外层默认）', () {
    test('panel 躯干中间是实心的，不再是口字框', () async {
      final panel = await _paint(
          _withOuter('{"garmentStyle":"panel","rampSteps":5}'));
      // 躯干正面 UV：x 20..28，y 36..48；取中间一块（远离四边）。
      var solid = 0;
      for (var y = 38; y <= 45; y++) {
        for (var x = 21; x <= 26; x++) {
          if (_alphaAt(panel, x, y) >= 200) solid++;
        }
      }
      expect(solid, 48, reason: 'panel 应把躯干正面 6×8 中间铺满');
    });

    test('panel 的肩线比下摆亮，读作布料三段式', () async {
      final panel = await _paint(
          _withOuter('{"garmentStyle":"panel","rampSteps":5}'));
      // 取中间列避开左右描边：x=23/24。
      final shoulder = _lum(_rgbAt(panel, 23, 36));
      final middle = _lum(_rgbAt(panel, 23, 42));
      final hem = _lum(_rgbAt(panel, 23, 47));
      expect(shoulder, greaterThan(hem),
          reason: '肩线应比下摆亮（${shoulder.toStringAsFixed(1)}'
              ' > ${hem.toStringAsFixed(1)}）');
      expect(middle, greaterThan(hem), reason: '中段也应比被压暗的下摆亮');
    });

    test('garmentStyle 不写时归一化为 auto，渲染回退 outline', () {
      final r = normalizeEnumFields(parseRecipeResponse(_withOuter('{}')));
      expect(r.outer.garmentStyle, 'auto');
    });

    test('显式 outline 仍然保留，不被改写成 panel', () {
      final r = normalizeEnumFields(parseRecipeResponse(
          _withOuter('{"garmentStyle":"outline"}')));
      expect(r.outer.garmentStyle, 'outline');
    });
  });

  group('短袖/短裤造型', () {
    test('armStyle=short 只画上 2/3，下段露出小臂', () async {
      final long = await _paint(
          _withOuter('{"garmentStyle":"panel","armStyle":"panel"}'));
      final short = await _paint(
          _withOuter('{"garmentStyle":"panel","armStyle":"short"}'));
      // 右臂外层正面：x 44..48，y 36..48（h=12，short 画前 8 行）。
      int solid(List<int> px, int y0, int y1) {
        var n = 0;
        for (var y = y0; y < y1; y++) {
          for (var x = 44; x < 48; x++) {
            if (_alphaAt(px, x, y) >= 200) n++;
          }
        }
        return n;
      }

      expect(solid(long, 36, 48), 48, reason: 'panel 长袖应铺满 4×12');
      expect(solid(short, 36, 44), 32, reason: 'short 上 8 行应实心');
      expect(solid(short, 44, 48), 0, reason: 'short 下 4 行应整段留空');
    });

    test('armStyle=short 非法值不生效，归一化回 auto', () {
      final r = normalizeEnumFields(parseRecipeResponse(
          _withOuter('{"armStyle":"shortish"}')));
      expect(r.outer.armStyle, 'auto');
    });
  });
}

double _lum(int rgb) =>
    ((rgb >> 16 & 0xFF) + (rgb >> 8 & 0xFF) + (rgb & 0xFF)) / 3;
