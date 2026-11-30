/// 内置「皮肤生成技能」v6 —— 把今天调研沉淀的 Minecraft 皮肤制作方法固化为一套可执行规则。
///
/// ## 一、生成链路（主流程）
/// 1. 扩写：短输入 → 文本模型扩写成 60–120 词的英文外观描述（canonical 角色跳过）。
/// 2. 配方：扩写文本 → 文本模型输出「调色板 + 各部位零件开关」的结构化 JSON。
/// 3. 绘制：本地按 Minecraft UV 坐标逐像素填色，64×64 皮肤 + 独立 64×32 披风，
///    硬边色块、配色统一、背面镜像对称。全程离线，不依赖生图模型。
/// 4. 降级：配方接口不可用 → 退回文生图 + figure 拆件流程，不让用户卡住。
///
/// ## 二、皮肤生效链路（启动侧）
/// - 离线皮肤必须传 `user_type=mojang`，authlib-injector 才会改写为 msa 触发
///   客户端请求纹理；传 legacy 走离线会话、根本不读皮肤。
/// - Yggdrasil 纹理协议：profile/hasJoined/textures 签名属性，SKIN.url / CAPE.url，
///   `metadata.model` 只能用 default / slim；公钥为 PEM 格式。
/// - authlib-injector jar 内置并同盘落盘，-javaagent 不含内嵌双引号。
/// - 整合包自带 CustomSkinLoader 会劫持皮肤：检测 gameDir 下的
///   CustomSkinLoader.json，把当前皮肤写入 LocalSkin/skins|capes/{USERNAME}.png
///   并设为优先加载，解决「游戏里一直是默认 Steve」。
///
/// ## 三、提示词工程规则（今天踩过的坑）
/// - 配色只从用户描述取；知名角色仅当用户点名才用标准配色，绝不写死角色 hex。
/// - 单色角色用主色的同色系提亮/压暗做层次，不硬塞红/黄/紫。
/// - 配件按描述取舍：不臆造、不遗漏；用户写了披风就必须启用 cape.enabled。
/// - 背面必须设计：用户描述的背部细节要落到外层/披风，不能只顾正面。
/// - 内层明暗用主色衍生色；强调色只用于用户点名的点缀。
///
/// ## 四、模型与 API
/// - 扩写/生图模型下拉按供应商隔离，价格升序，性价比首选打 ⭐。
/// - 皮肤 API 留空时继承翻译 API 的 Key/地址，模型各自独立。
///
/// 本类是以上规则的唯一展示入口：[description] 为界面短说明，[methodology]
/// 为可在界面展开的完整方法论，[plan] 为兜底图像流程的执行方案。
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

/// 方法论的一个板块（界面可展开阅读）。
class SkinGenMethodSection {
  const SkinGenMethodSection(this.title, this.points);

  final String title;
  final List<String> points;
}

/// 生成管线的阶段（供进度展示，也让「做了什么」对仗方法论）。
enum SkinGenPhase {
  expand('扩写角色描述'),
  recipe('生成皮肤配方'),
  paint('按 UV 逐像素绘制'),
  fallback('降级图像模型');

  const SkinGenPhase(this.label);

  final String label;
}

/// 内置皮肤生成技能：唯一的方法论展示入口。
class SkinGenSkill {
  static const String name = '完整角色皮肤';
  static const String version = 'v6';
  static const String id = 'mc_skin_figure_$version';

  /// 技能说明（生成器界面展示的短说明）。
  static const String description =
      'v6 内置技能：短描述先扩写成英文外观，再由文本模型输出「调色板 + 零件」JSON 配方，'
      '本地按 Minecraft UV 坐标逐像素画出 64×64 皮肤与独立披风（硬边、配色统一、背面镜像）。'
      '配色只认用户描述、披风按描述启用；配方不可用时才降级到图像模型。';

  /// 完整方法论（界面可展开查看，今天调研成果的汇总）。
  static const List<SkinGenMethodSection> methodology = [
    SkinGenMethodSection('生成链路', [
      '短描述 → 文本模型扩写成 60–120 词英文外观（知名角色跳过扩写）',
      '扩写文本 → 文本模型输出「调色板 + 各部位零件」JSON 配方',
      '本地按 UV 坐标逐像素绘制 64×64 皮肤，披风独立 64×32 贴图',
      '配方接口不可用时才降级到图像模型出图，不让用户卡住',
    ]),
    SkinGenMethodSection('皮肤生效', [
      '离线皮肤传 user_type=mojang，authlib-injector 才会触发纹理请求',
      'Yggdrasil 签名纹理：SKIN.url / CAPE.url，model 用 default / slim',
      'authlib jar 内置同盘落盘；-javaagent 不含内嵌引号',
      '检测 CustomSkinLoader，把皮肤同步到 LocalSkin 并设为优先加载',
    ]),
    SkinGenMethodSection('设计规则', [
      '配色只从用户描述取；点名角色才用标准配色，不写死角色 hex',
      '单色角色用主色同色系提亮/压暗做层次，不硬塞红/黄/紫',
      '配件按描述取舍，不臆造也不遗漏；写了披风就必须启用',
      '背面同样要设计，背部细节落到外层或披风',
    ]),
    SkinGenMethodSection('模型与 API', [
      '扩写/生图模型按供应商隔离，价格升序，性价比首选打 ⭐',
      '皮肤 API 留空自动继承翻译 API 的 Key/地址，模型各自独立',
    ]),
  ];

  /// 管线阶段顺序（进度展示与日志复用）。
  static const List<SkinGenPhase> phases = [
    SkinGenPhase.expand,
    SkinGenPhase.recipe,
    SkinGenPhase.paint,
  ];

  const SkinGenSkill();

  /// 根据用户输入与角色性别，产出一次完整生成方案（兜底图像流程用）。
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
