/// 内置「皮肤生成技能」v9 —— 把社区高分皮肤的制作方法固化为一套可执行规则。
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
/// ## 三之二、社区高分皮肤的四条铁律（v8 立，v9 做成可执行清单）
/// 拆过 Skinseed / MinecraftSkin 社区的高赞作品，也对照了 texel-mcp 的像素指南，
/// 再回头看自己出的图：光秃秃的根因不是细节不够，而是「大形 + 层次」没做对。
/// 1. 轮廓优先：别人在远处先看到的是剪影。头发要包到头顶 / 后脑 / 两侧，
///    帽子、兜帽、长发、耳朵、背包靠外层撑出体积；脸只是头部的一部分。
/// 2. 三到四阶色：高光 / 主色 / 阴影 / 深影，光从上方来。头最亮，躯干稍暗，
///    四肢再暗一档，靴子最深；相邻部位靠明度差分开，不是靠换色相。
/// 3. 配饰填实：领口、腰带、袖口、靴筒、肩甲、胸口徽记这些「接缝」字段
///    决定皮肤像不像成品。全 none 就只剩一块色板，这是最容易犯的错。
/// 4. 脸按行画：8×8 的脸每行有固定语义（发 / 额头 / 眉 / 眼 / 颊鼻 / 嘴 / 下巴），
///    眉和嘴必须画，但不用黑线勾脸，用主色的深色做对比。
/// 纹样默认全关，只有用户点名花纹才用；它排在上述四条之后，不是主力。
///
/// v9 把上面四条从「原则」翻译成模型能直接照做的三张清单：
/// - 调色板蓝图：先写 10–14 个角色色键（base/dark/light/accent/accent2/eye/
///   glow/trim/skin + skinShade/hair/材质色），字段一律引用色名，不重复写 hex。
/// - 接缝清单：body.chest/side/inner/emblem、arms.shoulder/wrist、legs.belt/
///   boot、outer.cuffs 八项至少填六项；脸部接线 jaw=skinShade、brow=hair、
///   mouth=trim、面具用 visor。
/// - 输出前自检：衣服底色 / 灰度四阶 / 六项接缝 / 头发外层 / 眉嘴 / 无纹样 /
///   色键存在，七项全过才输出 JSON。实测这版出的图层次和完成度最稳。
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
  static const String version = 'v9.1';
  static const String id = 'mc_skin_figure_$version';

  /// 技能说明（生成器界面展示的短说明）。
  static const String description =
      'v9.1 内置技能：短描述先扩写成英文外观，再由文本模型输出「调色板 + 零件」JSON 配方，'
      '本地按 Minecraft UV 坐标逐像素画出 64×64 皮肤与独立披风。'
      '把社区四条铁律做成三张可执行清单：先写 10–14 个角色色键的调色板蓝图，'
      '再按八项接缝清单至少填六项，脸部按 jaw=肤色暗一档 / 眉=发色 / 嘴=深色接线，'
      '输出前过八项自检。轮廓靠外层头发 / 帽子撑起，头 / 身 / 四肢 / 靴四阶明度；'
      '夹克 / 袖子 / 裤腿外层也带侧片与下摆明暗。'
      '纹样默认关闭，只有点名花纹才叠，未点名由本地兜底清空；披风按描述双向判定——明说不要强制关、'
      '袍 / 披风类强制开，不再凭角色原型脑补。点名奥特曼等角色直出标准造型，'
      '弱模型走精简配方。生成后可换一批、微调配色、回溯历史，均不重复扣费。';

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
      '配件按描述取舍，不臆造也不遗漏；写了披风就必须启用',
      '背面同样要设计，背部细节落到外层或披风',
      '用户点名的配件 / 纹样 / 颜色原样保留，扩写不得改写成通用词',
      '披风 UV 硬规范：独立 64×32 贴图，outside（别人从背后看到的面）x=1..10，inside x=12..21',
      '徽记 / 纹样 / 描边必须落在 outside 面 x=1..10；画到 inside 面等于白画',
    ]),
    SkinGenMethodSection('调色板蓝图', [
      '先写调色板再填零件：至少 10 个色键，强角色 11–14 个，字段一律引用色名',
      'base 主色 / dark 压暗约 25% / light 提亮约 25% / accent 主饰边 / accent2 次饰边',
      'eye 眼睛 / glow 徽记发光 / trim 最深轮廓 / skin 裸露肤色，缺一不可',
      '再加角色色：skinShade（比 skin 暗一档，画下巴鼻影）、hair（发色）',
      '每种材质一个专属色名（steel / leather / fabric…），别在各部位重复写同一 hex',
      '配色只来自用户描述；单色角色靠自己的明暗阶，不硬塞红 / 紫 / 金',
    ]),
    SkinGenMethodSection('轮廓与层次', [
      '轮廓优先：远处只看得到剪影，头发 / 帽子 / 兜帽 / 耳朵要靠外层撑体积',
      '头发必须包到头顶、后脑和两侧，不能只在正面画一撮刘海',
      '四阶明度：头最亮 → 躯干稍暗 → 四肢再暗 → 靴子最深，靠明暗分开部位',
      '相邻部位明度差至少一档；全同一色会糊成一整块，纯黑纯白只做点缀',
      'body / arms / legs 的 base 是衣服色，head.base 才是肤色 / 头盔色',
    ]),
    SkinGenMethodSection('接缝清单', [
      '八项接缝至少填六项，全 none 就是没穿衣服的裸模',
      '躯干：chest 领口 / 胸板、side + inner 侧片、emblem 胸口徽记或计时器',
      '手臂：shoulder 肩甲、wrist 护腕、lower 袖口深色',
      '腿脚：belt 腰带、boot 靴筒、需要时 trunks 短裤',
      '外层：cuffs 袖口；写了斗篷必须 cape.enabled=true',
      '脸部接线：jaw=skinShade、brow=hair、mouth=trim，面具用 visor 且眉嘴留空',
    ]),
    SkinGenMethodSection('面部与纹样', [
      '8×8 的脸按行分工：发际 / 额头 / 眉 / 眼 / 颊鼻 / 嘴 / 下巴',
      '眉和嘴必画：只有眼睛的脸像空白娃娃；嘴型分平直 / 微笑 / 紧咬 / 露齿 / 獠牙',
      '不用黑线勾脸，用主色的深色做对比；腮红 / 鼻影 / 伤疤 / 胡须按描述开关',
      '纹样默认 none：只有用户点名花纹才用格纹 / 横条 / 棋盘 / 波点 / 菱形 / 下摆',
      '纹样只叠一种强调色、周期 2 像素、正背镜像；不能拿来代替轮廓和层次',
      '调色板不限固定 9 色，可自定义材质色名（hair / steel / leather）',
    ]),
    SkinGenMethodSection('生成自检', [
      '输出前八项自检：衣服底色、灰度四阶、六项接缝、外层头发、眉嘴、无纹样、色键存在、披风按描述',
      '远景自检：缩到 32×32 还认得出职业 / 角色吗？认不出就是轮廓没做够',
      '明度自检：转成灰度后头 / 身 / 腿还能分开吗？糊成一片就重做层次',
      '接缝自检：领口 / 腰带 / 袖口 / 靴筒有没有填？全 none 就是光秃秃',
      '配色是否只来自描述：出现描述外的红 / 紫 / 金就该重生成',
      '露脸角色是否画了眉和嘴；没点名花纹的角色是否保持无纹样',
      '背面是否有内容（披风纹样、背部徽记），体型 slim / classic 是否对',
      '披风双向判定：明说不要→强制关；袍 / 披风 / 斗篷→强制开；未提及→信任模型',
      '披风 UV 自检：徽记是否落在 outside 面 x=1..10，而不是 inside 面 x=12..21',
      '未点名花纹→本地兜底清空图案，防止模型凭职业脑补格纹 / 波点',
    ]),
    SkinGenMethodSection('模型选择', [
      '默认用每家第一个（DeepSeek V4.1 Flash / GLM-5.3），能力够、成本低',
      '复杂角色设定或多角色关系，换 Pro / Reasoner / Thinking 更稳',
      '弱模型（旧版 qwen / glm-4 / gpt-4o）自动改用精简配方提示词，降低 JSON 崩格式',
      '扩写 / 生图模型按供应商隔离，价格升序，性价比首选打 ⭐',
      '皮肤 API 留空自动继承翻译 API 的 Key / 地址，模型各自独立',
    ]),
    SkinGenMethodSection('增量修改', [
      '改一句话重生成时，只动用户提到的那一项，其余部位保持不变',
      '例如「把披风改成蓝色」只改 cape 主色，不重设整套配色',
      '换角色 / 换风格这类大改，才整份重出配方',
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
