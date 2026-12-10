// 把用户给的 64x64 皮肤逆向成 SkinRecipe 配方并渲染，用于复刻。
//
// 逆向依据全部来自像素解析（tools 外的 python 脚本读出的 UV 区块主色），
// 关键事实：
// - 头发/帽子：#51091A / #2C050E / #330610（深酒红）
// - 面部：#928680 / #9A8D87（米灰褐），眼睛 #8F9AAC（灰蓝带紫）
// - 躯干布料：#A99B94 / #928680 / #A1948D（米色），中央胸甲 #181617/#201E1F（近黑）
// - 躯干侧条：#51091A（酒红）
// - 手臂：#181617 / #201E1F / #100F0F（近黑长袖），袖口 #F7F1ED（白）
// - 右腿：#6C242A / #51091A / #430716（酒红）
// - 左腿：#CFD5E4 / #C3C7D4 / #F7F1ED（银蓝）← **渲染器不支持左右腿异色，按主调取酒红**
// - 腰部：#6C242A 腰带 + #F7F1ED 亮边
//
// 用法：flutter test tools/render_replica.dart
import 'dart:convert';
import 'dart:io';
import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

const Map<String, dynamic> _recipeJson = {
  'name': 'Crimson Sentinel',
  'palette': {
    // 主色取躯干布料的中间调
    'base': '#A99B94',
    'dark': '#6B625D',
    'light': '#DDD7D7',
    // 主强调 = 酒红（头发/披风/裤子/侧条的主体色）
    'accent': '#51091A',
    // 次强调 = 银蓝（左腿护甲色）
    'accent2': '#CFD5E4',
    'eye': '#8F9AAC',
    'glow': '#F7F1ED',
    'trim': '#100F0F',
    'skin': '#928680',
    'hair': '#51091A',
    'cloth': '#A99B94',
    // 自定义色名：逆向出的实际分区色
    // ⚠️ 不能取 #181617：明度 0.087 < 0.12，会触发 ShadeRamp 的
    // _expandableScale 极暗分支（只能上提，色阶铺到 1.00~2.20），
    // 实测手臂端面直接被推成 #FFFFFF。取原图 rArm.top 的实际色 #2B2728。
    'armor': '#2B2728',
    'armor2': '#201E1F',
    'wine': '#6C242A',
    'wineDark': '#330610',
    'pale': '#F7F1ED',
  },
  'head': {
    'base': 'skin',
    // `crest` 只是 1px 中轴装饰，不是整头头发 —— 头发由 outer.hat 的
    // hatStyle='hair' 铺满头顶/后脑/两侧。
    //
    // ⚠️ 已知渲染器局限：内层头顶 (8,0,8,8) 只会铺 head.base（肤色），
    // 没有「头顶是头发色」的表达方式。原图那里是酒红 #481823。
    // 这里用 crest=hair 在内层头顶补一条发色带，减少违和感。
    'crest': 'hair',
    'crestStyle': 'stripe',
    'foreheadGem': 'none',
    // 眼睛是灰蓝带紫、四行结构 → detailed
    'eyeStyle': 'detailed',
    'eye': 'eye',
    'jaw': '#9A8D87',
    'brow': 'wineDark',
    'mouth': 'trim',
    'mouthStyle': 'line',
    'blush': '#AD999E',
    'nose': 'none',
    'scar': 'none',
    'beard': 'none',
  },
  'body': {
    'base': 'cloth',
    // 胸甲：近黑
    'chest': 'armor',
    // 侧条：酒红
    'side': 'accent',
    'inner': 'armor2',
    // 胸口徽记：白色发亮
    'emblem': 'glow',
    'lower': 'wine',
    'pattern': 'none',
    'patternColor': 'accent2',
    'patternScale': 2,
  },
  'arms': {
    'base': 'armor',
    'shoulder': 'wine',
    'side': 'wineDark',
    // 袖口是白色
    'wrist': 'pale',
    'lower': 'armor2',
    'pattern': 'none',
    'patternColor': 'accent2',
    'patternScale': 2,
  },
  'legs': {
    // 原图左右腿异色（右酒红 / 左银蓝），渲染器只支持单色，按主调取酒红
    'base': 'wine',
    'center': 'none',
    'side': 'accent',
    'boot': 'wineDark',
    'trunks': 'none',
    // 腰带：白色亮边
    'belt': 'pale',
    'pattern': 'none',
    'patternColor': 'accent2',
    'patternScale': 2,
  },
  'outer': {
    // 帽子/头发外层用深酒红
    // 头发必须真的铺到头顶与后脑（原图 head.top/head.back 全是酒红）。
    'hat': 'hair',
    'hatStyle': 'hair',
    'hatTrim': 'none',
    // 外套：躯干布料色
    'jacket': 'cloth',
    // 手臂外层设为 none：内层 arms.base 本身就是近黑长袖，原图手臂是实心近黑。
    // 再套一层 full 会让 _fillGarment 六面全填 + edgeLight 刷最亮阶，
    // 实测把端面 rArm.top 从 #4D4B4A 推成 #FDFBFA（色差 305），必须关掉。
    'sleeves': 'none',
    // 腿同理：内层 legs.base 已是酒红裤筒，外层再填会重复且端面过亮。
    'pants': 'none',
    'glasses': 'none',
    'glassesStyle': 'round',
    // cuffs 会写到四肢的 overlay 区（overlay.rArm.front 等），
    // 原图那里是近黑 #1D1B1C 不是白。袖口色改由内层 arms.wrist 表达。
    'cuffs': 'none',
    // 原图 overlay.body.front 透明率 41%，说明外层是**镂空薄壳**不是实心衣面。
    // 用 panel 会继承内层像素把该透的地方填死（不透明像素从 2045 涨到 3202）。
    'garmentStyle': 'outline',
    // 四肢显式指定，不跟随 garmentStyle：outline 套到 4px 宽的手臂上
    // 会把左右两列吃掉，中间只剩 2 列。原图手臂是实心长袖，用 full。
    'armStyle': 'full',
    'legStyle': 'full',
    'hemCut': 'none',
    'rampSteps': 6,
    'trimOutline': true,
    // 原图整体是低饱和暗调，edgeLight 会把顶面/端面推成近白（实测 head.top
    // 从 #481823 变 #D5D0CE）。这张图不该有边缘反光。
    'edgeLight': false,
  },
  'cape': {
    'enabled': true,
    'base': 'accent',
    'trim': 'wineDark',
    'emblem': 'none',
    'style': 'plain',
  },
  'shading': 'ramp',
  // 原图 56 色，是低对比暗调皮肤。noise 调低到 0.03：
  // 噪声会把每个色阶抖成多个近似色，先被 colorLimit 吸走，反而破坏明暗。
  'noise': 0.03,
  // 24 太少：白色袖口 + 大量浅色布料的频次高，会占满名额，把近黑手臂
  // （频次低）吸到最近的浅色代表色上——实测 rArm.top 直接变 #FFFFFF。
  'colorLimit': 36,
};

