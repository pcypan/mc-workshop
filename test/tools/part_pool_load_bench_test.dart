/// 部件池加载耗时量化（回答「4MB JSON 主线程解析要不要切 isolate」）。
///
/// 用 flutter test 跑：这块代码依赖 Flutter（rootBundle），纯 dart run 编译不了。
/// 测三段：jsonDecode / 构建强类型对象 / 合计。测试环境是 JIT，比 release 的
/// AOT 慢 2~4 倍，所以判读给了保守阈值。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_part_pool.dart';

double _median(List<double> xs) {
  final s = [...xs]..sort();
  return s[s.length ~/ 2];
}

void main() {
  test('部件池 JSON 解析耗时', () {
    final f = File('assets/skin_part_pool.json');
    expect(f.existsSync(), isTrue, reason: '缺少资产文件');
    final raw = utf8.decode(f.readAsBytesSync());
    final mb = f.lengthSync() / 1024 / 1024;

    // 预热，避开 JIT 首轮抖动。
    final warmMap = jsonDecode(raw) as Map<String, dynamic>;
    SkinPartPool.fromJson(warmMap);

    const rounds = 5;
    final decodeMs = <double>[];
    final enrichMs = <double>[];
    var count = 0;
    var shellNames = <String>[];

    for (var i = 0; i < rounds; i++) {
      var t = Stopwatch()..start();
      final map = jsonDecode(raw) as Map<String, dynamic>;
      decodeMs.add(t.elapsedMicroseconds / 1000);

      t = Stopwatch()..start();
      final pool = SkinPartPool.fromJson(map);
      enrichMs.add(t.elapsedMicroseconds / 1000);

      count = pool.count;
      shellNames = ['hat', 'jacket', 'outerSleeve', 'pants']
          .where((n) => pool.shells(n).isNotEmpty)
          .toList();
    }

    final total = [
      for (var i = 0; i < rounds; i++) decodeMs[i] + enrichMs[i],
    ];
    final d = _median(decodeMs);
    final e = _median(enrichMs);
    final t = _median(total);

    // ignore: avoid_print
    print('');
    // ignore: avoid_print
    print('部件池 JSON：${mb.toStringAsFixed(2)} MB · 部件 $count 个 · 外层壳 ${shellNames.length} 套');
    // ignore: avoid_print
    print('jsonDecode 中位 ${d.toStringAsFixed(1)} ms');
    // ignore: avoid_print
    print('构建对象   中位 ${e.toStringAsFixed(1)} ms');
    // ignore: avoid_print
    print('合计       中位 ${t.toStringAsFixed(1)} ms');
    // ignore: avoid_print
    print('明细       合计 ${total.map((x) => x.toStringAsFixed(1)).join(' / ')} ms');
    // ignore: avoid_print
    print(
      t > 100
          ? '判读：主线程阻塞明显，切 isolate 值得做'
          : (t > 50
              ? '判读：有帧级卡顿（>50ms），切 isolate 收益可感但不紧急'
              : '判读：低于 50ms，切 isolate 收益接近无感'),
    );
    // ignore: avoid_print
    print('（JIT 口径，release AOT 通常快 2~4 倍）');

    expect(count, greaterThan(0));
  });
}
