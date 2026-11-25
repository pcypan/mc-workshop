/// CFPA 社区译名词库导入：从 CFPA 简体中文资源包（zip）中提取标准译名。
///
/// 数据来源与合规：
/// - CFPA（CFPAOrg/Minecraft-Mod-Language-Package）采用 CC BY-NC-SA 4.0，
///   本软件已合规内置精简标准译名词库（见 cfpa_builtin_glossary.dart），
///   亦支持用户在词库页导入更新资源包覆盖内置词条；用户词库始终优先。
/// - 软件必须保持免费非商业、按相同方式共享并保留署名；商用须先移除内置数据或另获授权。
/// - 界面需标注来源与协议（见 settings_tab 的导入入口说明）。
///
/// 资源包结构（CFPA 官网 cfpa.site 下载的 zip）：
///   assets/`namespace`/lang/en_us.json   英文原文
///   assets/`namespace`/lang/zh_cn.json   对应中文
/// 同一 key 在两份文件里出现时配成一条词条。这样得到的词库是
/// 「原文 → 标准译文」，可直接喂给现有 upsertTerms 合并进用户词库。
///
/// 纯 Dart（dart:convert + archive），便于单测。
library;

import 'dart:convert';

import 'package:archive/archive.dart';

/// 导入结果，供 UI 展示统计。
class CfpaImportResult {
  /// 成功配对的词条数。
  final int terms;

  /// 跳过的不合格条目数（占位符 / 格式符 / 空值等）。
  final int skipped;

  /// 参与配对的命名空间数量。
  final int namespaces;

  /// 错误说明；成功时为空。
  final String error;

  /// 配对出的 {英文原文: 标准中文} 词条。
  final Map<String, String> entries;

  bool get ok => error.isEmpty && terms > 0;

  const CfpaImportResult({
    required this.terms,
    required this.skipped,
    required this.namespaces,
    this.error = '',
    this.entries = const {},
  });

  factory CfpaImportResult.failed(String message) =>
      CfpaImportResult(terms: 0, skipped: 0, namespaces: 0, error: message);
}

/// 从 zip 字节解析 CFPA 资源包，返回 {英文原文: 标准中文}。
/// 永远不抛异常：坏包/缺文件/非法 JSON 都返回失败结果。
CfpaImportResult parseCfpaZip(List<int> bytes) {
  try {
    final archive = ZipDecoder().decodeBytes(bytes);
    final enByNs = <String, Map<String, String>>{};
    final zhByNs = <String, Map<String, String>>{};

    for (final file in archive.files) {
      if (!file.isFile) continue;
      final name = file.name.replaceAll('\\', '/');
      final lower = name.toLowerCase();
      if (!lower.endsWith('.json')) continue;
      final parts = name.split('/');
      if (parts.length < 4) continue;
      // 期望 assets/<namespace>/lang/<file>.json
      if (parts[0].toLowerCase() != 'assets') continue;
      if (parts[2].toLowerCase() != 'lang') continue;
      final ns = parts[1];
      final fileLower = parts.last.toLowerCase();
      final isEn = fileLower == 'en_us.json' || fileLower == 'en_gb.json';
      final isZh = fileLower == 'zh_cn.json';
      if (!isEn && !isZh) continue;

      final raw = file.content;
      if (raw is! List<int>) continue;
      final decoded = jsonDecode(utf8.decode(raw));
      if (decoded is! Map<String, dynamic>) continue;
      final map = <String, String>{};
      decoded.forEach((k, v) {
        if (v is String) map[k] = v;
      });
      (isEn ? enByNs : zhByNs)[ns] = map;
    }

    final result = <String, String>{};
    var skipped = 0;
    for (final entry in enByNs.entries) {
      final zh = zhByNs[entry.key];
      if (zh == null) continue;
      for (final kv in entry.value.entries) {
        final zhText = zh[kv.key];
        if (zhText == null) {
          skipped++;
          continue;
        }
        // key 是 a.b.c 命名空间路径，value 才是可读英文原文。
        final en = _clean(kv.value);
        final cn = _clean(zhText);
        if (en.isEmpty || cn.isEmpty || !_hasChinese(cn) || en == cn) {
          skipped++;
          continue;
        }
        // 同一原文多个译名时保留首次出现的（按归档顺序，稳定）。
        result.putIfAbsent(en, () => cn);
      }
    }

    return CfpaImportResult(
      terms: result.length,
      skipped: skipped,
      namespaces: enByNs.keys.where(zhByNs.containsKey).length,
      entries: result,
    );
  } catch (_) {
    return CfpaImportResult.failed('资源包解析失败：不是有效的 CFPA 资源包 zip');
  }
}

String _clean(String s) {
  var v = s.trim();
  // 去掉 MC 颜色/格式符与常见占位符，避免把格式控制写进词库。
  v = v.replaceAll(RegExp(r'§.'), '');
  v = v.replaceAll(
    RegExp(r'%\d+\$?[sdf]|%[sdf]|\{\d+\}|\$\{[^}]+\}'),
    '',
  );
  v = v.replaceAll(RegExp(r'\s+'), ' ').trim();
  return v;
}

bool _hasChinese(String s) => RegExp(r'[\u4e00-\u9fff]').hasMatch(s);
