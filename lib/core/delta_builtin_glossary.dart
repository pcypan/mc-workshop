/// 增量词库（新生态补丁层，随软件分发）。
///
/// 这一层专门补「四个快照都还没收」的词条，尤其是 1.21+ 新生态模组
/// （Cobblemon 系、Craft to Exile 类新包等）。它**不带独立版权**，是下列
/// 三处来源派生出的差集，逐条溯源见 THIRD_PARTY_DATA.md：
///
/// A. VM汉化组 i18n-Dict-Extender 的最新快照 Dict-Mini.json
///    发布：dict-update-2026-12-18-1605（403,175 条）
///    https://github.com/VM-Chinese-translate-group/i18n-Dict-Extender/releases
///    协议：CC BY-NC-SA 4.0（与 i18ndict_builtin_glossary.json 同源，后续快照）
///
/// B. CFPA 1.21 语言包 × 本地 jar 的 en_us 配对
///    发布：Snapshot-20261210130936 的 Minecraft-Mod-Language-Modpack-1-21.zip
///    （1,170 个 mod 的 zh_cn，包内无英文，必须用同 modid 的 en_us 按 key 配对）
///    https://github.com/CFPAOrg/Minecraft-Mod-Language-Package/releases
///    协议：CC BY-NC-SA 4.0
///
/// C. 整合包 jar 自举：jar 内同时带 en_us / zh_cn 的模组按 key 配对
///    这些译文版权归各模组作者与译者，只在本软件（免费非商业）内做术语复用；
///    若改为商业用途必须移除本层，或改用 --no-jar-bootstrap 重新生成。
///
/// 生成脚本：scripts/gen_glossary_delta.py（可复跑，全程只需网络下 A/B 两个包）
/// - 只收「四层内置词库里没有的 key」，因此不与前四层重叠，合并顺序放最后即可；
/// - 同一英文多译名取票数最高者，平局取最短；
/// - 带格式指示符（%d / %s / %%）的整对丢弃：抠掉占位符的键既对不上原文，
///   译文也会把数字位置空出来（实测丢弃 2,171 对，避免写出「已加载个模组」）；
/// - 词条数：30145（2026-12-22 生成，1.90 MB）。
///
/// 合并优先级：基础 → CFPA → MC1.7.10 → i18n-dict → 本层 → 用户词库（最高）。
library;

import 'dart:convert';
import 'dart:io';

const String _assetRelPath = 'assets/delta_builtin_glossary.json';

/// 按运行环境定位 asset：开发 / 测试从项目根读，打包后从 exe 旁的
/// `data/flutter_assets/` 读（便携版与安装版同构，与其余三层一致）。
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

Map<String, String> _loadDeltaBuiltinGlossary() {
  for (final file in _candidateAssetFiles()) {
    if (!file.existsSync()) continue;
    final decoded = jsonDecode(file.readAsStringSync());
    if (decoded is! Map<String, dynamic>) {
      throw StateError('增量词库 asset 格式错误: ${file.path}');
    }
    return Map.unmodifiable(
      decoded.map((k, v) => MapEntry<String, String>(k, v as String)),
    );
  }
  throw StateError(
    '找不到增量词库 asset（$_assetRelPath）。'
    '请确认 pubspec.yaml 已声明该资源，且随包分发。',
  );
}

/// 增量词库 {英文原文: 中文译名}，只读。
/// 只包含前四层没有的 key，作为新生态模组的补充层。
final Map<String, String> deltaBuiltinGlossary = _loadDeltaBuiltinGlossary();
