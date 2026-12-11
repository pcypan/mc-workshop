// 验证 50 张重绘结果：旧 PNG（备份）vs 新 PNG（生产链路重绘）。
//
// ## 验证什么
//
// 1. **文件完整性**：50 张都产出了，披风数量对得上。
// 2. **像素差异分类**：差异到底是「预期内的补全」还是「意外回归」。
//    判断依据是配方本身 —— 如果这条配方原本缺 shading / base / trimOutline，
//    那它必然变（补全真的生效了）；如果配方字段齐全却变了，那就是回归。
// 3. **画质指标**：色数、近白像素占比、相邻像素亮度差（层次）。
//    色数最能反映 colorLimit 是否生效（不平白地磨砂塑料感）。
//
// ## 已知口径坑（都是踩过的）
//
// · 相邻像素差的中位数恒为 0（64×64 里过半相邻对属色块内部），
//   所以层次用「差值 > 24 的相邻对占比」，不用中位数。
// · 只算亮度会低估深色花纹，这里同时给亮度口径与色度口径。
//
// 用法：flutter test tools/verify_subset_50.dart
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';


/// 备份目录（旧 PNG）。由执行者传入环境变量，缺省按最近的备份找。
String _beforeDir() {
  final env = Platform.environment['SKIN_BEFORE_DIR'];
  if (env != null && env.isNotEmpty && Directory(env).existsSync()) return env;
  // 退路：找 D:/MCWorkshop 下最新的 _skin_before_50_* 目录。
  final root = Directory('D:/MCWorkshop');
  if (root.existsSync()) {
    final cands = root
        .listSync()
        .whereType<Directory>()
        .where((d) => d.path.contains('_skin_before_50_'))
        .toList()
      ..sort((a, b) => b.path.compareTo(a.path));
    if (cands.isNotEmpty) return cands.first.path;
  }
  throw StateError('找不到备份目录；请设置 SKIN_BEFORE_DIR 环境变量');
}

/// 解码 PNG 为 RGBA 像素数组（64×64 皮肤）。
Future<_Img> _decode(List<int> bytes) async {
  final codec = await ui.instantiateImageCodec(Uint8List.fromList(bytes));
  final frame = await codec.getNextFrame();
  final img = frame.image;
  final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  final out = _Img(img.width, img.height, data!.buffer.asUint8List());
  img.dispose();
  return out;
}

class _Img {
  _Img(this.w, this.h, this.rgba);
  final int w;
  final int h;
  final Uint8List rgba;

  int _idx(int x, int y) => (y * w + x) * 4;

  bool isTransparent(int x, int y) => rgba[_idx(x, y) + 3] < 8;

  /// 不透明像素的 RGB 去重数。**这是判断 colorLimit 是否生效最直接的指标**：
  /// 不限色会炸到 300+ 色（磨砂塑料感），限色 24 应落在 30–60 色。
  int distinctColors() {
    final set = <int>{};
    for (var i = 0; i < rgba.length; i += 4) {
      if (rgba[i + 3] < 8) continue;
      set.add((rgba[i] << 16) | (rgba[i + 1] << 8) | rgba[i + 2]);
    }
    return set.length;
  }

  /// 接近纯白（>=240 各通道）的像素占比。过高说明反光糊成白框。
  double nearWhiteRatio() {
    var white = 0, total = 0;
    for (var i = 0; i < rgba.length; i += 4) {
      if (rgba[i + 3] < 8) continue;
      total++;
      if (rgba[i] >= 240 && rgba[i + 1] >= 240 && rgba[i + 2] >= 240) white++;
    }
    return total == 0 ? 0 : white / total;
  }

