/// Minecraft 皮肤生成的提示词模板。
///
/// 目标：让文生图模型输出「一张适合裁成 64×64 皮肤的角色图」——
/// 单人正面站姿、主体居中、纯色背景、无文字水印、全身完整。
/// 出图后交给现有 skin_craft_service 的三种模式转成皮肤贴图。
library;

/// 统一的质量后缀：英文，模型对英文提示词遵循度更高。
const String kSkinPromptSuffix =
    'single character, full body, standing straight, front view, facing camera, '
    'centered, symmetrically posed, flat even lighting, plain solid color background, '
    'clean simple shapes, bold high-contrast colors, pixel art game character style, '
    'no text, no watermark, no logo, no multiple people, no shadow on ground';

/// 中文界面展示用说明。
const String kSkinPromptHint =
    '用英文描述你想要的角色，例如：a knight in red armor, holding a sword。'
    '系统会自动补充「单人正面站姿、纯色背景、无文字水印」等要求，让出图更适合做皮肤。';

/// 体型提示词：男 = classic（宽肩宽臂），女 = slim（细臂）。
/// 和角色性别选择保持一致，避免出图体型与保存后的皮肤模型对不上。
const String kSkinPromptBodyMale =
    'male character, broad shoulders, classic body proportions';
const String kSkinPromptBodyFemale =
    'female character, slim body proportions, slender arms';

/// 把用户输入拼成完整提示词。空输入回退到通用人形模板。
///
/// [slim] 为 true 时按女性（Alex/slim 模型）描述体型，默认男性（Steve/classic）。
String buildSkinPrompt(String userInput, {bool slim = false}) {
  final t = userInput.trim();
  final body = slim ? kSkinPromptBodyFemale : kSkinPromptBodyMale;
  if (t.isEmpty) {
    return 'a stylized Minecraft-style character, $body, colorful outfit, '
        '$kSkinPromptSuffix';
  }
  return '$t, $body, $kSkinPromptSuffix';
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
const String kSkinNegativePrompt =
    'text, watermark, logo, signature, multiple people, group, crowd, '
    'blurry, realistic photo, complex background, shadow, cropped, close-up';
