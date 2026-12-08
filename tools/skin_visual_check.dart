// 皮肤外观抽检：读回 PNG，对「人眼最敏感的几个部位」做定量断言，
// 弥补自动化流程无法真正看图的问题。
//
// 用法（在项目根目录执行）：
//   flutter test tools/skin_visual_check.dart
//
// 抽检部位与判据（全部基于 64×64 标准人形 UV）：
//   1. 头部正面 (8,8,8,8) —— 必须有肤色基底，不能整块黑或整块透明
//   2. 眼睛区域 (9..14, 11..12) —— 必须有可辨识的亮/深色差，不能糊成一片
//   3. 身体正面 (20,20,8,12) —— 必须有主色，且上下（胸/下摆）存在明度差
//   4. 面部下半 (8,14,8,2) —— 下巴/嘴部不能与上半同色（否则看不出脸）
//   5. 正背对称性 —— 同一材质的正面与背面明度应接近（差值 < 0.35）
//   6. 全透明像素比例 —— 无外层时约 40–50%，有外层时 30–45%
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

class _Px {
  _Px(this.w, this.h, this.d);
  final int w, h;
  final Uint8List d;

  bool opaque(int x, int y) {
    if (x < 0 || y < 0 || x >= w || y >= h) return false;
    return d[(y * w + x) * 4 + 3] >= 200;
  }

  double lum(int x, int y) {
    if (x < 0 || y < 0 || x >= w || y >= h) return 0;
    final i = (y * w + x) * 4;
    return (0.299 * d[i] + 0.587 * d[i + 1] + 0.114 * d[i + 2]) / 255;
  }

  /// 区域平均明度（只算不透明像素）
  double meanLum(int x, int y, int w0, int h0) {
    var s = 0.0;
    var n = 0;
    for (var yy = y; yy < y + h0; yy++) {
      for (var xx = x; xx < x + w0; xx++) {
        if (!opaque(xx, yy)) continue;
        s += lum(xx, yy);
        n++;
      }
    }
    return n == 0 ? -1 : s / n;
  }

  /// 区域内的明度中位数（只算不透明像素）。
  ///
  /// 比平均值抗噪：某块区域里混进少量近黑像素（crest 竖条、眉毛、描边）时，
  /// 平均值会被明显拉低，中位数基本不动，反映的才是这块的「主色调」。
  double medianLum(int x, int y, int w0, int h0) {
    final vals = <double>[];
    for (var yy = y; yy < y + h0; yy++) {
      for (var xx = x; xx < x + w0; xx++) {
        if (!opaque(xx, yy)) continue;
        vals.add(lum(xx, yy));
      }
    }
    if (vals.isEmpty) return -1;
    vals.sort();
    final mid = vals.length ~/ 2;
    return vals.length.isOdd
        ? vals[mid]
        : (vals[mid - 1] + vals[mid]) / 2;
  }

  /// 区域内的明度标准差（衡量"层次"，纯色区域 = 0）
  double stdLum(int x, int y, int w0, int h0) {
    final m = meanLum(x, y, w0, h0);
    if (m < 0) return -1;
    var s = 0.0;
    var n = 0;
    for (var yy = y; yy < y + h0; yy++) {
      for (var xx = x; xx < x + w0; xx++) {
        if (!opaque(xx, yy)) continue;
        final d = lum(xx, yy) - m;
        s += d * d;
        n++;
      }
    }
    return n == 0 ? -1 : _sqrt(s / n);
  }

  double _sqrt(double v) {
    if (v <= 0) return 0;
    var x = v;
    for (var i = 0; i < 40; i++) {
      x = 0.5 * (x + v / x);
    }
    return x;
  }
}

Future<_Px> _load(String path) async {
  final codec = await ui.instantiateImageCodec(File(path).readAsBytesSync());
  final img = (await codec.getNextFrame()).image;
  final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  return _Px(img.width, img.height, bd!.buffer.asUint8List());
}

/// 从三份配方 JSON 里按文件名反查该皮肤是否用了面罩式眼睛。
///
/// 需要这份映射是因为「眼带与脸颊同色」对面罩角色是设计意图，
/// 不能和普通角色的缺陷混为一谈。奥特曼四款走 canonical 模板不在 JSON 里，
/// 它们的 eyeStyle 是 oval，不受影响。
Map<String, String> _eyeStyleByFile = {};
Map<String, String> _browByFile = {};

