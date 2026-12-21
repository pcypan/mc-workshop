// 模型输出解析的坏情况覆盖：围栏、闲话、单对象、一条坏其余好、全坏。
//
// 跑法：flutter test --no-pub tools\direct_spec_writer_test.dart
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/direct_spec_writer.dart';

const _good =
    '{"base":"#DCE2EC","light":"#F4F7FB","dark":"#A6AFC0","eye":"#3A4A6B","trim":"#D8B24A"}';

void main() {
  test('裸数组', () {
    final out = parseSpecs('[$_good,$_good]', fallbackName: '测试角色');
    expect(out.length, 2);
    expect(out.first.name, '测试角色');
  });

  test('```json 围栏 + 前后闲话', () {
    const raw = '好的，这是三个方案：\n```json\n'
        '[{"name":"A","base":"#DCE2EC","light":"#F4F7FB","dark":"#A6AFC0",'
        '"eye":"#3A4A6B","trim":"#D8B24A"}]\n```\n希望满意。';
    final out = parseSpecs(raw, fallbackName: 'X');
    expect(out.length, 1);
    expect(out.first.name, 'A');
  });

  test('只给了单个对象也能用', () {
    final out = parseSpecs(_good, fallbackName: '单张');
    expect(out.length, 1);
    expect(out.first.name, '单张');
  });

  test('一条坏的不拖垮整批', () {
    const bad = '{"base":"红","light":"#F4F7FB","dark":"#A6AFC0",'
        '"eye":"#3A4A6B","trim":"#D8B24A"}';
    final out = parseSpecs('[$bad,$_good]', fallbackName: 'Y');
    expect(out.length, 1);
  });

  test('全坏 / 无 JSON / 空都抛', () {
    expect(() => parseSpecs('我觉得这个角色应该很帅', fallbackName: 'Y'),
        throwsA(isA<DirectSpecException>()));
    expect(() => parseSpecs('[]', fallbackName: 'Y'),
        throwsA(isA<DirectSpecException>()));
    expect(() => parseSpecs('{"base":"红"}', fallbackName: 'Y'),
        throwsA(isA<DirectSpecException>()));
  });
}