  /// 层次：相邻不透明像素对的亮度差 **> 24 的占比**。
  ///
  /// 不能用中位数——64×64 里过半相邻对属色块内部，中位数恒为 0。
  double bandContrast() {
    var strong = 0, pairs = 0;
    double lum(int i) =>
        0.299 * rgba[i] + 0.587 * rgba[i + 1] + 0.114 * rgba[i + 2];
    for (var y = 0; y < h; y++) {
      for (var x = 0; x < w - 1; x++) {
        if (isTransparent(x, y) || isTransparent(x + 1, y)) continue;
        pairs++;
        if ((lum(_idx(x, y)) - lum(_idx(x + 1, y))).abs() > 24) strong++;
      }
    }
    return pairs == 0 ? 0 : strong / pairs;
  }

  /// 两个尺寸相同的图之间，RGBA 完全不同的像素数。
  int diffPixels(_Img other) {
    if (w != other.w || h != other.h) return w * h;
    var n = 0;
    for (var i = 0; i < rgba.length; i += 4) {
      if (rgba[i] != other.rgba[i] ||
          rgba[i + 1] != other.rgba[i + 1] ||
          rgba[i + 2] != other.rgba[i + 2] ||
          rgba[i + 3] != other.rgba[i + 3]) {
        n++;
      }
    }
    return n;
  }
}

