/// v7 表达力补强的回归：自定义调色板、纹样系统、面部细节。
///
/// 背景：调研现成文本生皮肤方案（Monadical SD1.5 / MCSkinsGen / BLOCKv0.6）后
/// 确认扩散模型在 64×64 上画不出细节——实测「脸偏白块，眼睛和嘴几乎不可辨」。
/// 所以不走生成模型，改为把这部分表达力做进配方与本地绘制器：
/// 8×8 的脸要有眉、嘴、腮红、伤疤，衣服要有纹样，调色板要能装下材质色。
library;

import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

/// 一张皮肤渲染结果，按像素读取颜色。
class _Skin {
  _Skin(this._px);

  static Future<_Skin> paint(SkinRecipe r) async {
    final png = await paintPixelSkin(r);
    final codec = await ui.instantiateImageCodec(png);
    final frame = await codec.getNextFrame();
    final data =
        await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
    return _Skin(data!.buffer.asUint8List());
  }

  final List<int> _px;

  int argb(int x, int y) {
    final i = (y * 64 + x) * 4;
    return (_px[i + 3] << 24) | (_px[i] << 16) | (_px[i + 1] << 8) | _px[i + 2];
  }

  String hex(int x, int y) {
    final v = argb(x, y);
    return '#${((v >> 16) & 0xFF).toRadixString(16).padLeft(2, '0')}'
            '${((v >> 8) & 0xFF).toRadixString(16).padLeft(2, '0')}'
            '${(v & 0xFF).toRadixString(16).padLeft(2, '0')}'
        .toUpperCase();
  }
}

/// 干净配方：躯干所有分区同底色，只有纹样会改变像素。
///
/// 注意 head.base 同时是整张皮肤的兜底底色（paintPixelSkin 用它传给躯干），
/// 所以这里必须是 base 而不是 skin；(col 1, 6) 在 row ≥ 5 时被躯干 dark 占用，
/// 断言时避开这两列。
String flatJson({
  String pattern = 'none',
  String patternColor = 'accent',
  Object patternScale = 2,
}) =>
    '''
{
  "palette": {"base":"#202020","dark":"#101010","light":"#F0F0F0",
              "accent":"#E02020","accent2":"#2060E0","eye":"#F5D547",
              "glow":"#3EC6FF","trim":"#000000","skin":"#E8BD93"},
  "head": {"base":"base","crest":"none","foreheadGem":"none",
           "eyeStyle":"none","jaw":"base"},
  "body": {"base":"base","chest":"none","side":"base","inner":"none",
           "emblem":"none","lower":"base","pattern":"$pattern",
           "patternColor":"$patternColor","patternScale":$patternScale},
  "arms": {"base":"base","shoulder":"none","side":"none","wrist":"none",
           "lower":"base"},
  "legs": {"base":"base","center":"none","side":"none","boot":"base"}
}
''';

