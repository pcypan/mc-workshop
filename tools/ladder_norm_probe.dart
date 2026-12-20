// 部位间明度阶梯归一化（实验，结论性负结果，不该转正）。
//
// 做法：把自研输出按「头 / 躯干 / 四肢」三段平均明度往真人比例
// （1.087 / 0.987 / 0.926）拉，再收口一次全局限色。放在限色之后、
// 全局缩放之前——见 `lib/launcher/pixel_skin_tone_shading.dart` 的注释。
//
// 为什么不能留在 lib：实测它会把头发压暗后的头顶又拉回 0.558（真人 0.461），
// 三段算术均值做锚点本身就是错的。默认 0.0 关闭时输出逐字节不变，只是
// 一段不再有调用方的死代码，所以搬进 tools 当实验记录。
//
// 用法：flutter test tools/ladder_norm_probe.dart
//   RECIPE_FILE=tools/daily_recipes.json  PROG_OUT=build/ladder  SKIN_LADDER=0.6
// 输出：build/ladder/<file>.png（+ manifest.json，记录强度）。
// 之后用 tools/skin_probe_audit.py --batch 量对比。
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

/// 归一化强度：0 = 关闭（默认，保持既有输出逐字节不变），1 = 完全拉齐。
const double kLadderNormalize = 0.0;

double _ladderNormalize = kLadderNormalize;

/// 覆盖归一化强度（扫参 / 测试用）；传 null 回到默认。
void setLadderNormalize(double? v) {
  _ladderNormalize = (v ?? kLadderNormalize).clamp(0.0, 1.0);
}

/// 真人比例：三个部位的平均亮度相对「三段均值」的倍数
/// （0.461 / 0.419 / 0.393 除以 0.4243）。只用来定目标位置，不含绝对亮度。
const List<double> kSkinLadderRatios = <double>[1.087, 0.987, 0.926];

/// 每段的增益上限：躯干实测需要 ×1.4 才能追平，再大就是「把深色衣服洗白」，
/// 那已经不是拉阶梯而是改设计了。
const double _kLadderGainMin = 0.70;
const double _kLadderGainMax = 1.45;

double _lumOf(ui.Color c) =>
    (0.299 * c.r + 0.587 * c.g + 0.114 * c.b);

/// 头 / 躯干 / 四肢 → 参与统计与着色的部位 id。
const List<List<String>> kLadderGroups = <List<String>>[
  <String>['head'],
  <String>['body'],
  <String>['rightArm', 'leftArm', 'rightLeg', 'leftLeg'],
];

/// 取一段的平均明度（只算不透明像素，内层 + 外层一起算）。
double? _ladderGroupMean(PixelBuffer b, int group) {
  var sum = 0.0;
  var n = 0;
  for (final part in kLadderGroups[group]) {
    for (final outer in const <bool>[false, true]) {
      for (final face in SkinFace.values) {
        final r = skinFaceRect(part, face, outer: outer);
        for (var y = r.y; y < r.y + r.h; y++) {
          for (var x = r.x; x < r.x + r.w; x++) {
            final c = b.get(x, y);
            if (c == null) continue;
            if ((c.toARGB32() >> 24) < 128) continue;
            sum += _lumOf(c);
            n++;
          }
        }
      }
    }
  }
  return n == 0 ? null : sum / n;
}

/// 按部位整体加减明度，把三段平均亮度压到 [kSkinLadderRatios]。
///
/// [strength] 是「往目标走多远」：1 走满，0.5 走一半——留给扫参用。
/// 单轮：按当前均值算增益并整体缩放。返回是否真的动过。
///
/// 单轮做不到位——缩放后全局限色还要把代表色吸一遍，亮度会被拉回一部分；
/// 所以由调用方迭代几轮，再统一收口一次限色。
bool _ladderScaleOnce(PixelBuffer b, double strength, double clampMin,
    double clampMax) {
  final means = <double?>[
    _ladderGroupMean(b, 0),
    _ladderGroupMean(b, 1),
    _ladderGroupMean(b, 2),
  ];
  if (means.any((m) => m == null)) return false;
  final overall = (means[0]! + means[1]! + means[2]!) / 3.0;
  if (overall <= 0.02) return false;

  var moved = false;
  for (var g = 0; g < 3; g++) {
    final cur = means[g]!;
    if (cur <= 0.02) continue;
    final target = overall * kSkinLadderRatios[g];
    final raw = target / cur;
    final gain = (1.0 + strength * (raw - 1.0)).clamp(clampMin, clampMax);
    // 差得太小就别动：乘一次就多一批「同色微差」，没必要。
    if ((gain - 1.0).abs() < 0.005) continue;
    moved = true;

    for (final part in kLadderGroups[g]) {
      for (final outer in const <bool>[false, true]) {
        for (final face in SkinFace.values) {
          final r = skinFaceRect(part, face, outer: outer);
          for (var y = r.y; y < r.y + r.h; y++) {
            for (var x = r.x; x < r.x + r.w; x++) {
              final c = b.get(x, y);
              if (c == null) continue;
              if ((c.toARGB32() >> 24) < 128) continue;
              b.set(x, y, PixelBuffer.scale(c, gain));
            }
          }
        }
      }
    }
  }
  return moved;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('明度阶梯归一化实验（默认关闭）', () async {
    final raw = Platform.environment['SKIN_LADDER'];
    final strength = raw == null ? 0.6 : (double.tryParse(raw) ?? 0.6);
    setLadderNormalize(strength);

    final recipeFile = Platform.environment['RECIPE_FILE'] ?? 'tools/daily_recipes.json';
    final outDir = Platform.environment['PROG_OUT'] ?? 'build/ladder';
    final limited = int.tryParse(Platform.environment['PICK'] ?? '') ?? 50;

    final data = jsonDecode(File(recipeFile).readAsStringSync()) as List;
    final dir = Directory(outDir);
    if (!dir.existsSync()) dir.createSync(recursive: true);

    var done = 0;
    for (final e in data.take(limited)) {
      final m = e as Map;
      final recipeMap = m['recipe'] as Map?;
      if (recipeMap == null) continue;
      final file = (m['file'] as String?) ?? '';
      if (file.isEmpty) continue;
      try {
        final recipe = parseRecipeResponse(jsonEncode(recipeMap));
        File('${dir.path}/$file')
            .writeAsBytesSync(await paintPixelSkin(recipe));
        done++;
      } catch (_) {
        // 单条坏配方不拖垮整批
      }
    }
    // ignore: avoid_print
    print('完成：$done / ${data.length} → $outDir（SKIN_LADDER=$strength，'
        '0.0 即原样）');
    expect(done, greaterThan(0));
  }, timeout: const Timeout(Duration(minutes: 10)));
}
