/// i18n-dict 社区标准词库（随软件分发，开箱即用）。
///
/// 数据来源与合规（务必阅读）：
/// - 来源：VM-Chinese-translate-group/i18n-Dict-Extender（GitHub）
/// - 数据协议：CC BY-NC-SA 4.0（README 声明：社区翻译内容遵循 CC BY-NC-SA 4.0）
///   https://creativecommons.org/licenses/by-nc-sa/4.0/
/// - 原始数据源自 CFPA Minecraft 模组简体中文翻译项目及 i18n-dict。
/// - 本表为上述数据的派生作品，按相同协议（CC BY-NC-SA 4.0）共享；
///   本软件为免费非商业工具，未对数据收取任何费用。
/// - 若本软件改为商业用途，必须移除 assets/i18ndict_builtin_glossary.json 并另行取得授权。
/// - 鸣谢：VM汉化组、CFPA 团队及全体译者。
/// - 词条数：265291（由 scripts/gen_glossary_from_i18ndict.py 生成，
///   已过滤基础内置/CFPA/MC1.7.10 已有 key + 无中文/残留占位符条目，
///   取频次最高译名）
///
/// 合并优先级：基础内置词库 → CFPA 标准译名 → MC1.7.10 补全 → 本表 → 用户词库
/// （用户词库最高）。i18n-dict 覆盖开发者直译的热门模组（如机械动力 Create），
/// 与 CFPA 互补，只补 CFPA/MC1.7.10 都没有的 key。
///
/// 数据本体放在 `assets/i18ndict_builtin_glossary.json`（12.3 MB，紧凑 JSON），
/// 与 cfpa_builtin_glossary.json 同构，读取发生在首次访问 [i18ndictBuiltinGlossary]
/// 时（顶层变量惰性初始化，同步完成）。
library;

import 'dart:convert';
import 'dart:io';

const String _assetRelPath = 'assets/i18ndict_builtin_glossary.json';

/// 按运行环境定位 asset：开发 / 测试从项目根读，打包后从 exe 旁的
/// `data/flutter_assets/` 读（便携版与安装版同构，与 CFPA 词库一致）。
Iterable<File> _candidateAssetFiles() sync* {
  yield File(_assetRelPath);
  final exe = Platform.resolvedExecutable;
  final exeDir = File(exe).parent.path;
  yield File('$exeDir${Platform.pathSeparator}data'
      '${Platform.pathSeparator}flutter_assets'
      '${Platform.pathSeparator}$_assetRelPath');
  yield File('$exeDir${Platform.pathSeparator}$_assetRelPath');
  yield File('data${Platform.pathSeparator}flutter_assets'
      '${Platform.pathSeparator}$_assetRelPath');
}

Map<String, String> _loadI18ndictBuiltinGlossary() {
  for (final file in _candidateAssetFiles()) {
    if (!file.existsSync()) continue;
    final decoded = jsonDecode(file.readAsStringSync());
    if (decoded is! Map<String, dynamic>) {
      throw StateError('i18n-dict 词库 asset 格式错误: ${file.path}');
    }
    return Map.unmodifiable(
      decoded.map((k, v) => MapEntry<String, String>(k, v as String)),
    );
  }
  throw StateError(
    '找不到内置 i18n-dict 词库 asset（$_assetRelPath）。'
    '请确认 pubspec.yaml 已声明该资源，且随包分发。',
  );
}

/// i18n-dict 社区标准词库 {英文原文: 中文译名}，只读。
/// 只包含 CFPA/MC1.7.10 未覆盖的 key，作为热门模组开发者直译的补充层。
final Map<String, String> i18ndictBuiltinGlossary = _loadI18ndictBuiltinGlossary();
