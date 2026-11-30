/// Minecraft 皮肤生成的提示词模板。
///
/// 目标：让文生图模型输出「一张适合裁成 64×64 皮肤的角色图」——
/// 单人正面站姿、主体居中、纯色背景、无文字水印、全身完整。
/// 出图后交给现有 skin_craft_service 的三种模式转成皮肤贴图。
library;

/// 统一的质量后缀：让 AI 画出「适合拆成 64×64 皮肤的像素 sprite」。
///
/// v4 修正（2026-11-30）：v3 用了「3D rendered character preview」，模型出的是
/// 写实渲染图（渐变、光影、抗锯齿），拆到 UV 上糊成一团。用户要的是 Minecraft
/// 游戏里那种硬边色块像素皮肤，所以改成强制 pixel sprite + flat colors +
/// 禁渐变/光影/抗锯齿，并明确「为 3D 方块人物模型设计贴图」（保留用户的 3D 语义，
/// 但不再让模型渲染 3D 写实图）。
///
/// 规则来源：
/// - ImagineGo《12 个可修改的原创皮肤提示词》：主色上衣/裤子/鞋子 + 单辨识点
///   + 写明背面 + 脸部可见 + 500 字符内；
/// - BLOCK 论文（arXiv 2603.03964）：禁 skin texture atlas / UV layout / unwrapped sheet。
const String kSkinPromptSuffix =
    'Minecraft pixel art character sprite, front view, full body, '
    'standing straight with arms at sides, each body part clearly separated: '
    'head, torso, left arm, right arm, left leg, right leg, '
    'flat solid colors only, hard crisp pixel edges, blocky geometric shapes, '
    'no gradients, no shading, no antialiasing, no smooth blending, '
    '16-bit sandbox voxel game pixel art style, '
    'top, trousers and shoes in distinct main colors, '
    'include every accessory the user described, keep the face visible, '
    'front and back of the outfit both fully designed, '
    'texture designed to wrap a 3D blocky Minecraft player model, '
    'NO skin texture atlas, NO UV layout, NO unwrapped texture sheet, '
    'NO flat texture map, no perspective, '
    'plain solid background, no text, no watermark, no logo, '
    'no multiple people, no shadow';

/// 中文界面展示用说明（融入 ImagineGo 写提示词的四条经验）。
const String kSkinPromptHint =
    '用英文描述你想在游戏里看到的最终效果，例如：blue and silver armored knight, '
    'red cape。写清上衣/裤子/鞋子的主色、只留一个辨识点、背面怎么处理，'
    '控制在 500 字符内。系统会自动补充「正面站姿、MC 像素风、硬边色块、'
    '无渐变光影、部位分明、不要展开图」等要求，出图后按皮肤制作方式贴到对应部位。';

/// 用户提示词上限：v6 扩写后常见 600–900 字符，500 会砍掉尾部配件/背面描述，
/// 放宽到 1200 并按词边界截断，保证扩写结果完整进入提示词。
const int kSkinPromptMaxChars = 1200;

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
  // v6：扩写结果常达 600–900 字符，按词边界截断以免砍半个单词、丢掉尾部配件。
  if (t.length > kSkinPromptMaxChars) {
    final cut = t.substring(0, kSkinPromptMaxChars);
    final lastSpace = cut.lastIndexOf(' ');
    t = (lastSpace > kSkinPromptMaxChars * 0.8
            ? cut.substring(0, lastSpace)
            : cut)
        .trimRight();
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
    'blurry, realistic photo, photorealistic, 3D render, CGI, octane render, '
    'gradient, smooth shading, soft lighting, antialiasing, airbrush, '
    'complex background, shadow, cropped, close-up, '
    'skin texture atlas, UV layout, unwrapped texture sheet, flat texture map';
