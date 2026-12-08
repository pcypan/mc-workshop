/// MC1.7.10 老整合包简中词库（随软件分发，开箱即用）。
///
/// 数据来源与合规（务必阅读）：
/// - 来源：M3MEMonster/MC1.7.10-Localization（GitHub）
/// - 协议：CC BY-NC-SA 4.0（仓库 README 声明）
///   https://creativecommons.org/licenses/by-nc-sa/4.0/
/// - 本表为上述数据的派生作品，按相同协议（CC BY-NC-SA 4.0）共享；
///   本软件为免费非商业工具，未对数据收取任何费用。
/// - 若本软件改为商业用途，必须移除 assets/mc1710_builtin_glossary.json 并另行取得授权。
/// - 鸣谢：M3MEMonster 及该仓库全体译者。
/// - 词条数：64189（由 scripts/gen_glossary_from_mc1710.py 生成，
///   已过滤 CFPA 已有 key + 无中文/残留占位符条目）
///
/// 合并优先级：基础内置词库 → CFPA 标准译名 → 本表 → 用户词库（用户词库最高）。
///
/// 数据本体放在 `assets/mc1710_builtin_glossary.json`（4.4 MB，紧凑 JSON），
/// 与 cfpa_builtin_glossary.json 同构，读取发生在首次访问 [mc1710BuiltinGlossary]
/// 时（顶层变量惰性初始化，同步完成）。
library;

import 'dart:convert';
import 'dart:io';

const String _assetRelPath = 'assets/mc1710_builtin_glossary.json';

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

Map<String, String> _loadMc1710BuiltinGlossary() {
  for (final file in _candidateAssetFiles()) {
    if (!file.existsSync()) continue;
    final decoded = jsonDecode(file.readAsStringSync());
    if (decoded is! Map<String, dynamic>) {
      throw StateError('MC1.7.10 词库 asset 格式错误: ${file.path}');
    }
    return Map.unmodifiable(
      decoded.map((k, v) => MapEntry<String, String>(k, v as String)),
    );
  }
  throw StateError(
    '找不到内置 MC1.7.10 词库 asset（$_assetRelPath）。'
    '请确认 pubspec.yaml 已声明该资源，且随包分发。',
  );
}

/// MC1.7.10 补全词库 {英文原文: 中文译名}，只读。
/// 只包含 CFPA 未覆盖的 key，作为老整合包的补全层。
final Map<String, String> mc1710BuiltinGlossary = _loadMc1710BuiltinGlossary();
