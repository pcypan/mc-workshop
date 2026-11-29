// 皮肤生成提示词模板：非空输入拼接、空输入回退、图生图提示词。
import 'package:mc_localizer_flutter/core/skin_prompt.dart';
import 'package:test/test.dart';

void main() {
  test('文生图：用户输入 + 质量后缀', () {
    final p = buildSkinPrompt('a knight in red armor');
    expect(p, startsWith('a knight in red armor'));
    expect(p, contains('front view'));
    expect(p, contains('no text'));
    expect(p, contains('no watermark'));
  });

  test('空输入回退到通用角色模板', () {
    final p = buildSkinPrompt('  ');
    expect(p, contains('Minecraft-style character'));
    expect(p, contains('front view'));
  });

  test('图生图：保留主体 + 皮肤风格要求', () {
    final p = buildSkinEditPrompt('make it blue');
    expect(p, contains('make it blue'));
    expect(p, contains('keep the main subject'));
    expect(p, contains('pixel art game skin'));
    expect(p, contains('no watermark'));
  });

  test('图生图空输入回退', () {
    final p = buildSkinEditPrompt('');
    expect(p, contains('turn this person into'));
  });

  test('负面提示词含关键排除项', () {
    expect(kSkinNegativePrompt, contains('watermark'));
    expect(kSkinNegativePrompt, contains('multiple people'));
    expect(kSkinNegativePrompt, contains('blurry'));
  });
}
