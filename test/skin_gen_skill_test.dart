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

  test('v9.1 技能标识与十块方法论汇总', () {
    expect(SkinGenSkill.version, 'v9.1');
    expect(SkinGenSkill.id, 'mc_skin_figure_v9.1');
    expect(SkinGenSkill.description, contains('v9.1'));
    expect(SkinGenSkill.description, contains('披风按描述双向判定'));
    expect(SkinGenSkill.methodology.map((s) => s.title).toList(), [
      '生成链路',
      '皮肤生效',
      '设计规则',
      '调色板蓝图',
      '轮廓与层次',
      '接缝清单',
      '面部与纹样',
      '生成自检',
      '模型选择',
      '增量修改',
    ]);
    final allPoints = SkinGenSkill.methodology
        .expand((s) => s.points)
        .join('\n');
    expect(allPoints, contains('user_type=mojang'));
    expect(allPoints, contains('CustomSkinLoader'));
    expect(allPoints, contains('披风'));
    expect(allPoints, contains('outside'));
    expect(allPoints, contains('inside'));
    expect(allPoints, contains('按供应商隔离'));
    // 新增板块：标题含自检 / 模型选择 / 增量修改，正文含弱模型与逐项核对。
    final allTitles =
        SkinGenSkill.methodology.map((s) => s.title).join(' ');
    expect(allTitles, contains('自检'));
    expect(allTitles, contains('模型选择'));
    expect(allTitles, contains('增量修改'));
    expect(allPoints, contains('弱模型'));
    expect(allPoints, contains('缩到 32×32'));
    // v7 表达力：嘴型 5 种、纹样 7 种、调色板可自定义材质色名。
    expect(allPoints, contains('嘴型分平直'));
    expect(allPoints, contains('格纹'));
    expect(allPoints, contains('正背镜像'));
    expect(allPoints, contains('材质色名'));
    // 纹样是可选开关而非「区分角色」的手段，方法论与说明都不能再强推。
    expect(allPoints, contains('纹样默认 none'));
    expect(allPoints, contains('不能拿来代替轮廓和层次'));
    expect(allPoints, isNot(contains('纹样用来区分同色系角色')));
    expect(SkinGenSkill.description, contains('只有点名花纹才叠'));
    // v8 社区规则：轮廓 / 明度阶梯 / 接缝填充都要出现在方法论里。
    expect(allPoints, contains('轮廓优先'));
    expect(allPoints, contains('四阶明度'));
    expect(allPoints, contains('八项接缝至少填六项'));
    expect(allPoints, contains('远景自检'));
    // v9 三项可执行清单：调色板蓝图 / 接缝清单 / 输出前七项自检。
    expect(allPoints, contains('至少 10 个色键'));
    expect(allPoints, contains('skinShade'));
    expect(allPoints, contains('jaw=skinShade'));
    expect(allPoints, contains('八项接缝至少填六项'));
    expect(allPoints, contains('输出前八项自检'));
    expect(allPoints, contains('披风双向判定'));
    expect(allPoints, contains('未点名花纹→本地兜底清空图案'));
    expect(SkinGenSkill.description, contains('点名奥特曼'));
    expect(SkinGenSkill.phases.map((p) => p.label).toList(), [
      '扩写角色描述',
      '生成皮肤配方',
      '按 UV 逐像素绘制',
    ]);
  });
}
