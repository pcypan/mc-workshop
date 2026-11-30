/// 内置「皮肤生成技能」。
///
/// 把稳定出皮肤的所有规则固化在一处：提示词工程 + 负面词 + 体型 + 转换模式。
/// 皮肤生成器点「生成皮肤」时自动走这套技能，用户只描述游戏内最终效果即可，
/// 不需要理解提示词怎么写、出图怎么拆成皮肤。
///
/// 稳定性来自四点：
/// 1. 提示词强制「像素 sprite 视角」（正面站姿、头/身/手/腿分明、硬边色块），
///    而不是让模型自由画一张写实立绘；
/// 2. v4 起修正：v3 的「3D 渲染预览」会出渐变写实图，拆到 UV 上糊成一团；
///    改为 Minecraft 像素风 + 禁渐变/光影/抗锯齿，并保留「为 3D 方块人物
///    模型设计贴图」的语义；早期并入 ImagineGo 的主色/单辨识点/背面规则、
///    BLOCK 论文的禁展开图规则；
/// 3. 出图统一走 skin_craft_service 的 figure 映射，拆件前先降采样硬边像素化，
///    再按 UV 贴到对应部位；
/// 4. 负面词固定排除照片/3D 渲染/渐变光影/水印/多人/展开图等捣乱元素。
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
  static const String version = 'v5';
  static const String id = 'mc_skin_figure_$version';

  /// 技能说明（生成器界面展示）。
  static const String description =
      '内置技能复刻豆包手绘流程：文本模型先输出「调色板 + 各部位零件」JSON 配方，'
      '本地按 Minecraft UV 坐标逐像素画出 64×64 皮肤（硬边色块、配色统一、'
      '背面镜像对称），不经过生图模型，彻底避免概念图拆件糊成一团；'
      '配方接口不可用时自动降级回图像模型出图。';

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
