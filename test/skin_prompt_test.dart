// 皮肤生成提示词模板：非空输入拼接、空输入回退、图生图提示词。
import 'package:mc_localizer_flutter/core/skin_prompt.dart';
import 'package:test/test.dart';

void main() {
  test('文生图：游戏内效果描述 + 皮肤拆件要求', () {
    final p = buildSkinPrompt('a knight in red armor');
    expect(p, startsWith('final in-game look: a knight in red armor'));
    expect(p, contains('front view'));
    expect(p, contains('body part clearly separated'));
    expect(p, contains('front and back'));
    expect(p, contains('no text'));
    expect(p, contains('no watermark'));
  });

  test('v4 像素风：硬边色块/无渐变，3D 只指方块人物模型，禁展开图', () {
    final p = buildSkinPrompt('a forest ranger');
    expect(p, contains('top, trousers and shoes in distinct main colors'));
    expect(p, contains('include every accessory the user described'));
    expect(p, isNot(contains('one simple accent only')));
    expect(p, contains('keep the face visible'));
    expect(p, contains('Minecraft pixel art character sprite'));
    expect(p, contains('flat solid colors only, hard crisp pixel edges'));
    expect(p, contains('no gradients'));
    expect(p, contains('3D blocky Minecraft player model'));
    expect(p, isNot(contains('3D rendered character preview')));
    expect(p, contains('NO skin texture atlas'));
    expect(p, contains('NO UV layout'));
  });

  test('超长用户输入按词边界截断到上限内', () {
    final long = "${'x' * kSkinPromptMaxChars}TAILMARK_beyond_limit";
    final p = buildSkinPrompt(long);
    // 超出上限的尾部被裁掉，前面的主描述与固定后缀都在。
    expect(p, isNot(contains('TAILMARK')));
    expect(p, contains('x' * 100));
    expect(p, contains(kSkinPromptSuffix));
    expect(kSkinPromptMaxChars, 1200);
  });

  test('v6：扩写结果（600+ 字符）不被截断，配件与背面描述完整保留', () {
    final expanded = '${'a' * 600} flowing crimson cape with gold trim. '
        'Back of the armor bears a red sun emblem.';
    final p = buildSkinPrompt(expanded);
    expect(p, contains('flowing crimson cape with gold trim'));
    expect(p, contains('red sun emblem'));
  });

  test('空输入回退到通用角色模板', () {
    final p = buildSkinPrompt('  ');
    expect(p, contains('Minecraft-style character'));
    expect(p, contains('front view'));
  });

  test('性别描述：男 classic / 女 slim 体型进入提示词', () {
    final male = buildSkinPrompt('a knight', slim: false);
    final female = buildSkinPrompt('a knight', slim: true);
    expect(male, contains('male character'));
    expect(male, contains('classic body proportions'));
    expect(female, contains('female character'));
    expect(female, contains('slim body proportions'));
    expect(female, isNot(contains(kSkinPromptBodyMale)));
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
    expect(kSkinNegativePrompt, contains('gradient'));
    expect(kSkinNegativePrompt, contains('3D render'));
    expect(kSkinNegativePrompt, contains('antialiasing'));
    expect(kSkinNegativePrompt, contains('UV layout'));
  });
}
