// v13 最后一环：把 limbStyle=short 的配方**真的画出来**，看前臂是不是露了内层。
//
// ## 为什么必须真渲染，不能只看配方字段
//
// 端到端验证已经证明 limbStyle=short 会落成 outer.armStyle="short"。但那只是
// 一个字符串。真正要确认的是渲染器拿到它之后画成什么样：
//   - 前臂下半段是否真的露出内层（皮肤色）而不是仍被袖子盖住
//   - 露出的部分是不是「干净的皮肤」，还是一堆错位的杂色
//   - 3D 投影下手臂和躯干是否仍然分得开
//
// ## 产出
//
//   _limb_short_tshirt_x2.png     2× 放大，肉眼看细节
//   _limb_short_tshirt_raw.png    原始 64×64
//   _limb_short_compare.png       long（full）vs short 并排对照
//
// ## 做法
//
// 对照组不另调 API：同一个配方，只把 armStyle/legStyle 从 short 改成 full，
// 其余字段一字不动。这样差异**完全**由 limb 造型造成，排除配色/花纹的干扰。
//
// 用法：flutter test tools/render_limb_short.dart
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/engines.dart';
import 'package:mc_localizer_flutter/core/image_api.dart';
import 'package:mc_localizer_flutter/core/prompt_expander.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const String _configPath =
    r'C:\Users\asus\AppData\Roaming\com.example\mc_localizer_gen3\config.json';

const String _outDir = 'D:/MCWorkshop';

const String _input = '穿白色T恤和蓝色短裤的少年，短发';

void main() {
  test('渲染 limbStyle=short 的皮肤并做对照', () async {
    final cfgJson =
        jsonDecode(File(_configPath).readAsStringSync()) as Map<String, dynamic>;
    String pick(List<String> keys) {
      for (final k in keys) {
        final v = cfgJson[k];
        if (v is String && v.trim().isNotEmpty) return v.trim();
      }
      return '';
    }

    final key = pick(['skinApiKey', 'openaiKey']);
    final base = pick(['skinApiBase', 'openaiBase']);
    final model = pick(['skinApiExpandModel', 'openaiModel']);
    final engine = EngineConfig()
      ..apiKey = key
      ..baseUrl = base
      ..model = model.isEmpty ? 'deepseek-ai/DeepSeek-V4.1-Flash' : model;
    final expandCfg = PromptExpandConfig.fromImageApi(
      ImageApiConfig(
        provider: 'siliconflow',
        baseUrl: base,
        t2iModel: '',
        i2iModel: '',
        apiKey: key,
      ),
      modelOverride: model.isEmpty ? null : model,
    );

    // —— 与生产完全一致的链路 ——
    final brief = await PromptExpander().expand(expandCfg, _input);
    final recipe = await generateRecipeFromEngine(
      engine,
      brief,
      modelOverride: engine.model,
    );

    // ignore: avoid_print
    print('\n输入：$_input');
    // ignore: avoid_print
    print('armStyle=${recipe.outer.armStyle} '
        'legStyle=${recipe.outer.legStyle}');

    // 存配方，便于以后复查/微调。
    File('$_outDir/_limb_short_tshirt.json')
        .writeAsStringSync(const JsonEncoder.withIndent('  ').convert(recipe.toJson()));

    // —— 短装（模型给的原样）——
    final shortPng = await paintPixelSkin(recipe);
    File('$_outDir/_limb_short_tshirt_raw.png').writeAsBytesSync(shortPng);

    // —— 对照组：同一份配方只把四肢改成 full，其余一字不动 ——
    //
    // 这样两侧的差异**完全**由 limb 造型造成。如果两图只有前臂/小腿下半段
    // 不同、其它像素全同，就证明 short 的改动是精准的、没波及别处。
    final longJson = recipe.toJson();
    final longOuter = Map<String, dynamic>.from(longJson['outer'] as Map);
    longOuter['armStyle'] = 'full';
    longOuter['legStyle'] = 'full';
    longJson['outer'] = longOuter;
    final longRecipe = SkinRecipe.fromJson(longJson);
    final longPng = await paintPixelSkin(longRecipe);
    File('$_outDir/_limb_long_tshirt_raw.png').writeAsBytesSync(longPng);

    // —— 逐像素比对，确认差异只落在四肢 UV 区 ——
    final a = await _rgba(longPng);
    final b = await _rgba(shortPng);
    var diff = 0;
    var diffInLimb = 0;
    var diffElsewhere = 0;
    // 手臂/腿的可见 UV 区（来自 tools/skin_visible_uv.dart 的 kVisibleSurfaces，
    // 每部件四个面 [x,y,w,h]）。不要凭印象猜坐标——猜错过一次。
    //   右臂 x40..55 y20..31 / 左臂 x32..47 y52..63
    //   右腿 x0..15  y20..31 / 左腿 x16..31 y52..63
    bool inLimb(int x, int y) {
      final rightArm = x >= 40 && x <= 55 && y >= 20 && y <= 31;
      final leftArm = x >= 32 && x <= 47 && y >= 52 && y <= 63;
      final rightLeg = x >= 0 && x <= 15 && y >= 20 && y <= 31;
      final leftLeg = x >= 16 && x <= 31 && y >= 52 && y <= 63;
      return rightArm || leftArm || rightLeg || leftLeg;
    }

    for (var y = 0; y < 64; y++) {
      for (var x = 0; x < 64; x++) {
        final i = (y * 64 + x) * 4;
        if (a[i] != b[i] || a[i + 1] != b[i + 1] || a[i + 2] != b[i + 2]) {
          diff++;
          if (inLimb(x, y)) {
            diffInLimb++;
          } else {
            diffElsewhere++;
          }
        }
      }
    }

    // ignore: avoid_print
    print('full vs short 差异：共 $diff px，四肢内 $diffInLimb，四肢外 $diffElsewhere');
    if (diffElsewhere > 0) {
      // ignore: avoid_print
      print('⚠ 四肢外也有变化，short 的改动波及了不该动的地方');
    }

    // —— 放大 2× 存图（最近邻，保持像素硬边）——
    await _saveX2(shortPng, '$_outDir/_limb_short_tshirt_x2.png');
    // —— 两侧并排 2× ——
    await _savePair(longPng, shortPng, '$_outDir/_limb_short_compare.png');

    // ignore: avoid_print
    print('已写出：$_outDir/_limb_short_tshirt_x2.png');
    // ignore: avoid_print
    print('已写出：$_outDir/_limb_short_compare.png');

    expect(shortPng.isNotEmpty, isTrue);
    expect(diff, greaterThan(0), reason: 'full 与 short 完全一样，短装没生效');
  }, timeout: const Timeout(Duration(minutes: 5)));
}