/// 只画脸部的配方，[extra] 直接拼进 head 对象（形如 `,"mouth":"trim"`）。
String faceJson(String extra) => '''
{
  "palette": {"base":"#808080","dark":"#101010","light":"#F0F0F0",
              "accent":"#E02020","trim":"#000000","skin":"#E8BD93"},
  "head": {"base":"skin","crest":"none","foreheadGem":"none",
           "eyeStyle":"none","jaw":"skin"$extra}
}
''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('调色板扩容', () {
    test('自定义材质色名会被保留并可引用', () {
      final r = parseRecipeResponse('{"palette":{"base":"#112233",'
          '"hair":"#3A2A1C","steel":"#8A929E","leatherDk":"#6B4A2F"}}');
      expect(r.palette['base'], '#112233');
      expect(r.palette['hair'], '#3A2A1C');
      expect(r.palette['steel'], '#8A929E');
      expect(r.palette['leatherDk'], '#6B4A2F');
      expect(r.color('hair')!.toARGB32(), 0xFF3A2A1C);
      expect(r.color('leatherDk')!.toARGB32(), 0xFF6B4A2F);
    });

    test('非法键名 / 非 hex 值 / 畸形色值一律丢弃', () {
      final r = parseRecipeResponse('{"palette":{"base":"#112233",'
          '"bad-key":"#123456","9start":"#123456","named":"red",'
          '"short":"#12345","num":123,"ok3":"#abc"}}');
      expect(r.palette.containsKey('bad-key'), isFalse);
      expect(r.palette.containsKey('9start'), isFalse);
      expect(r.palette.containsKey('named'), isFalse);
      expect(r.palette.containsKey('short'), isFalse);
      expect(r.palette.containsKey('num'), isFalse);
      // 三位缩写是合法 CSS 色值，保留。
      expect(r.palette['ok3'], '#abc');
    });

    test('空配方仍等于默认调色板（不引入多余键）', () {
      final r = parseRecipeResponse('{}');
      expect(r.palette, equals(kDefaultPalette));
    });

    test('自定义色名最多收 24 个，超出部分丢弃', () {
      final extra = List.generate(30, (i) => '"c$i":"#10101${i % 10}"');
      final r = parseRecipeResponse('{"palette":{${extra.join(',')}}}');
      final added =
          r.palette.keys.where((k) => !kDefaultPalette.containsKey(k)).length;
      expect(added, 24);
    });
  });

  group('纹样', () {
    test('stripeH：隔行横条按 scale 落位', () async {
      final s = await _Skin.paint(
          parseRecipeResponse(flatJson(pattern: 'stripeH', patternScale: 2)));
      // rows 2-3 / 6-7 / 10-11 命中（(row~/2)%2==1）。
      expect(s.hex(23, 22), '#E02020');
      expect(s.hex(23, 23), '#E02020');
      // row 1 与 row 4 不命中，露出底色。
      expect(s.hex(23, 21), '#202020');
      expect(s.hex(23, 24), '#202020');
    });

    test('stripeV 在正面与背面镜像对称', () async {
      final s = await _Skin.paint(
          parseRecipeResponse(flatJson(pattern: 'stripeV', patternScale: 2)));
      // 正面 (20,20)：cols 2,3,6,7 命中，4,5 不命中。
      expect(s.hex(22, 25), '#E02020');
      expect(s.hex(26, 25), '#E02020');
      expect(s.hex(24, 25), '#202020');
      expect(s.hex(25, 25), '#202020');
      // 背面 (32,20) 镜像后命中落到 cols 0,1,4,5。
      expect(s.hex(32, 25), '#E02020');
      expect(s.hex(36, 25), '#E02020');
      // 逐列比对：背面 col c 必须等于正面 col 7-c，否则是「正反两套错位花纹」。
      for (var c = 0; c < 8; c++) {
        expect(s.hex(32 + c, 25), s.hex(20 + (7 - c), 25),
            reason: '背面 col $c 应与正面 col ${7 - c} 一致');
      }
    });

    test('checker / dots / hem 各自命中不同位置', () async {
      Future<_Skin> paint(String kind) async =>
          _Skin.paint(parseRecipeResponse(flatJson(pattern: kind)));

      final chk = await paint('checker');
      expect(chk.hex(20, 20), '#202020'); // (0,0) 不命中
      expect(chk.hex(22, 20), '#E02020'); // (2,0) 命中
      expect(chk.hex(20, 22), '#E02020'); // (0,2) 命中

      final dots = await paint('dots');
      expect(dots.hex(21, 21), '#E02020'); // (1,1) 命中
      expect(dots.hex(23, 21), '#202020'); // (3,1) 不命中

      final hem = await paint('hem');
      expect(hem.hex(24, 31), '#E02020'); // row 11 命中
      expect(hem.hex(24, 29), '#202020'); // row 9 不命中
    });

    test('plaid 交叉处压暗，形成两档明度', () async {
      final s = await _Skin.paint(parseRecipeResponse(flatJson(pattern: 'plaid')));
      // 交叉格：(2,2) 行列都命中 -> 压暗；单条纹 (2,0) -> 纯强调色。
      final cross = s.hex(22, 22);
      final single = s.hex(22, 20);
      expect(single, '#E02020');
      expect(cross, isNot(single));
      expect(cross, isNot('#202020'));
    });

    test('pattern none 时不改变躯干任何像素', () async {
      final explicit = await _Skin.paint(parseRecipeResponse(flatJson()));
      final plain = await _Skin.paint(
          parseRecipeResponse(flatJson(pattern: 'none')));
      for (var y = 20; y < 32; y++) {
        for (var x = 20; x < 28; x++) {
          expect(explicit.hex(x, y), plain.hex(x, y));
        }
      }
    });

    test('patternScale 超出范围时收敛到 1–6，不崩不越界', () async {
      final big = parseRecipeResponse(
          flatJson(pattern: 'stripeH', patternScale: 99));
      expect(big.body.patternScale, 99); // 解析层保留原值
      final s = await _Skin.paint(big);
      // clamp 到 6：rows 6-11 命中，row 5 不命中。
      expect(s.hex(23, 29), '#E02020');
      expect(s.hex(23, 25), '#202020');
    });

    test('纹样同样作用在手臂与腿部', () async {
      final r = parseRecipeResponse('''
      {
        "palette": {"base":"#202020","dark":"#101010","accent":"#E02020"},
        "arms": {"base":"base","shoulder":"none","side":"none","wrist":"none",
                 "lower":"base","pattern":"stripeH","patternColor":"accent",
                 "patternScale":2},
        "legs": {"base":"base","center":"none","side":"none","boot":"base",
                 "pattern":"stripeH","patternColor":"accent","patternScale":2}
      }
      ''');
      final s = await _Skin.paint(r);
      // 右臂正面 (44,20)：row 2 命中。
      expect(s.hex(45, 22), '#E02020');
      expect(s.hex(45, 21), '#202020');
      // 右腿正面 (4,20)：同样 row 2 命中。
      expect(s.hex(5, 22), '#E02020');
    });
  });

  group('面部细节', () {
    Future<_Skin> face(String extra) async =>
        _Skin.paint(parseRecipeResponse(faceJson(extra)));

    test('眉 / 腮红 / 鼻影 / 伤疤逐行落位', () async {
      final s = await face(',"brow":"trim","blush":"accent",'
          '"nose":"dark","scar":"accent"');
      // 眉：第 10 行（压在眼睛上沿，避开外层刘海），cols 9-10 与 13-14。
      expect(s.hex(9, 10), '#000000');
      expect(s.hex(13, 10), '#000000');
      expect(s.hex(11, 10), s.hex(12, 10));
      // 第 9 行留给额头，戴头发时被外层刘海盖住。
      expect(s.hex(9, 9), s.hex(8, 9));
      // 腮红：第 12 行两颊最外侧各 1px。
      expect(s.hex(8, 12), '#E02020');
      expect(s.hex(15, 12), '#E02020');
      // 鼻影：第 13 行中轴 2px。
      expect(s.hex(11, 13), '#101010');
      expect(s.hex(13, 13), s.hex(14, 13));
      // 伤疤：col 10 -> 9 -> 10 的斜痕。
      expect(s.hex(9, 13), '#E02020');
      expect(s.hex(10, 14), '#E02020');
    });

    test('胡须只占第 14–15 行，留出鼻子的位置', () async {
      final beardOnly = await face(',"beard":"trim"');
      expect(beardOnly.hex(9, 15), '#000000');
      expect(beardOnly.hex(14, 15), '#000000');
      // 第 12–13 行不属于胡须，鼻子仍然露得出来。
      expect(beardOnly.hex(9, 13), beardOnly.hex(8, 13));
      expect(beardOnly.hex(9, 12), beardOnly.hex(8, 12));

      final withMouth =
          await face(',"beard":"dark","mouth":"accent","mouthStyle":"line"');
      expect(withMouth.hex(11, 14), '#E02020'); // 嘴压在胡须之上
    });

    test('五种嘴型分别落在第 14/15 行', () async {
      final line = await face(',"mouth":"trim","mouthStyle":"line"');
      expect(line.hex(10, 14), '#000000');
      expect(line.hex(13, 14), '#000000');
      expect(line.hex(11, 15), '#E8BD93');

      final smile = await face(',"mouth":"trim","mouthStyle":"smile"');
      expect(smile.hex(10, 14), '#000000'); // 嘴角在第 14 行
      expect(smile.hex(11, 15), '#000000'); // 中间下沉到第 15 行
      expect(smile.hex(11, 14), '#E8BD93'); // 中段上唇露出皮肤

      final grim = await face(',"mouth":"trim","mouthStyle":"grim"');
      expect(grim.hex(11, 14), '#000000');
      expect(grim.hex(10, 15), '#000000'); // 两端下压
      expect(grim.hex(11, 15), '#E8BD93');

      final grin = await face(',"mouth":"trim","mouthStyle":"grin"');
      expect(grin.hex(11, 14), '#000000');
      expect(grin.hex(11, 15), '#F0F0F0'); // 牙齿用亮色

      final fang = await face(',"mouth":"trim","mouthStyle":"fang"');
      expect(fang.hex(11, 14), '#000000');
      expect(fang.hex(11, 15), '#F0F0F0');
      expect(fang.hex(12, 15), '#E8BD93'); // 只有单颗獠牙
    });

    test('v12 面部特征：默认值零变化，非默认值必须真实生效', () async {
      // 这批字段最大的风险是「接上了但被后续绘制静默覆盖」——实测确实发生过：
      // 描边后的 `_repaintDetailedEyesAfterStroke` 会用单色重画一遍眼睛，
      // 把 eyeShape / pupilStyle / 异色瞳全部抹掉，而单元测试若只看
      // 「字段被解析出来」是发现不了的。所以这里逐项比对像素。
      String detailed(String extra) => '''
{
  "palette": {"base":"#7A8CA8","dark":"#3A4354","light":"#C9D4E2",
              "accent":"#E0B45C","accent2":"#5C87C0","eye":"#3FA9D8",
              "glow":"#F5E27A","trim":"#232833","skin":"#E8BC96"},
  "head": {"base":"skin","crest":"none","foreheadGem":"none",
           "eyeStyle":"detailed","eye":"eye","jaw":"#C99A76",
           "brow":"trim","mouth":"trim","mouthStyle":"line"$extra}
}
''';

      Future<_Skin> build(String extra) async {
        final r = normalizeRenderFields(
          ensurePatternFromDescription(
            normalizeEnumFields(
              ensureInnerDetail(parseRecipeResponse(detailed(extra))),
            ),
            '',
          ),
        );
        return _Skin.paint(r);
      }

      int diff(_Skin a, _Skin b) {
        var n = 0;
        for (var y = 8; y < 16; y++) {
          for (var x = 8; x < 16; x++) {
            if (a.argb(x, y) != b.argb(x, y)) n++;
          }
        }
        return n;
      }

      final base = await build('');

      // auto / plain / none 显式写出时，必须与完全不写等价。
      final explicitOff = await build(',"jawStyle":"plain","eyeShape":"auto",'
          '"pupilStyle":"auto","eyeColorL":"none","eyeColorR":"none",'
          '"faceAccent":"none"');
      expect(diff(base, explicitOff), 0, reason: '默认值显式写出不该改变像素');

      // eyeShape / pupilStyle 的 auto 会被配额稀释（按 name 确定性重抽为具体
      // 形状），所以不能拿 base 比——base 自己就已经是非 auto 了。改成断言
      // 「显式写出的各档两两不同」，这才是「每档都真的画出来」的证据。
      const shapeNames = ['almond', 'round', 'sharp', 'wide', 'half'];
      final shapeSkins = <String, _Skin>{};
      for (final s in shapeNames) {
        shapeSkins[s] = await build(',"eyeShape":"$s"');
      }
      for (var i = 0; i < shapeNames.length; i++) {
        for (var j = i + 1; j < shapeNames.length; j++) {
          expect(diff(shapeSkins[shapeNames[i]]!, shapeSkins[shapeNames[j]]!),
              greaterThan(0),
              reason: 'eyeShape ${shapeNames[i]} 与 ${shapeNames[j]} 画得一模一样');
        }
      }
      const pupilNames = ['round', 'slit', 'vertical', 'none'];
      final pupilSkins = <String, _Skin>{};
      for (final s in pupilNames) {
        pupilSkins[s] = await build(',"pupilStyle":"$s"');
      }
      for (var i = 0; i < pupilNames.length; i++) {
        for (var j = i + 1; j < pupilNames.length; j++) {
          expect(diff(pupilSkins[pupilNames[i]]!, pupilSkins[pupilNames[j]]!),
              greaterThan(0),
              reason: 'pupilStyle ${pupilNames[i]} 与 ${pupilNames[j]} 画得一模一样');
        }
      }

      final cases = <String, String>{
        'faceAccent': ',"faceAccent":"glow"',
        'jawRound': ',"jawStyle":"round"',
        'jawChin': ',"jawStyle":"chin"',
        'hetero': ',"eyeColorL":"glow","eyeColorR":"accent"',
      };
      for (final e in cases.entries) {
        final s = await build(e.value);
        expect(diff(base, s), greaterThan(0),
            reason: '${e.key} 没有改变任何正面脸像素（被后续绘制覆盖了）');
      }

      // 落位检查：jawStyle 只能动 14–15 行，faceAccent 只能动第 9 行。
      //
      // 容差说明：脸只有 64 像素、色数上限 16，脸的代表色是**按脸内频次现挑**
      // 的。jawStyle 改了两行像素后，脸内频次表会变，代表色可能重挑一次，
      // 于是眼睛区会有 1~2 个像素跟着换到另一个代表色（实测 1 个）。这不是
      // jaw 画到了眼睛区，是限色器在脸内经不起 1 像素的频次变化 —— 所以这里
      // 按「最多 2 个像素漂移」判定，超过 2 才算真的越界。
      final jaw = await build(',"jawStyle":"chin"');
      var eyeDrift = 0;
      for (var y = 8; y < 14; y++) {
        for (var x = 8; x < 16; x++) {
          if (jaw.argb(x, y) != base.argb(x, y)) eyeDrift++;
        }
      }
      expect(eyeDrift, lessThanOrEqualTo(2),
          reason: 'jawStyle 改到了眼睛区（$eyeDrift 个像素）');
      final accent = await build(',"faceAccent":"glow"');
      expect(accent.hex(9, 9), isNot(base.hex(9, 9)));
      expect(accent.hex(13, 9), isNot(base.hex(13, 9)));
      // 中间 2px 始终留给额头水晶。
      expect(accent.hex(11, 9), base.hex(11, 9));
    });

    test('v12 异色瞳只给一只时被忽略（配置不全不画）', () {
      final half = normalizeRenderFields(parseRecipeResponse('''
      {
        "palette": {"eye":"#3FA9D8","glow":"#F5E27A"},
        "head": {"eyeStyle":"detailed","eyeColorL":"glow"}
      }
      '''));
      expect(half.head.eyeColorL, 'none');
      expect(half.head.eyeColorR, 'none');

      final both = normalizeRenderFields(parseRecipeResponse('''
      {
        "palette": {"eye":"#3FA9D8","glow":"#F5E27A"},
        "head": {"eyeStyle":"detailed","eyeColorL":"glow",
                 "eyeColorR":"eye"}
      }
      '''));
      expect(both.head.eyeColorL, 'glow');
      expect(both.head.eyeColorR, 'eye');
    });

    test('v12 面罩角色下眼型与瞳孔样式一律失效', () {
      final visor = normalizeRenderFields(parseRecipeResponse('''
      {
        "palette": {"eye":"#3FA9D8","glow":"#F5E27A"},
        "head": {"eyeStyle":"visor","eyeShape":"almond",
                 "pupilStyle":"vertical",
                 "eyeColorL":"glow","eyeColorR":"eye"}
      }
      '''));
      expect(visor.head.pupilStyle, 'auto');
      expect(visor.head.eyeColorL, 'none');
      expect(visor.head.eyeColorR, 'none');
      // eyeShape 保留（面罩也可能是个带形状的面板），但它只对 detailed 生效。
      expect(visor.head.eyeStyle, 'visor');
    });

    test('不写面部字段时只落紧凑脸三件套（眉/鼻影/嘴）', () async {
      final r = parseRecipeResponse('''
      {
        "name": "demo",
        "palette": {"base":"#C8CCD4","dark":"#969CA6","light":"#E4E7EC",
                    "accent":"#C4182C","eye":"#F5D547","glow":"#3EC6FF",
                    "trim":"#141418"},
        "head": {"base":"base","crest":"accent","crestStyle":"center",
                 "foreheadGem":"glow","eyeStyle":"oval","eye":"eye","jaw":"dark"}
      }
      ''');
      expect(r.head.brow, 'none');
      expect(r.head.mouth, 'none');
      expect(r.head.mouthStyle, 'line');
      expect(r.head.scar, 'none');
      expect(r.head.beard, 'none');
      // v12 面部特征字段的默认值必须是「不生效」值。
      expect(r.head.faceAccent, 'none');
      expect(r.head.jawStyle, 'plain');
      expect(r.head.eyeShape, 'auto');
      expect(r.head.pupilStyle, 'auto');
      expect(r.head.eyeColorL, 'none');
      expect(r.head.eyeColorR, 'none');
      final s = await _Skin.paint(r);
      // 头顶冠与额头水晶不受紧凑脸影响。
      expect(s.hex(11, 8), '#C4182C');
      expect(s.hex(11, 9), '#3EC6FF');
      // 紧凑脸把正面五官固定成「眉 1 格 / 眼 1 行 / 鼻影 2 格 / 嘴 2 格」。
      // 有面部字段（mouth/smile/beard…）的配方仍在上面的通用路径生效，
      // 这里只锁「一个字段都不写」时的默认落地形状。
      expect(s.hex(9, 11), '#3D3512'); // 虹膜（瞳孔色 ×0.25）
      expect(s.hex(10, 11), '#D9DBE1'); // 眼白（肤色 +0.30，flat 档基准是纯基色）
      expect(s.hex(9, 10), '#94979D'); // 眉（肤色 ×0.62）
      expect(s.hex(11, 12), '#B8BCC3'); // 鼻影（肤色 ×0.88）
      expect(s.hex(11, 13), '#808388'); // 嘴（肤色 ×0.50）
    });
  });

  group('序列化', () {
    test('新字段往返不丢，数值字段宽松解析', () {
      final r = parseRecipeResponse('''
      {
        "head": {"mouth":"trim","mouthStyle":"smile","beard":"dark"},
        "body": {"pattern":"plaid","patternColor":"accent2","patternScale":"3"},
        "legs": {"pattern":"hem"}
      }
      ''');
      expect(r.head.mouthStyle, 'smile');
      expect(r.body.pattern, 'plaid');
      expect(r.body.patternScale, 3); // 字符串 "3" 也收
      expect(r.legs.pattern, 'hem');
      expect(r.legs.patternScale, 2); // 缺省回退
      final round = SkinRecipe.fromJson(r.toJson());
      expect(round.head.beard, 'dark');
      expect(round.body.patternColor, 'accent2');
      expect(round.body.patternScale, 3);
    });
  });
}
