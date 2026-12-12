/// 内置皮肤生成技能：方法论文案与阶段顺序。
///
/// 早期这里还测过 `plan()`（图像兜底流程的执行方案）。那条链路随
/// 「图片制作」入口一起下线了——现在由 AI 配方 → 本地 UV 绘制负责出图，
/// 技能类只保留对外的说明文案与阶段枚举。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/skin_gen_skill.dart';

void main() {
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
