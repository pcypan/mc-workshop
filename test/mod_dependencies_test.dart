/// 模组依赖解析纯函数回归：Modrinth dependencies 数组解析。
/// 不依赖网络，验证 required/optional/incompatible 类型与去重。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/mod_dependencies.dart';

void main() {
  group('parseModrinthDependencies', () {
    test('空/非数组输入返回空', () {
      expect(parseModrinthDependencies(null), isEmpty);
      expect(parseModrinthDependencies('nope'), isEmpty);
      expect(parseModrinthDependencies(const []), isEmpty);
    });

    test('解析 required/optional/incompatible 并保留类型', () {
      final raw = [
        {'project_id': 'aaa', 'dependency_type': 'required'},
        {'project_id': 'bbb', 'dependency_type': 'optional'},
        {'project_id': 'ccc', 'dependency_type': 'incompatible'},
      ];
      final r = parseModrinthDependencies(raw);
      expect(r.length, 3);
      expect(r[0], ('aaa', 'required'));
      expect(r[1], ('bbb', 'optional'));
      expect(r[2], ('ccc', 'incompatible'));
    });

    test('同 id 去重保留首次，空 id 过滤', () {
      final raw = [
        {'project_id': 'jei', 'dependency_type': 'required'},
        {'project_id': 'jei', 'dependency_type': 'optional'},
        {'project_id': '', 'dependency_type': 'required'},
        {'dependency_type': 'required'},
      ];
      final r = parseModrinthDependencies(raw);
      expect(r.length, 1);
      expect(r.single, ('jei', 'required'));
    });

    test('缺省类型视为 required', () {
      final r = parseModrinthDependencies([
        {'project_id': 'x'},
      ]);
      expect(r.single, ('x', 'required'));
    });
  });

  test('ModDependency 类型标签与标记正确', () {
    const required = ModDependency(
        id: 'a', title: 'A', type: 'required', platform: 'modrinth');
    const optional = ModDependency(
        id: 'b', title: 'B', type: 'optional', platform: 'modrinth');
    const conflict = ModDependency(
        id: 'c', title: 'C', type: 'incompatible', platform: 'modrinth');
    expect(required.isRequired, isTrue);
    expect(required.typeLabel, '必需前置');
    expect(optional.isRequired, isFalse);
    expect(optional.typeLabel, '可选');
    expect(conflict.isIncompatible, isTrue);
    expect(conflict.typeLabel, '冲突');
  });

  test('ModDependencyResult.required 只筛必需项', () {
    const r = ModDependencyResult(items: [
      ModDependency(id: 'a', title: 'A', type: 'required', platform: 'modrinth'),
      ModDependency(id: 'b', title: 'B', type: 'optional', platform: 'modrinth'),
    ]);
    expect(r.required.length, 1);
    expect(r.required.single.id, 'a');
  });
}
