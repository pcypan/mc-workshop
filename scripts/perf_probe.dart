// ignore_for_file: avoid_print, avoid_relative_lib_imports
// 性能探针：量化卡顿嫌疑路径，并断言批量场景不重复构建模糊索引。
// 运行：cd E:/mc_localizer_flutter && dart run scripts/perf_probe.dart
//
// RED 判据（修复前必然失败）：同一词库第二次 applyGlossaryFuzzy 耗时
// 显著低于首次（< 首次 × 0.6）。索引构建实测 ~190ms，纯扫描约 ~50ms；
// 若每 jar 都重建索引，两次耗时相当 → 失败；缓存命中则第二次骤降 → 通过。
import '../lib/core/glossary.dart';

void _line(String label, Duration d, {String extra = ''}) {
  print('${label.padRight(48)} ${d.inMilliseconds.toString().padLeft(5)} ms  $extra');
}

/// 合成 10 万条量级的词库，逼近真实索引构建成本（避免 import 4.3MB 常量）。
final Map<String, String> builtinProbeTerms = <String, String>{
  for (var i = 0; i < 100000; i++) 'Probe Term $i': '探针词条 $i',
};

void main() {
  print('=== 1. 内置词库冷/热加载 ===');
  var sw = Stopwatch()..start();
  final empty = getEffectiveGlossary({});
  sw.stop();
  _line('首次访问 getEffectiveGlossary({}) [含10万条构建]', sw.elapsed,
      extra: 'len=${empty.length}');

  sw = Stopwatch()..start();
  final again = getEffectiveGlossary({});
  sw.stop();
  _line('再次访问（应命中缓存）', sw.elapsed, extra: 'same=${identical(empty, again)}');

  print('');
  print('=== 2. 有用户词库时每次合并复制 ===');
  sw = Stopwatch()..start();
  for (var i = 0; i < 20; i++) {
    getEffectiveGlossary({'__probe$i': '探针'}, ignore: {'__skip$i'});
  }
  sw.stop();
  _line('20 次 getEffectiveGlossary(带用户词)', sw.elapsed,
      extra: '单次≈${(sw.elapsedMicroseconds / 20 / 1000).toStringAsFixed(1)}ms');

  print('');
  print('=== 3. 模糊替换索引是否复用（隔离索引构建成本） ===');
  // 每次用「全新词库实例」强制走首次构建路径 vs「同一实例」走缓存路径。
  Map<String, String> freshGlossary() => {
    for (final e in builtinProbeTerms.entries) e.key: e.value,
  };
  final flatA = <String, String>{
    for (var i = 0; i < 300; i++)
      'a.key.$i': 'Blast Furnace smelting Iron Ingot with Redstone Dust $i',
  };
  final flatB = <String, String>{
    for (var i = 0; i < 300; i++)
      'b.key.$i': 'Blast Furnace smelting Iron Ingot with Redstone Dust $i',
  };
  final g1 = freshGlossary();
  sw = Stopwatch()..start();
  applyGlossaryFuzzy(flatA, g1);
  sw.stop();
  final firstMs = sw.elapsedMicroseconds / 1000;
  _line('首次（含索引构建）', sw.elapsed);

  sw = Stopwatch()..start();
  applyGlossaryFuzzy(flatB, g1); // 同一实例 → 应命中缓存
  sw.stop();
  final secondMs = sw.elapsedMicroseconds / 1000;
  _line('再次（同一词库实例，应命中缓存）', sw.elapsed);

  final ok = secondMs < firstMs * 0.6;
  print('  断言 再次 < 首次×0.6 ($secondMs < ${(firstMs * 0.6).toStringAsFixed(0)}) '
      ': ${ok ? "PASS ✅（索引已复用）" : "FAIL ❌（索引重复构建）"}');

  // 参考：20 个 jar 的真实批量总耗时（含模糊扫描本身，非断言项）
  sw = Stopwatch()..start();
  for (var j = 0; j < 20; j++) {
    applyGlossaryFuzzy(flatA, g1);
  }
  sw.stop();
  _line('[参考] 20 个 jar 批量（缓存后）', sw.elapsed);

  print('');
  print('=== 4. 日志字符串前置拼接（_logMsg 每次 setState 都做一次） ===');
  for (final n in [500, 2000, 5000]) {
    var log = '';
    sw = Stopwatch()..start();
    for (var i = 0; i < n; i++) {
      log = '[12:34:56] 第 $i 条日志记录\n$log';
    }
    sw.stop();
    _line('累积 $n 行总耗时', sw.elapsed, extra: '末次单行≈${log.length}字符');
  }

  print('');
  print('=== 结论 ===');
  print(ok
      ? '批量预填无重复索引构建，主线程不会被连续冻结。'
      : '批量预填每 jar 都重建 10 万条索引 → 主线程连续冻结 → Windows 报"未响应"。');
}
