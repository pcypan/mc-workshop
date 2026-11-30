/// Minecraft 皮肤生成的提示词模板。
///
/// 目标：让文生图模型输出「一张适合裁成 64×64 皮肤的角色图」——
/// 单人正面站姿、主体居中、纯色背景、无文字水印、全身完整。
/// 出图后交给现有 skin_craft_service 的三种模式转成皮肤贴图。
library;

/// 统一的质量后缀：让 AI 直接按「皮肤拆件」的思路画，便于映射到 64×64 UV。
///
/// 规则来源（2026-11-30 网上调研后合并）：
/// - ImagineGo《12 个可修改的原创皮肤提示词》：明确主色上衣/裤子/鞋子、
///   只留一个辨识点、写明背面、保持脸部可见、控制在 500 字符内；
/// - BLOCK 论文（arXiv 2603.03964）两阶段管线的关键措辞：出「3D 角色预览」
///   而不是皮肤展开图（skin texture atlas / UV layout / unwrapped sheet）。
/// 重点仍是：头/身/双臂/双腿分明、正面站姿、平涂色块。
const String kSkinPromptSuffix =
    'Minecraft player skin design, front view, full body, '
    'standing straight with arms at sides, each body part clearly separated: '
    'head, torso, left arm, right arm, left leg, right leg, '
    'solid flat colors, crisp pixel art style, simple bold shapes, '
    'clear top, trousers and shoes in distinct main colors, '
    'one simple accent only, keep the face visible, '
    'front and back of the outfit both fully designed and detailed, '
    '3D rendered character preview, '
    'NO skin texture atlas, NO UV layout, NO unwrapped texture sheet, '
    'NO flat texture map, no perspective, '
    'plain solid background, no text, no watermark, no logo, '
    'no multiple people, no shadow';

/// 中文界面展示用说明（融入 ImagineGo 写提示词的四条经验）。
const String kSkinPromptHint =
    '用英文描述你想在游戏里看到的最终效果，例如：blue and silver armored knight, '
    'red cape。写清上衣/裤子/鞋子的主色、只留一个辨识点、背面怎么处理，'
    '控制在 500 字符内。系统会自动补充「正面站姿、3D 角色预览、部位分明、'
    '平涂色块、不要展开图」等要求，出图后按皮肤制作方式贴到对应部位。';

/// 用户提示词建议上限（ImagineGo 实测：500 字符内模型遵循度最好）。
const int kSkinPromptMaxChars = 500;

/// 体型提示词：男 = classic（宽肩宽臂），女 = slim（细臂）。
/// 和角色性别选择保持一致，避免出图体型与保存后的皮肤模型对不上。
const String kSkinPromptBodyMale =
    'male character, broad shoulders, classic body proportions';
const String kSkinPromptBodyFemale =
    'female character, slim body proportions, slender arms';

/// 把用户输入拼成完整提示词。空输入回退到通用人形模板。
///
/// 用户输入的是「游戏内最终效果」，不是让 AI 画一张写实立绘：
/// 出图会按皮肤 UV 拆成头/身/手/腿贴到 64×64 贴图，所以提示词强调部位分明。
/// [slim] 为 true 时按女性（Alex/slim 模型）描述体型，默认男性（Steve/classic）。
String buildSkinPrompt(String userInput, {bool slim = false}) {
  var t = userInput.trim();
  // ImagineGo 经验：超过 500 字符后模型对细节的遵循度明显下降，截断保主描述。
  if (t.length > kSkinPromptMaxChars) {
    t = t.substring(0, kSkinPromptMaxChars).trimRight();
  }
  final body = slim ? kSkinPromptBodyFemale : kSkinPromptBodyMale;
  if (t.isEmpty) {
    return 'a stylized Minecraft-style character, $body, colorful outfit, '
        '$kSkinPromptSuffix';
  }
  return 'final in-game look: $t, $body, $kSkinPromptSuffix';
}

/// 图生图提示词：强调「保持主体、改成皮肤风格」。
String buildSkinEditPrompt(String userInput) {
  final t = userInput.trim();
  if (t.isEmpty) {
    return 'turn this person into a pixel art game skin character, '
        'front view, full body, centered, flat colors, plain background, '
        'no text, no watermark';
  }
  return '$t, keep the main subject, transform into pixel art game skin style, '
      'front view, full body, centered, plain background, no text, no watermark';
}

/// 负面提示词：兼容支持 negative_prompt 的供应商（硅基流动 Kolors）。
/// 末尾三项来自 BLOCK 论文：明确排除「展开图/UV 图」，逼模型出 3D 角色预览。
const String kSkinNegativePrompt =
    'text, watermark, logo, signature, multiple people, group, crowd, '
    'blurry, realistic photo, complex background, shadow, cropped, close-up, '
    'skin texture atlas, UV layout, unwrapped texture sheet, flat texture map';
