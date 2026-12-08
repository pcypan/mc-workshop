// 单张皮肤像素探针：把指定皮肤的某个 UV 区域逐行打印成字符画 + 明度值，
// 用来在不看图的情况下判断「这块到底画成了什么」。
//
// 用法：
//   flutter test tools/skin_pixel_probe.dart --plain-name "探针"
// 改 _target / _region 换要看的皮肤与区域。
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';

const String _target = 'abyssal-contractee.png';
// 身体正面 UV：x 20..27, y 20..31
const int _rx = 8, _ry = 8, _rw = 8, _rh = 8;
// 同时看 back 面 (24,8) 与 top (8,0)

void main() {
  test('探针', () async {
    final codec = await ui.instantiateImageCodec(
        File('assets/builtin_skins/$_target').readAsBytesSync());
    final img = (await codec.getNextFrame()).image;
    final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
    final d = bd!.buffer.asUint8List();
    final w = img.width;

    final buf = StringBuffer();
    buf.writeln('$_target  区域 ($_rx,$_ry,$_rw,$_rh)  ${img.width}x${img.height}');
    // 调色板：把每个不同颜色映射成一个字符
    final chars = '0123456789abcdefghijklmnopqrstuvwxyz';
    final map = <int, String>{};
    final legend = <String>[];

    for (var y = _ry; y < _ry + _rh; y++) {
      final rowHex = StringBuffer();
      final rowCh = StringBuffer();
      for (var x = _rx; x < _rx + _rw; x++) {
        final i = (y * w + x) * 4;
        final a = d[i + 3];
        final key = (a << 24) | (d[i] << 16) | (d[i + 1] << 8) | d[i + 2];
        if (a < 200) {
          rowCh.write('.');
          rowHex.write('  ......  ');
          continue;
        }
        var ch = map[key];
        if (ch == null) {
          ch = chars[map.length % chars.length];
          map[key] = ch;
          legend.add('$ch = #${key.toRadixString(16).padLeft(8, '0').substring(2)} '
              '(a=$a)');
        }
        rowCh.write(ch);
        final lum = (0.299 * d[i] + 0.587 * d[i + 1] + 0.114 * d[i + 2]) / 255;
        rowHex.write(lum.toStringAsFixed(2).padLeft(4) + '  ');
      }
      buf.writeln('y=$y ${rowCh.toString()}   ${rowHex.toString()}');
    }
    buf.writeln();
    buf.writeln('不同颜色 ${map.length} 种：');
    for (final l in legend) {
      buf.writeln('  $l');
    }
    // ignore: avoid_print
    print(buf.toString());
  }, timeout: const Timeout(Duration(minutes: 2)));
}
