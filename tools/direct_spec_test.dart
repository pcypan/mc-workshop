// Dart spec 编译器 ↔ Python spec_to_ops 的结构对拍。
//
// 跑法：python tools\dump_specs.py; flutter test --no-pub tools\direct_spec_test.dart
//
// 比 IR 结构而不是像素：IR 相等 + 执行器已逐字节对拍 ⇒ 像素必然相等，
// 而且失败时能直接指到"第几条 op 的哪个字段"，比对一个像素好查得多。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/direct_skin_spec.dart';

/// 递归找不同。路径写成 `ops[12].color.shade[1]` 这种，能直接定位。
void diff(dynamic a, dynamic b, String path, List<String> out) {
  if (out.length > 12) return;
  if (a is Map && b is Map) {
    for (final k in {...a.keys, ...b.keys}) {
      if (!a.containsKey(k)) {
        out.add('$path.$k 只在 Python 侧');
      } else if (!b.containsKey(k)) {
        out.add('$path.$k 只在 Dart 侧');
      } else {
        diff(a[k], b[k], '$path.$k', out);
      }
    }
    return;
  }
  if (a is List && b is List) {
    if (a.length != b.length) {
      out.add('$path 长度 ${a.length} vs ${b.length}');
    }
    for (var i = 0; i < a.length && i < b.length; i++) {
      diff(a[i], b[i], '$path[$i]', out);
    }
    return;
  }
  if (a is num && b is num) {
    // 1 和 1.0 在执行器眼里一样，不算差异；值不同才报。
    if (a != b) out.add('$path $a vs $b');
    return;
  }
  if (a != b) out.add('$path $a vs $b');
}

void main() {
  test('Dart spec 编译器编出的 IR 与 Python 完全一致', () {
    final dir = Directory('build/specs');
    expect(dir.existsSync(), isTrue,
        reason: r'先跑 python tools\dump_specs.py');

    final specs = dir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.endsWith('.spec.json'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    expect(specs, isNotEmpty);

    final problems = <String>[];
    for (final f in specs) {
      final stem = f.path.substring(0, f.path.length - '.spec.json'.length);
      final raw = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      final spec = DirectSpec.fromJson(raw);
      final name = f.uri.pathSegments.last;

      final py = jsonDecode(File('$stem.ir.json').readAsStringSync());
      final mine = spec.toIrSkin();
      final d = <String>[];
      diff(py, mine, 'skin', d);
      if (d.isNotEmpty) problems.add('$name\n  ${d.join('\n  ')}');

      final capePy = File('${stem}_cape.ir.json');
      if (capePy.existsSync()) {
        final c = <String>[];
        diff(jsonDecode(capePy.readAsStringSync()), spec.toIrCape(), 'cape', c);
        if (c.isNotEmpty) problems.add('$name 披风\n  ${c.join('\n  ')}');
      }
      // ignore: avoid_print
      print('OK $name  ${(mine['ops'] as List).length} ops');
    }
    expect(problems, isEmpty, reason: problems.join('\n'));
  });

  test('缺字段 / 非法枚举值直接抛错，不静默退化', () {
    final base = {
      'base': '#AABBCC',
      'light': '#CCDDEE',
      'dark': '#8899AA',
      'eye': '#F5D547',
      'trim': '#C0261F',
    };
    // 缺必填
    expect(() => DirectSpec.fromJson({...base}..remove('trim')),
        throwsArgumentError);
    // 颜色格式不对
    expect(() => DirectSpec.fromJson({...base, 'base': 'red'}),
        throwsArgumentError);
    // 枚举写错
    expect(() => DirectSpec.fromJson({...base, 'headgear': 'hat'}),
        throwsArgumentError);
    expect(() => DirectSpec.fromJson({...base, 'torso': 'armor'}),
        throwsArgumentError);
    // 默认值：不写就是人形 / 无头饰 / 甲片 / 无披风
    final s = DirectSpec.fromJson(base);
    expect(s.head, 'general');
    expect(s.headgear, 'none');
    expect(s.torso, 'plate');
    expect(s.cape, isNull);
    expect(s.vars['face'], s.vars['light']); // face 缺省取 light
    expect(s.vars['plate'], s.vars['base']); // plate 缺省取 base
    expect(() => s.toIrCape(), throwsStateError); // 没披风不许编披风
  });
}