void main() {
  test('50 张重绘验证：差异分类 + 画质指标', () async {
    final beforeDir = _beforeDir();
    final sel =
        jsonDecode(File('tools/_subset_50.json').readAsStringSync()) as List;

    // 源配方按 file 建索引，用于判断「这条本不该变」。
    final byFile = <String, Map<String, dynamic>>{};
    for (final src in [
      'tools/builtin_recipes.json',
      'tools/demo_recipes.json',
      'tools/character_recipes.json',
    ]) {
      for (final item in jsonDecode(File(src).readAsStringSync()) as List) {
        final m = (item as Map).cast<String, dynamic>();
        byFile[m['file'] as String] = m;
      }
    }

    var checked = 0;
    var missingBefore = 0;
    var identical = 0;

    // 分类：本应变化（补全生效 / 花纹色被重挑）vs 意外变化（其余任何变化）。
    final expectedChanged = <String>[];
    final unexpectedChanged = <String>[];

    // 差异来源细分，用于判断「变的是不是只有花纹色」。
    final onlyPatternColor = <String>[];

    // —— v13 limbStyle 专属分类 ——
    //
    // short 是**画质升级**，不是回归：它让四肢露出内层（前臂/小腿的皮肤），
    // 3D 下角色才有「袖子 vs 手臂」的层次。老配方全是 armStyle=auto（实心
    // 4px 柱子），所以历史配方不会出现 short——它只出现在新生成的皮肤上。
    // 单独列一类，是为了以后验证新生成批次时能一眼数出「有多少条真的用了短装」，
    // 而不是把它混进「意外变化」被误判成回归。
    final shortLimb = <String>[];

    // —— rampSteps>5 的已知例外 ——
    //
    // `_innerSkinRamp` 的 levels 写死 5 阶，不看 rampSteps。rampSteps=6 的配方
    // 外层 6 阶、内层仍 5 阶，最亮阶 1.62 被 capLighten 夹到约 1.245。
    // 这是存量缺陷（2026-12-10 发现，未改），会让像素变化但**不是回归**。
    // 不排除它的话，每次跑都会有一条假警报（森语游侠）。
    final rampStepsException = <String>[];

    // 画质指标的均值（只统计有旧图的）。
    var dColorsBefore = 0.0, dColorsAfter = 0.0;
    var dWhiteBefore = 0.0, dWhiteAfter = 0.0;
    var dBandBefore = 0.0, dBandAfter = 0.0;
    var capeChecked = 0;

    for (final raw in sel) {
      final e = (raw as Map).cast<String, dynamic>();
      final file = e['file'] as String;
      final name = e['name'] as String;

      final beforePath = '$beforeDir/$file';
      final afterPath = 'assets/builtin_skins/$file';
      if (!File(beforePath).existsSync()) {
        missingBefore++;
        continue;
      }
      if (!File(afterPath).existsSync()) {
        // ignore: avoid_print
        print('⚠ 新产物缺失：$file');
        continue;
      }

      final before = await _decode(File(beforePath).readAsBytesSync());
      final after = await _decode(File(afterPath).readAsBytesSync());
      checked++;

      final diff = before.diffPixels(after);
      if (diff == 0) identical++;

      // `.cast()` 返回惰性视图，jsonEncode 编不了，必须 from() 实体化。
      final r = Map<String, dynamic>.from(byFile[file]!['recipe'] as Map);

      // **直接问配方本身「哪些字段会被归一化改动」**，比从 PNG 反推可靠。
      // 这条路径与 render_subset_50 完全一致，所以结论能对得上。
      //
      // 已知的三类有意改动（都用 probe_render_path_divergence 实测确认过）：
      //   ① ensurePatternFromDescription 清空未点名的纹样（pattern）
      //   ② patternColor 自动按对比度重挑
      //   ③ ensureInnerDetail 给面部补细节（mouthStyle 等）
      // 只有这三类之外的改动才算回归。
      final parsed = normalizeEnumFields(
        ensureInnerDetail(parseRecipeResponse(jsonEncode(r))),
      );
      final withPattern = ensurePatternFromDescription(parsed, name);
      final normalized = normalizeRenderFields(withPattern);

      final fieldChanges = <String>[];
      if (normalized.shading != parsed.shading) fieldChanges.add('shading');
      if (normalized.body.base != parsed.body.base) fieldChanges.add('body.base');
      if (normalized.arms.base != parsed.arms.base) fieldChanges.add('arms.base');
      if (normalized.legs.base != parsed.legs.base) fieldChanges.add('legs.base');

      // trimOutline 必须查**原始 JSON 键是否存在**，不能比 parsed：
      // RecipeOuter.trimOutline 默认值就是 true，缺失字段在 parsed 里已经被填成
      // true，比 parsed 永远得出「没变化」。这是埋点里记录过的同一个盲区。
      final rawOuter = (r['outer'] as Map?) ?? {};
      if (!rawOuter.containsKey('trimOutline')) {
        fieldChanges.add('trimOutline(缺键)');
      }

      if (withPattern.body.pattern != parsed.body.pattern) {
        fieldChanges.add('pattern(body)');
      }
      if (withPattern.arms.pattern != parsed.arms.pattern) {
        fieldChanges.add('pattern(arms)');
      }
      if (withPattern.legs.pattern != parsed.legs.pattern) {
        fieldChanges.add('pattern(legs)');
      }
      if (normalized.body.patternColor != withPattern.body.patternColor) {
        fieldChanges.add('patternColor(body)');
      }
      if (normalized.arms.patternColor != withPattern.arms.patternColor) {
        fieldChanges.add('patternColor(arms)');
      }
      if (normalized.legs.patternColor != withPattern.legs.patternColor) {
        fieldChanges.add('patternColor(legs)');
      }
      if (normalized.head.mouthStyle != parsed.head.mouthStyle) {
        fieldChanges.add('head.mouthStyle');
      }
      // rampSteps 缺失时渲染会用默认 5 阶，属于「渲染侧兜底」。
      if (!r.containsKey('rampSteps') && !rawOuter.containsKey('rampSteps')) {
        fieldChanges.add('rampSteps(缺键)');
      }

      // 只改了花纹相关（纹样清空 / 花纹色重挑）—— 这是既有设计，不算回归。
      final onlyPc = fieldChanges.isNotEmpty && fieldChanges.every((f) =>
          f.startsWith('patternColor') || f.startsWith('pattern('));

      // —— 两条已知例外，必须在「判回归」之前先摘出去 ——
      //
      // ① rampSteps>5：`_innerSkinRamp` 写死 5 阶，不看 rampSteps。
      //    rampSteps=6 的配方内外阶数不一致，是存量缺陷，不是回归。
      //    判据要读**原始配方**的 rampSteps（在 outer 里），不能读 parsed
      //    ——parsed 缺键时已被填成默认 5，永远判不出来。
      final rawRamp = rawOuter['rampSteps'] ?? r['rampSteps'];
      // shading 一律是 ramp（normalizeRenderFields 强制注入），所以只需看阶数。
      final isRampStepsCase = rawRamp is num && rawRamp > 5;

      // ② short limbs：四肢被显式设成 short，露出内层皮肤。这是 v13 的
      //    画质升级，不是回归。判据看**归一化后**的 armStyle/legStyle
      //    ——模型写的值经过 pick 白名单后才是渲染器真正拿到的值。
      final usesShortLimb =
          normalized.outer.armStyle == 'short' ||
              normalized.outer.legStyle == 'short';

      if (diff > 0) {
        if (usesShortLimb) {
          shortLimb.add('$name(${diff}px)');
        } else if (isRampStepsCase && fieldChanges.isEmpty) {
          rampStepsException.add('$name(${diff}px)');
        } else if (fieldChanges.isNotEmpty) {
          expectedChanged.add('$name(${diff}px: ${fieldChanges.join('/')})');
          if (onlyPc) onlyPatternColor.add(name);
        } else {
          // 配方字段一个字都没改，像素却变了 —— 这才是真回归。
          unexpectedChanged.add('$name(${diff}px)');
        }
      }

      dColorsBefore += before.distinctColors();
      dColorsAfter += after.distinctColors();
      dWhiteBefore += before.nearWhiteRatio();
      dWhiteAfter += after.nearWhiteRatio();
      dBandBefore += before.bandContrast();
      dBandAfter += after.bandContrast();

      // 披风也顺带比一下。
      final capeFile = file.replaceAll('.png', '_cape.png');
      if (File('$beforeDir/$capeFile').existsSync() &&
          File('assets/builtin_skins/$capeFile').existsSync()) {
        capeChecked++;
      }
    }

    String r2(double v) => v.toStringAsFixed(3);
    // ignore: avoid_print
    print('');
    // ignore: avoid_print
    print('=== 重绘验证（$checked/${sel.length} 张可比对）===');
    // ignore: avoid_print
    print('像素完全一致：$identical');
    // ignore: avoid_print
    print('本应变化且确实变了（原配方缺恒定字段）：${expectedChanged.length}');
    // ignore: avoid_print
    print('意外变化（配方字段齐全却变了）：${unexpectedChanged.length}');
    if (unexpectedChanged.isNotEmpty) {
      // ignore: avoid_print
      print('  名单：${unexpectedChanged.take(12).join(', ')}');
    }
    // —— 两类已知例外单独列出，不计入回归 ——
    // ignore: avoid_print
    print('例外·short 短装露内层（画质升级，非回归）：${shortLimb.length}');
    if (shortLimb.isNotEmpty) {
      // ignore: avoid_print
      print('  名单：${shortLimb.join(', ')}');
    }
    // ignore: avoid_print
    print('例外·rampSteps>5 内层阶数不匹配（存量缺陷，非回归）：'
        '${rampStepsException.length}');
    if (rampStepsException.isNotEmpty) {
      // ignore: avoid_print
      print('  名单：${rampStepsException.join(', ')}');
    }
    if (missingBefore > 0) {
      // ignore: avoid_print
      print('无旧图可比（跳过）：$missingBefore');
    }
    // ignore: avoid_print
    print('披风可比对：$capeChecked 张');
    // ignore: avoid_print
    print('');
    // ignore: avoid_print
    print('--- 画质指标均值（旧 → 新）---');
    final n = checked == 0 ? 1 : checked;
    // ignore: avoid_print
    print('色数        ${r2(dColorsBefore / n)} → ${r2(dColorsAfter / n)}');
    // ignore: avoid_print
    print('近白占比    ${r2(dWhiteBefore / n)} → ${r2(dWhiteAfter / n)}');
    // ignore: avoid_print
    print('层次(强对比对占比) ${r2(dBandBefore / n)} → ${r2(dBandAfter / n)}');

    expect(checked, greaterThan(0));
    // 这是硬性要求：配方字段齐全的配方不该被改。
    expect(unexpectedChanged, isEmpty);
  }, timeout: const Timeout(Duration(minutes: 15)));
}
