// 对照实验的量化指标：外层躯干（overlay front 16,32 8×12）的覆盖率、
// 色数与平均亮度，以及内层躯干（base front 20,20 8×12）的亮度。
//
// 用法：flutter test tools/skin_ab_stats.dart
// 读 build/ab/{before,after}.json，逐角色打印一行，可直接贴进结论表。
//
// 为什么不用工具里已有的分析脚本：build/skin_study/analyze.py 是离线扫描
// 真实皮肤 PNG 集合的，吃的是磁盘目录；这里要评的是「配方 → 渲染结果」，
// 必须走 paintPixelSkin，所以现算。
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

/// 外层躯干正面 UV（16,32,8,12）与外层躯干的「实体」区域。
const int _ox = 16, _oy = 32, _ow = 8, _oh = 12;
/// 内层躯干正面 UV（20,20,8,12）。
const int _bx = 20, _by = 20, _bw = 8, _bh = 12;

Future<Uint8List> _rgba(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final frame = await codec.getNextFrame();
  final bd = await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  frame.image.dispose();
  return bd!.buffer.asUint8List();
}

class _Stat {
  double cover = 0; // 外层躯干不透明像素占比
  int colors = 0; // 该区域不同 RGB 数
  double lum = 0; // 该区域平均亮度 0..255
  double baseLum = 0; // 内层躯干平均亮度
}

_Stat _measure(Uint8List rgba, int w) {
  final s = _Stat();
  final seen = <int>{};
  var n = 0, sum = 0, sumBase = 0, nBase = 0;
  for (var y = 0; y < _oh; y++) {
    for (var x = 0; x < _ow; x++) {
      final i = ((_oy + y) * w + (_ox + x)) * 4;
      final a = rgba[i + 3];
      if (a < 8) continue;
      n++;
      final r = rgba[i], g = rgba[i + 1], b = rgba[i + 2];
      seen.add((r << 16) | (g << 8) | b);
      sum += ((r * 299 + g * 587 + b * 114) / 1000).round();
    }
  }
  s.cover = n / (_ow * _oh);
  s.colors = seen.length;
  s.lum = n == 0 ? 0 : sum / n;
  for (var y = 0; y < _bh; y++) {
    for (var x = 0; x < _bw; x++) {
      final i = ((_by + y) * w + (_bx + x)) * 4;
      if (rgba[i + 3] < 8) continue;
      nBase++;
      sumBase +=
          ((rgba[i] * 299 + rgba[i + 1] * 587 + rgba[i + 2] * 114) / 1000)
              .round();
    }
  }
  s.baseLum = nBase == 0 ? 0 : sumBase / nBase;
  return s;
}

Future<_Stat> _statOf(Map recipe) async {
  final r = parseRecipeResponse(jsonEncode(recipe));
  final png = await paintPixelSkin(r);
  final rgba = await _rgba(png);
  return _measure(rgba, 64);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('外层改造前后指标', () async {
    final before =
        (jsonDecode(File('build/ab/before.json').readAsStringSync())
                as List<dynamic>)
            .cast<Map>();
    final after = (jsonDecode(File('build/ab/after.json').readAsStringSync())
            as List<dynamic>)
        .cast<Map>();

    // ignore: avoid_print
    print('角色 | 躯干覆盖 before→after | 色数 b→a | 外层亮度 b→a | 内层亮度');
    for (var i = 0; i < before.length; i++) {
      final b = await _statOf(before[i]['recipe'] as Map);
      final a = await _statOf(after[i]['recipe'] as Map);
      final name = before[i]['name'];
      // ignore: avoid_print
      print('$name | ${(b.cover * 100).round()}%→${(a.cover * 100).round()}% '
          '| ${b.colors}→${a.colors} '
          '| ${b.lum.toStringAsFixed(0)}→${a.lum.toStringAsFixed(0)} '
          '| ${b.baseLum.toStringAsFixed(0)}');
    }
  });
}
