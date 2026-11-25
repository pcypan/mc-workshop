/// 翻译目标语言配置（纯 Dart，无平台依赖）。
///
/// 历史版本把「简体中文」写死在系统提示词与各免费引擎 URL 里，繁中/日文
/// 用户既改不了内置词库口径，也无法用内置引擎直译。这里集中定义显示名
/// 与各服务商语言代码，新增语言只改本文件。
library;

/// 设置页下拉可选的目标语言。
const List<String> kTargetLanguages = [
  '简体中文',
  '繁體中文',
  '日本語',
  'English',
];

/// 老配置缺省值，保证升级后行为完全不变。
const String kDefaultTargetLanguage = '简体中文';

/// 把用户配置归一到受支持列表；未知值回退简体中文。
String normalizeTargetLanguage(String value) =>
    kTargetLanguages.contains(value) ? value : kDefaultTargetLanguage;

String _code(String target, Map<String, String> codes) =>
    codes[normalizeTargetLanguage(target)] ?? codes[kDefaultTargetLanguage]!;

String baiduTargetCode(String target) => _code(target, {
      '简体中文': 'zh',
      '繁體中文': 'cht',
      '日本語': 'jp',
      'English': 'en',
    });

String deeplTargetCode(String target) => _code(target, {
      '简体中文': 'ZH',
      '繁體中文': 'ZH-HANT',
      '日本語': 'JA',
      'English': 'EN',
    });

String edgeTargetCode(String target) => _code(target, {
      '简体中文': 'zh-Hans',
      '繁體中文': 'zh-Hant',
      '日本語': 'ja',
      'English': 'en',
    });

String googleTargetCode(String target) => _code(target, {
      '简体中文': 'zh-CN',
      '繁體中文': 'zh-TW',
      '日本語': 'ja',
      'English': 'en',
    });

String myMemoryTargetCode(String target) => _code(target, {
      '简体中文': 'zh-CN',
      '繁體中文': 'zh-TW',
      '日本語': 'ja',
      'English': 'en',
    });

/// 用户自定义/默认系统提示词按目标语言改写。简体中文保持逐字不变，
/// 避免老用户已有自定义提示词被破坏。
String localizeSystemPrompt(String prompt, String target) {
  final t = normalizeTargetLanguage(target);
  if (t == kDefaultTargetLanguage) return prompt;
  return prompt
      .replaceAll('中文（简体）', t)
      .replaceAll('值为中文翻译', '值为$t翻译')
      .replaceAll('国服/社区通用译名', '社区通用译名');
}