const String _outDir = 'D:/MCWorkshop';

void main() {
  test('渲染逆向配方', () async {
    final parsed = parseRecipeResponse(jsonEncode(_recipeJson));
    // 走与生产完全一致的链路。
    final recipe = normalizeRenderFields(
      ensurePatternFromDescription(
        normalizeEnumFields(ensureInnerDetail(parsed)),
        'Crimson Sentinel',
      ),
    );

    final png = await paintPixelSkin(recipe);
    final path = '$_outDir/_replica_crimson_sentinel.png';
    File(path).writeAsBytesSync(png);
    // ignore: avoid_print
    print('已写出：$path  (${png.length} bytes)');

    // 也存一份配方，便于后续调整。
    final recipePath = '$_outDir/_replica_crimson_sentinel.json';
    File(recipePath).writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert(_recipeJson));
    // ignore: avoid_print
    print('配方：$recipePath');

    // 顺带把「原图 vs 复刻」并排，便于对比。
    await _makeCompare(png);

    expect(png.isNotEmpty, isTrue);
  }, timeout: const Timeout(Duration(minutes: 5)));
}

Future<void> _makeCompare(Uint8List ours) async {
  const src =
      r'C:/Users/asus/.workbuddy/clipboard-images/clipboard-2026-12-10T11-57-10-493Z-bb8c839b.png';
  if (!File(src).existsSync()) return;
  final theirs = File(src).readAsBytesSync();

  final a = await _rgba(theirs);
  final b = await _rgba(ours);
  const scale = 6;
  const pad = 8;
  final w = pad + 64 * scale * 2 + pad;
  final h = 64 * scale + pad * 2;
  final sheet = Uint8List(w * h * 4);
  for (var i = 0; i < sheet.length; i += 4) {
    sheet[i] = 22;
    sheet[i + 1] = 24;
    sheet[i + 2] = 28;
    sheet[i + 3] = 255;
  }

  void blit(Uint8List src64, int ox, int oy) {
    for (var y = 0; y < 64 * scale; y++) {
      for (var x = 0; x < 64 * scale; x++) {
        final si = ((y ~/ scale) * 64 + (x ~/ scale)) * 4;
        final di = ((oy + y) * w + (ox + x)) * 4;
        if (di + 3 >= sheet.length) continue;
        sheet[di] = src64[si];
        sheet[di + 1] = src64[si + 1];
        sheet[di + 2] = src64[si + 2];
        sheet[di + 3] = 255;
      }
    }
  }

  blit(a, pad, pad);
  blit(b, pad + 64 * scale + pad, pad);

  final png = await _encodePng(sheet, w, h);
  const out = '$_outDir/_replica_compare.png';
  File(out).writeAsBytesSync(png);
  // ignore: avoid_print
  print('对比图：$out  (左=原图 右=复刻)');
}

Future<Uint8List> _rgba(List<int> bytes) async {
  final codec = await ui.instantiateImageCodec(Uint8List.fromList(bytes));
  final f = await codec.getNextFrame();
  final d = await f.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  f.image.dispose();
  return d!.buffer.asUint8List();
}

Future<Uint8List> _encodePng(Uint8List rgba, int w, int h) async {
  final recorder = ui.PictureRecorder();
  final canvas = ui.Canvas(recorder);
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(rgba, w, h, ui.PixelFormat.rgba8888, completer.complete);
  final img = await completer.future;
  canvas.drawImage(img, ui.Offset.zero, ui.Paint());
  img.dispose();
  final pic = recorder.endRecording();
  final out = await pic.toImage(w, h);
  final bytes = await out.toByteData(format: ui.ImageByteFormat.png);
  out.dispose();
  pic.dispose();
  return bytes!.buffer.asUint8List();
}