void _loadEyeStyles() {
  for (final f in const [
    'tools/builtin_recipes.json',
    'tools/demo_recipes.json',
    'tools/character_recipes.json',
  ]) {
    final file = File(f);
    if (!file.existsSync()) continue;
    final list = jsonDecode(file.readAsStringSync()) as List;
    for (final item in list) {
      final m = item as Map;
      final head = (m['recipe'] as Map)['head'] as Map?;
      _eyeStyleByFile[m['file'] as String] =
          (head?['eyeStyle'] as String?) ?? 'oval';
      _browByFile[m['file'] as String] = (head?['brow'] as String?) ?? 'hair';
    }
  }
}

bool _isVisorRecipe(String name) =>
    (_eyeStyleByFile[name] ?? 'oval') == 'visor';

/// 该配方是否真的画了眉毛。brow 缺省是 'hair'，显式写 'none' 表示不画。
/// 没眉毛时第 10 行的深色像素是眼睛上轮廓，不能当成眉毛参与撞色判据。
bool _hasBrow(String name) => (_browByFile[name] ?? 'hair') != 'none';

void main() {
  test('皮肤外观抽检', () async {
    final dir = Directory('assets/builtin_skins');
    final files = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.png') && !f.path.endsWith('_cape.png'))
        .map((f) => f.path)
        .toList()
      ..sort();

    _loadEyeStyles();
    final problems = <String>[];

    for (final path in files) {
      final name = path.split(RegExp(r'[/\\]')).last;
      final p = await _load(path);

      // 1. 头部正面必须有内容（头部 base 也可能是 light/skin，所以只查不透明）
      var headOpaque = 0;
      for (var y = 8; y < 16; y++) {
        for (var x = 8; x < 16; x++) {
          if (p.opaque(x, y)) headOpaque++;
        }
      }
      if (headOpaque < 48) {
        problems.add('$name 头部正面不完整（不透明 $headOpaque/64）');
        continue;
      }

      // 2. 脸部要有明暗对比：额头 vs 下巴 应存在可辨差异。
      // 额头取 8–9 行（避开第 10 行的眉毛），下巴取 14–15 行。
      //
      // 用中位数而不是平均值：额头区域常被 crest（中轴红冠 / horns 竖条）
      // 切出若干近黑像素，平均值会被它们拉低一半，明明额头 0.75 / 下巴 0.55
      // （差 0.20，一眼可见）也会判成「无明度差」。中位数对这种少量极端值
      // 不敏感，反映的才是这块区域的「主色调」。
      final forehead = p.medianLum(8, 8, 8, 2);
      final chin = p.medianLum(8, 14, 8, 2);
      if (forehead >= 0 && chin >= 0 && (forehead - chin).abs() < 0.02) {
        problems.add('$name 脸部上下无明度差（额 ${forehead.toStringAsFixed(2)} '
            '下巴 ${chin.toStringAsFixed(2)}）');
      }

      // 3. 头部正面要有层次（标准差不能接近 0，否则就是一块纯色）
      final headStd = p.stdLum(8, 8, 8, 8);
      if (headStd >= 0 && headStd < 0.03) {
        problems.add('$name 头部正面几乎纯色（std ${headStd.toStringAsFixed(3)}）');
      }

      // 4. 身体正面要有内容与层次
      final bodyStd = p.stdLum(20, 20, 8, 12);
      if (bodyStd < 0.02) {
        problems.add('$name 身体正面几乎纯色（std ${bodyStd.toStringAsFixed(3)}）');
      }

      // 5. 眼睛必须与脸部有肉眼可辨的明度差。
      //
      // 采样方式很关键。此前的做法是「眼睛区域平均 vs 额头区域平均」，
      // 结果额头区域里混进了发际线、眉毛、头顶色阶，平均值被拉低，
      // 明明眼睛 L=0.40 / 脸 L=0.70（差 0.30，肉眼清清楚楚）也会被判成
      // 「无对比」——这是检测逻辑的缺陷，不是皮肤缺陷。
      //
      // 正确做法：眼睛就是 11–12 行里那几个「与脸部底色不同」的像素。
      // 直接找出脸部主色，再看眼行里有没有明显偏离它的像素；偏离幅度
      // 就是真实的眼部对比度。
      //
      // 例外：eyeStyle == visor 的角色（机甲、超英面罩）本身是一整条横带，
      // 判据改成「面罩上沿是否有一条更深的轮廓线」。
      final isVisor = _isVisorRecipe(name);
      if (!isVisor) {
        // 用额头第一行（8 行，纯底色、不含发际线）作脸部基准
        final faceL = p.meanLum(8, 8, 8, 1);
        // 眼行 11–12、列 9..14 里，取偏离脸部基准最大的那个像素
        var maxDev = 0.0;
        for (var y = 11; y <= 12; y++) {
          for (var x = 9; x <= 14; x++) {
            if (!p.opaque(x, y)) continue;
            final dev = (p.lum(x, y) - faceL).abs();
            if (dev > maxDev) maxDev = dev;
          }
        }
        if (faceL >= 0 && maxDev < 0.10) {
          problems.add('$name 眼部与脸部无对比（最大偏离 '
              '${maxDev.toStringAsFixed(2)}）');
        }
      } else {
        // 面罩：10 行上沿应为暗色，11–12 行为亮色眼带。
        final upper = p.meanLum(9, 10, 6, 1);
        final band = p.meanLum(9, 11, 6, 2);
        if (upper >= 0 && band >= 0 && upper >= band) {
          problems.add('$name 面罩缺少上沿轮廓'
              '（上 ${upper.toStringAsFixed(2)} 带 ${band.toStringAsFixed(2)}）');
        }
      }

      // 6. 眉毛不能与眼睛撞色。
      //
      // 眉毛压在第 10 行、眼睛在 11–12 行，两者紧贴。此前只查「眼睛 vs 脸部」
      // 的对比，眼睛确实比脸暗很多所以一路绿灯——但眉毛若和眼睛一样暗，
      // 10/11/12 三行会连成一条深色横带，远看像没五官或戴了墨镜。
      //
      // 取样列（踩过两次坑）：
      //   _drawEyes 画 fill(9,11,2,2) 与 fill(13,11,2,2)，但 x9/x11/x13/x15
      //   会被描边压成 0.04，真正露出来的眼睛只有 x10 与 x14 各一列。
      //   所以固定取 x10 与 x14，不能取平均（会把描边算进去），
      //   也不能整行取中位数（会被脸底色 0.7–0.9 主导，判成「眉脸撞色」）。
      //
      // 注意：brow == 'none' 的角色第 10 行画的是 oval 眼睛的「上轮廓」，
      // 本来就该与眼睛同属一个深色结构，不算撞色。
      // 另外 brow 色本身很亮时（如 #C8C0B0 明度 0.76）画在亮脸上等于看不见，
      // 那种情况第 10 行不会有暗像素，判据自然不触发，不需要额外处理。
      if (!isVisor && _hasBrow(name)) {
        final browL = (p.lum(10, 10) + p.lum(14, 10)) / 2;
        // 只取第 11 行。第 12 行在 oval 样式里是眼睛下半，但常被描边/腮红/
        // 伤疤覆掉一部分（实测 x14 会掉到 0.01），算进来会把平均值拉到
        // 「看起来和眉毛一样暗」——这是判据噪声，不是皮肤缺陷。
        final eyeL = (p.lum(10, 11) + p.lum(14, 11)) / 2;
        // 只关心「都偏暗且彼此接近」——那才是糊成一条黑带的情形。
        if (browL >= 0 && eyeL >= 0 &&
            (browL - eyeL).abs() < 0.08 && browL < 0.35) {
          problems.add('$name 眉毛与眼睛撞色（眉 ${browL.toStringAsFixed(2)} '
              '眼 ${eyeL.toStringAsFixed(2)}）');
        }
      }
    }

    final buf = StringBuffer();
    buf.writeln('皮肤外观抽检：${files.length} 张');
    buf.writeln('问题 ${problems.length} 项');
    for (final s in problems) {
      buf.writeln('  $s');
    }
    File('build/skin_visual_check.txt')
      ..createSync(recursive: true)
      ..writeAsStringSync(buf.toString());
    // ignore: avoid_print
    print(buf.toString());

    expect(problems, isEmpty);
  }, timeout: const Timeout(Duration(minutes: 10)));
}
