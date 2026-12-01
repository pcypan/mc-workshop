/// CFPA 社区标准译名内置词库（随软件分发，开箱即用）。
///
/// 数据来源与合规（务必阅读）：
/// - 来源：CFPAOrg/Minecraft-Mod-Language-Package
/// - 来源 commit：80ab947d2d5818fa1f70c90532903ea3c6e97648（2026-11-12）
/// - 协议：CC BY-NC-SA 4.0
///   https://creativecommons.org/licenses/by-nc-sa/4.0/
/// - 本表为上述数据的派生作品，按相同协议（CC BY-NC-SA 4.0）共享；
///   本软件为免费非商业工具，未对数据收取任何费用。
/// - 若本软件改为商业用途，必须移除 assets/cfpa_builtin_glossary.json 并另行取得 CFPA 授权。
/// - 鸣谢：CFPA 项目全体译者与贡献者。
/// - 词条数：99664（由 scripts/gen_cfpa_from_partial_zip.py 从 1494 组语言文件生成）
///
/// 合并优先级：基础内置词库 → 本表 → 用户词库（用户词库最高）。
///
/// 数据本体放在 `assets/cfpa_builtin_glossary.json`（3.9 MB，紧凑 JSON）。
/// 旧版把 99,664 行 Map 字面量编译进 Dart 源码，`flutter analyze` / IDE 索引
/// 每次都要吃下这个巨型文件；改成 asset 后源码只剩这一层薄封装。
/// 读取发生在首次访问 [cfpaBuiltinGlossary] 时（Dart 顶层变量惰性初始化），
/// 同步完成，现有同步 API（getEffectiveGlossary / effectiveGlossaryCount）
/// 与所有调用点都不需要改成 async。
library;

import 'dart:convert';
import 'dart:io';

const String _assetRelPath = 'assets/cfpa_builtin_glossary.json';

/// 按运行环境定位 asset：开发 / 测试从项目根读，打包后从 exe 旁的
/// `data/flutter_assets/` 读（便携版与安装版同构）。
Iterable<File> _candidateAssetFiles() sync* {
  // 1) 项目根（flutter test / flutter run，cwd 通常是项目根）
  yield File(_assetRelPath);
  // 2) 打包后的安装版 / 便携版：exe 同级 data/flutter_assets/assets/
  final exe = Platform.resolvedExecutable;
  final exeDir = File(exe).parent.path;
  yield File('$exeDir${Platform.pathSeparator}data'
      '${Platform.pathSeparator}flutter_assets'
      '${Platform.pathSeparator}$_assetRelPath');
  // 3) 从 exe 目录向上找（万一 cwd 在子目录）
  yield File('$exeDir${Platform.pathSeparator}$_assetRelPath');
  // 4) cwd 下的 data/flutter_assets（可移植部署场景）
  yield File('data${Platform.pathSeparator}flutter_assets'
      '${Platform.pathSeparator}$_assetRelPath');
}

Map<String, String> _loadCfpaBuiltinGlossary() {
  for (final file in _candidateAssetFiles()) {
    if (!file.existsSync()) continue;
    final decoded = jsonDecode(file.readAsStringSync());
    if (decoded is! Map<String, dynamic>) {
      throw StateError('CFPA 词库 asset 格式错误: ${file.path}');
    }
    return Map.unmodifiable(
      decoded.map((k, v) => MapEntry<String, String>(k, v as String)),
    );
  }
  throw StateError(
    '找不到内置 CFPA 词库 asset（$_assetRelPath）。'
    '请确认 pubspec.yaml 已声明该资源，且随包分发。',
  );
}

/// CFPA 标准译名 {英文原文: 中文译名}，只读。
final Map<String, String> cfpaBuiltinGlossary = _loadCfpaBuiltinGlossary();