/// PNG → RGBA。
Future<Uint8List> _rgba(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final frame = await codec.getNextFrame();
  final data =
      await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  frame.image.dispose();
  return data!.buffer.asUint8List();
}

/// 最近邻放大并写 PNG。
Future<void> _saveX2(Uint8List png, String path) async {
  final src = await _rgba(png);
  await _writeScaled(src, 64, 64, 2, path);
}

/// 64×64 两张并排（中间留 2px 白缝），2× 放大。
Future<void> _savePair(
    Uint8List leftPng, Uint8List rightPng, String path) async {
  final l = await _rgba(leftPng);
  final r = await _rgba(rightPng);
  const gap = 4;
  const w = 64 * 2 + gap;
  const h = 64;
  final out = Uint8List(w * h * 4);
  // 底色填白，透明区显示为白（皮肤图本来大部分透明）。
  for (var i = 0; i < w * h * 4; i += 4) {
    out[i] = 255;
    out[i + 1] = 255;
    out[i + 2] = 255;
    out[i + 3] = 255;
  }
  void blit(Uint8List s, int ox) {
    for (var y = 0; y < 64; y++) {
      for (var x = 0; x < 64; x++) {
        final si = (y * 64 + x) * 4;
        if (s[si + 3] < 8) continue;
        final di = (y * w + (x + ox)) * 4;
        out[di] = s[si];
        out[di + 1] = s[si + 1];
        out[di + 2] = s[si + 2];
        out[di + 3] = 255;
      }
    }
  }

  blit(l, 0);
  blit(r, 64 + gap);
  await _writeScaled(out, w, h, 2, path);
}

/// 把 RGBA 缩放后编码成 PNG（nearest-neighbour）。
Future<void> _writeScaled(
    Uint8List rgba, int w, int h, int scale, String path) async {
  final ow = w * scale;
  final oh = h * scale;
  final out = Uint8List(ow * oh * 4);
  for (var y = 0; y < oh; y++) {
    for (var x = 0; x < ow; x++) {
      final si = ((y ~/ scale) * w + (x ~/ scale)) * 4;
      final di = (y * ow + x) * 4;
      out[di] = rgba[si];
      out[di + 1] = rgba[si + 1];
      out[di + 2] = rgba[si + 2];
      out[di + 3] = rgba[si + 3];
    }
  }
  final buffer = await ui.ImmutableBuffer.fromUint8List(out);
  final descriptor = ui.ImageDescriptor.raw(
    buffer,
    width: ow,
    height: oh,
    pixelFormat: ui.PixelFormat.rgba8888,
  );
  final codec = await descriptor.instantiateCodec();
  final frame = await codec.getNextFrame();
  final png = await frame.image.toByteData(format: ui.ImageByteFormat.png);
  frame.image.dispose();
  File(path).writeAsBytesSync(png!.buffer.asUint8List());
}
