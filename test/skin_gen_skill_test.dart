/// 内置皮肤生成技能：产出固定规则、性别影响体型、转换模式固定为 figure。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/skin_craft_service.dart';
import 'package:mc_localizer_flutter/launcher/skin_gen_skill.dart';
import 'package:mc_localizer_flutter/launcher/skin_service.dart';

void main() {
  const skill = SkinGenSkill();

  test('技能产出固定：拆件提示词 + 负面词 + figure 映射', () {
    final plan = skill.plan('blue armored knight', CharacterGender.male);
    expect(plan.prompt, contains('final in-game look: blue armored knight'));
    expect(plan.prompt, contains('each body part clearly separated'));
    expect(plan.negativePrompt, contains('watermark'));
    expect(plan.negativePrompt, contains('realistic photo'));
    expect(plan.negativePrompt, contains('skin texture atlas'));
    expect(plan.negativePrompt, contains('UV layout'));
    expect(plan.prompt, contains('Minecraft pixel art character sprite'));
    expect(plan.prompt, contains('no gradients'));
    expect(plan.mode, SkinCraftMode.figure);
    expect(plan.slim, isFalse);
    expect(plan.skillName, contains(SkinGenSkill.name));
    expect(plan.skillName, contains(SkinGenSkill.version));
  });

  test('女性角色走 slim 体型，男性走 classic', () {
    final male = skill.plan('a knight', CharacterGender.male);
    final female = skill.plan('a knight', CharacterGender.female);
    expect(male.slim, isFalse);
    expect(male.prompt, contains('classic body proportions'));
    expect(female.slim, isTrue);
    expect(female.prompt, contains('slim body proportions'));
  });

  test('空输入也能产出完整方案（回退模板）', () {
    final plan = skill.plan('  ', CharacterGender.male);
    expect(plan.prompt, contains('Minecraft-style character'));
    expect(plan.prompt, contains('front view'));
    expect(plan.mode, SkinCraftMode.figure);
  });

  test('v6 技能标识与四块方法论汇总', () {
    expect(SkinGenSkill.version, 'v6');
    expect(SkinGenSkill.id, 'mc_skin_figure_v6');
    expect(SkinGenSkill.description, contains('v6'));
    expect(SkinGenSkill.description, contains('披风按描述启用'));
    expect(SkinGenSkill.methodology.map((s) => s.title).toList(), [
      '生成链路',
      '皮肤生效',
      '设计规则',
      '模型与 API',
    ]);
    final allPoints = SkinGenSkill.methodology
        .expand((s) => s.points)
        .join('\n');
    expect(allPoints, contains('user_type=mojang'));
    expect(allPoints, contains('CustomSkinLoader'));
    expect(allPoints, contains('披风'));
    expect(allPoints, contains('按供应商隔离'));
    expect(SkinGenSkill.phases.map((p) => p.label).toList(), [
      '扩写角色描述',
      '生成皮肤配方',
      '按 UV 逐像素绘制',
    ]);
  });
}
