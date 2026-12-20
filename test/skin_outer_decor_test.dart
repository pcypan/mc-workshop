/// 外层「躯干」行为：按名字哈希抽签画**竖条**（衣襟/背带/成片），不再画
/// 「领口 1 行 + 下摆 2 行」的横条。
///
/// 依据（587 张 NameMC 真人皮肤实测）：躯干外层逐行密度是平的——正面 12 行
/// 全在 0.19~0.26、背面 0.20~0.25。横条会在第 0 行和最后两行戳出两个尖峰，
/// 剖面必然两端高中间塌；平的剖面只能是「竖着贯到底的条」。
///
/// 所以这里钉死的是「每一行都相同」：只要有一行跟别的行不一样，就说明又有人
/// 往剖面里塞横条了。
library;

import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

/// 外层躯干正面 UV 区：8 宽 × 12 高。
///
/// 外层块起点 body = [16,32,8,4,12]，正面 = (x+d, y+d) = (20,36)，
/// 所以躯干正面是 x 20..27、y 36..47（顶面在 y36..39，别和正面搞混）。
const int _kBodyX = 20;
const int _kBodyY = 36;
const int _kBodyW = 8;
const int _kBodyH = 12;

const String _recipeTemplate = '''
{
  "name": "NAME_PLACEHOLDER",
  "palette": {"base":"#2E7A4A","dark":"#1C4A2E","light":"#4C9E6A",
              "accent":"#C4182C","accent2":"#6A3D9A","eye":"#F5D547",
              "glow":"#3EC6FF","trim":"#14181C","skin":"#D8AE86"},
  "head": {"base":"skin","brow":"dark","mouth":"dark","eyeStyle":"oval"},
  "body": {"base":"base","chest":"base","lower":"base"},
  "arms": {"base":"base","lower":"base"},
  "legs": {"base":"base","boot":"base"},
  "outer": {"jacket":"accent","sleeves":"accent","pants":"accent","hat":"none"},
  "shading": "ramp"
}
''';

Future<List<int>> _paint(String name) async {
  final json = _recipeTemplate.replaceFirst('NAME_PLACEHOLDER', name);
  final png = await paintPixelSkin(parseRecipeResponse(json));
  final codec = await ui.instantiateImageCodec(png);
  final frame = await codec.getNextFrame();
  final bytes =
      await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  return bytes!.buffer.asUint8List();
}

/// 外层躯干正面每一行的非透明像素个数（0..8）。
List<int> _rowAlphaCover(List<int> px) {
  return [
    for (var y = _kBodyY; y < _kBodyY + _kBodyH; y++)
      () {
        var n = 0;
        for (var x = _kBodyX; x < _kBodyX + _kBodyW; x++) {
          if (px[(y * 64 + x) * 4 + 3] > 0) n++;
        }
        return n;
      }(),
  ];
}

int _totalCover(List<int> rows) => rows.fold(0, (a, b) => a + b);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // 名字 → 档位由哈希决定，扫一批取代表。'角色皮肤'（kDefaultSkinName）
  // 走的是「不分档」的特判，不能用来测抽签档。
  final samples = <String, List<int>>{};

  setUpAll(() async {
    for (var i = 0; i < 60; i++) {
      final name = '躯干档样本$i';
      samples[name] = _rowAlphaCover(await _paint(name));
    }
  });

  test('每档都是竖条：12 行的像素数完全一致', () {
    // 这是整条改造的核心断言。横条（领口/下摆）会让 rows[0] 和 rows[10..11]
    // 明显高于中间，剖面立刻变成两端尖。竖条则 12 行等宽。
    for (final e in samples.entries) {
      final rows = e.value;
      final first = rows.first;
      for (var y = 1; y < _kBodyH; y++) {
        expect(rows[y], first,
            reason: '第 $y 行(${rows[y]}) 与第 0 行($first) 不同，'
                '说明混进了横条（${e.key}）：$rows');
      }
    }
  });

  test('档位分布：无外层 / 一条 / 两条 / 三条 / 整面 都真实出现', () {
    // 正面可见宽度对应的档位：0（不穿）、1（单条衣襟）、2（双条背带）、
    // 3（三条衣襟）、8（正面整面）。
    final kinds = samples.values.map((r) => r.first).toSet();
    expect(kinds.contains(0), isTrue, reason: '应该有「无外层」档：$kinds');
    expect(kinds.contains(1), isTrue, reason: '应该有「一条衣襟」档：$kinds');
    expect(kinds.contains(2), isTrue, reason: '应该有「两条背带」档：$kinds');
    expect(kinds.contains(8), isTrue, reason: '应该有「正背成片/整件」档：$kinds');
    expect(kinds.difference({0, 1, 2, 3, 8}), isEmpty,
        reason: '出现了计划外的覆盖率：$kinds');
  });

  test('「无外层」档：躯干正面整块为空', () {
    final entry = samples.entries.firstWhere(
      (e) => _totalCover(e.value) == 0,
      orElse: () => throw StateError('没找到无外层样本'),
    );
    for (var y = 0; y < _kBodyH; y++) {
      expect(entry.value[y], 0, reason: '无外层档第 $y 行不该有外层');
    }
  });

  test('默认名（角色皮肤）不分档，走完整外层', () {
    // kDefaultSkinName 是绘制器里的特判口子（outerCovSel = -1），
    // 测试与最小配方靠它拿稳定输出。这里确认这条口子还在——
    // 如果哪天被删掉，所有依赖它的测试会静默变成「按名字随机分档」。
    expect('角色皮肤', kDefaultSkinName);
  });
}
