/// 内置「皮肤生成技能」。
///
/// 把稳定出皮肤的所有规则固化在一处：提示词工程 + 负面词 + 体型 + 转换模式。
/// 皮肤生成器点「生成皮肤」时自动走这套技能，用户只描述游戏内最终效果即可，
/// 不需要理解提示词怎么写、出图怎么拆成皮肤。
///
/// 稳定性来自四点：
/// 1. 提示词强制「皮肤拆件视角」（正面站姿、头/身/手/腿分明、平涂色块），
///    而不是让模型自由画一张写实立绘；
/// 2. v3 起并入网上验证过的规则：ImagineGo 的「主色上衣/裤子/鞋子 +
///    单辨识点 + 写明背面 + 500 字符内」、BLOCK 论文的「要 3D 角色预览、
///    禁止 skin texture atlas / UV layout / unwrapped sheet」；
/// 3. 出图统一走 skin_craft_service 的 figure 映射，按 UV 贴到对应部位；
/// 4. 负面词固定排除照片/透视/水印/多人/展开图等会把拆件搞乱的元素。
library;

import '../core/skin_prompt.dart';
import 'skin_craft_service.dart';
import 'skin_service.dart';

/// 一次生成的完整方案（技能产出，UI 只负责执行）。
class SkinGenPlan {
  const SkinGenPlan({
    required this.prompt,
    required this.negativePrompt,
    required this.mode,
    required this.slim,
    required this.skillName,
  });

  /// 发给图像接口的完整提示词。
  final String prompt;

  /// 负面提示词（供应商支持时传入）。
  final String negativePrompt;

  /// 出图后使用的皮肤转换模式。
  final SkinCraftMode mode;

  /// 是否按 slim（Alex）模型出图。
  final bool slim;

  /// 技能名（进度/日志里展示，让用户知道用的是内置技能）。
  final String skillName;
}

/// 内置皮肤生成技能：唯一的生成入口。
class SkinGenSkill {
  static const String name = '完整角色皮肤';
  static const String version = 'v3';
  static const String id = 'mc_skin_figure_$version';

  /// 技能说明（生成器界面展示）。
  static const String description =
      '内置技能按社区验证过的规则补全提示词：写清上衣/裤子/鞋子主色、'
      '只留一个辨识点、正背面都有设计，并要求出 3D 角色预览而非展开图；'
      '出图后按头/身/手/腿贴到 64×64 皮肤对应部位。';

  const SkinGenSkill();

  /// 根据用户输入与角色性别，产出一次完整生成方案。
  ///
  /// 这是纯函数，便于单测：不联网、不读盘、不依赖 Flutter binding。
  SkinGenPlan plan(String userInput, CharacterGender gender) {
    final slim = gender == CharacterGender.female;
    return SkinGenPlan(
      prompt: buildSkinPrompt(userInput, slim: slim),
      negativePrompt: kSkinNegativePrompt,
      mode: SkinCraftMode.figure,
      slim: slim,
      skillName: '$name $version',
    );
  }

  /// 技能标识（日志/状态里显示）。
  String get label => '$name $version';
}
