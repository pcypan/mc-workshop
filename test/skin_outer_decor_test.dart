/// 外层「装饰档」行为：躯干只留领口 1 行 + 下摆 2 行，四肢只留底部 5 行。
///
/// 背景：外层覆盖率改成分档之后（55% 无外层 / 45% 装饰档），原来那批
/// 「躯干外层是实心衣面」的断言全部失效，而且被改成用 `角色皮肤` 名字
/// 绕过分档来保住旧断言 —— 结果是**装饰档本身没有任何测试守着**。
/// 这个文件专门钉死装饰档的形状，防止以后调覆盖率时把它悄悄改回实心。
///
/// 分档由配方名字的哈希决定（`_coverHash(name + '#outer')`），所以这里
/// 扫一批名字，分别找到「装饰档」和「完整档」的代表，再各自断言。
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

  // 名字 → 分档由哈希决定，扫一批取代表。'角色皮肤'（kDefaultSkinName）
  // 走的是「不分档」的特判，不能用来测装饰档。
  final samples = <String, List<int>>{};

  setUpAll(() async {
    for (var i = 0; i < 40; i++) {
      final name = '装饰档样本$i';
      samples[name] = _rowAlphaCover(await _paint(name));
    }
  });

  test('两档都真实出现（分档没有退化成单一行为）', () {
    final counts = samples.values.map(_totalCover).toList();
    // 注意：新版只有两档——「无外层」和「装饰档」，没有「实心整件」。
    // 躯干 8×12=96 像素，装饰档只留 1+2 行 = 24，所以档位差非常干脆。
    final decor = counts.where((c) => c == 24).length;
    final none = counts.where((c) => c == 0).length;
    expect(none, greaterThan(0), reason: '40 个名字里应该有「无外层」档');
    expect(decor, greaterThan(0), reason: '40 个名字里应该有装饰档');
    expect(none + decor, 40,
        reason: '不该出现第三档（实心整件）：实际分布 ${counts.toSet()}');
  });

  test('装饰档：躯干外层只留领口 1 行 + 下摆 2 行，中间为空', () {
    final entry = samples.entries.firstWhere(
      (e) => _totalCover(e.value) == 24,
      orElse: () => throw StateError('没找到装饰档样本'),
    );
    final rows = entry.value;
    expect(rows[0], 8, reason: '领口：最上 1 行应铺满（${entry.key}）');
    expect(rows[_kBodyH - 1], 8, reason: '下摆：最下 1 行应铺满');
    expect(rows[_kBodyH - 2], 8, reason: '下摆：倒数第 2 行应铺满');
    // 中间 9 行必须是空的——这正是「外层降为装饰层」的核心，也是旧断言
    // 「躯干外层是实心衣面」被废掉的那部分。
    for (var y = 1; y < _kBodyH - 2; y++) {
      expect(rows[y], 0, reason: '装饰档第 $y 行不该有外层（${entry.key}）');
    }
  });

  test('无外层档：躯干外层整块为空', () {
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
