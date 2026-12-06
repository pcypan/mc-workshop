/// BetterQuesting / HQM 任务书文本抽取与回写（JSON 形态）。
///
/// 1.12.2 整合包里最占文本量的任务书是 BetterQuesting：任务全部塞在一个
/// `DefaultQuests.json` 里，文案藏在带类型后缀的键下：
///
/// ```json
/// "questDatabase:9": { "0:10": { "properties:10": { "betterquesting:10": {
///   "name:8": "Getting Started",
///   "desc:8": "Craft a wooden pickaxe.\n§7Then dig down."
/// }}}}
/// ```
///
/// 抽取只认「文案类键 + 字符串值」，回写按 JSON 路径改值，不动其余结构。
/// 与 [ftb_quests] 的 SNBT 解析互补：FTB 走 `.snbt`，这里走 `*.json`。
library;

import 'dart:convert';
import 'dart:io';

import 'placeholders.dart';

/// 视为文案的键前缀（`name:8` 取冒号前的 `name`）。
const Set<String> bqTextKeys = {
  'name',
  'desc',
  'description',
  'title',
  'subtitle',
  'text',
  'questline',
  'hint',
};

final RegExp _cjkRe = RegExp(r'[\u4e00-\u9fff]');
final RegExp _letterRe = RegExp(r'[A-Za-z]');
final RegExp _keyRe = RegExp(r'^([a-zA-Z_]+)(?::\d+)?$');

class BqQuestText {
  BqQuestText({
    required this.path,
    required this.key,
    required this.source,
    this.translation = '',
  });

  /// 从根到该值的键路径（不含下标键里的类型后缀以外的处理）。
  final List<String> path;

  /// 原始键名，如 `desc:8`。
  final String key;

  final String source;
  String translation;

  bool get isEmpty => translation.trim().isEmpty;

  /// 便于日志/界面展示的可读路径。
  String get displayPath => [...path, key].join(' › ');
}

List<BqQuestText> extractBqQuestTexts(Map<String, dynamic> json) {
  final out = <BqQuestText>[];
  _walk(json, const [], out);
  return out;
}

void _walk(Object? node, List<String> path, List<BqQuestText> out) {
  if (node is Map) {
    node.forEach((k, v) {
      final key = k.toString();
      final base = _baseKey(key);
      if (v is String && base != null) {
        if (_looksLikeBqText(v)) {
          out.add(BqQuestText(path: List<String>.from(path), key: key, source: v));
        }
        return;
      }
      _walk(v, [...path, key], out);
    });
    return;
  }
  if (node is List) {
    for (var i = 0; i < node.length; i++) {
      _walk(node[i], [...path, '[$i]'], out);
    }
  }
}

String? _baseKey(String key) {
  final m = _keyRe.firstMatch(key);
  if (m == null) return null;
  final base = m.group(1)!.toLowerCase();
  return bqTextKeys.contains(base) ? base : null;
}

/// 值是否像给人看的英文文案。
///
/// 任务名常是单个词（`Welcome`），所以单字也放行；但纯符号、纯数字、
/// 已有中文、纯占位符、以及像资源 id 的下划线串都挡掉。
bool _looksLikeBqText(String value) {
  final v = value.trim();
  if (v.isEmpty || v.length > 2000) return false;
  if (!_letterRe.hasMatch(v)) return false;
  if (_cjkRe.hasMatch(v)) return false;
  if (RegExp(r'^[a-z0-9_.:\-]+$').hasMatch(v)) return false; // minecraft:stone
  if (RegExp(r'^\{[^}]*\}$').hasMatch(v)) return false; // {0}
  final stripped = v.replaceAll(RegExp(r'§.'), '').trim();
  if (stripped.isEmpty) return false;
  return _letterRe.hasMatch(stripped);
}

/// 按路径把译文写回，返回新的顶层对象（原对象不被修改）。
///
/// 占位符数量不一致、或译文不含中文的条目会被丢弃，原因通过 [onSkip] 给出。
Map<String, dynamic> applyBqQuestTexts(
  Map<String, dynamic> json,
  Iterable<BqQuestText> texts, {
  void Function(String reason)? onSkip,
}) {
  final copy = _deepCopy(json) as Map<String, dynamic>;
  for (final t in texts) {
    final tr = t.translation.trim();
    if (tr.isEmpty) continue;
    if (countPlaceholders(tr) != countPlaceholders(t.source)) {
      onSkip?.call('占位符不一致：${t.displayPath}');
      continue;
    }
    if (!_cjkRe.hasMatch(tr)) {
      onSkip?.call('译文不含中文：${t.displayPath}');
      continue;
    }
    final parent = _resolve(copy, t.path);
    if (parent is Map && parent[t.key] is String) {
      parent[t.key] = tr;
    }
  }
  return copy;
}

Object? _resolve(Object root, List<String> path) {
  Object? cur = root;
  for (final seg in path) {
    if (cur is Map) {
      cur = cur[seg];
    } else if (cur is List) {
      final m = RegExp(r'^\[(\d+)\]$').firstMatch(seg);
      if (m == null) return null;
      final i = int.parse(m.group(1)!);
      if (i >= cur.length) return null;
      cur = cur[i];
    } else {
      return null;
    }
  }
  return cur;
}

Object? _deepCopy(Object? node) {
  if (node is Map) {
    return <String, dynamic>{
      for (final e in node.entries) e.key.toString(): _deepCopy(e.value),
    };
  }
  if (node is List) return [for (final v in node) _deepCopy(v)];
  return node;
}

/// 从文件文本解析 + 抽取，方便直接对接「扫描目录里的 DefaultQuests.json」。
List<BqQuestText> extractBqQuestTextsFromString(String jsonText) {
  final decoded = jsonDecode(jsonText);
  if (decoded is! Map) return const [];
  return extractBqQuestTexts(Map<String, dynamic>.from(decoded));
}

/// 写回并序列化。缩进 2 空格，保持可读、便于用户 review diff。
String applyBqQuestTextsToString(
  String jsonText,
  Iterable<BqQuestText> texts, {
  void Function(String reason)? onSkip,
}) {
  final decoded = jsonDecode(jsonText);
  if (decoded is! Map) return jsonText;
  final updated = applyBqQuestTexts(
    Map<String, dynamic>.from(decoded),
    texts,
    onSkip: onSkip,
  );
  return const JsonEncoder.withIndent('  ').convert(updated);
}

/// 单个任务书 JSON 的扫描结果。
class BqQuestFileScan {
  BqQuestFileScan({
    required this.path,
    required this.texts,
    required this.sizeBytes,
  });

  final String path;
  final List<BqQuestText> texts;
  final int sizeBytes;

  int get pendingTexts => texts.where((t) => t.isEmpty).length;

  /// 文件名/内容像不像任务书：`DefaultQuests.json`、`hqm` 目录，
  /// 或者 JSON 里带 `questDatabase` / `quests` 顶层键。
  bool get looksLikeQuests {
    final name = path.split(RegExp(r'[\\/]')).last.toLowerCase();
    if (name == 'defaultquests.json') return true;
    final lower = path.toLowerCase();
    if (lower.contains('betterquesting') || lower.contains('hqm')) return true;
    return false;
  }
}

/// 读一个任务书 JSON 并抽取文案；不是合法 JSON 时抛异常交给调用方提示。
BqQuestFileScan scanBqQuestsFile(String path) {
  final f = File(path);
  final text = f.readAsStringSync();
  final decoded = jsonDecode(text);
  final texts = decoded is Map
      ? extractBqQuestTexts(Map<String, dynamic>.from(decoded))
      : <BqQuestText>[];
  return BqQuestFileScan(
    path: path,
    texts: texts,
    sizeBytes: f.lengthSync(),
  );
}

class BqQuestApplyResult {
  BqQuestApplyResult({
    required this.textsWritten,
    required this.backupPath,
    required this.skipped,
    required this.changed,
    required this.sizeBefore,
    required this.sizeAfter,
  });

  final int textsWritten;
  final String? backupPath;
  final List<String> skipped;
  final bool changed;
  final int sizeBefore;
  final int sizeAfter;
}

/// 把译文写回任务书文件，首次写入前留一份 `xxx.json.bak`。
///
/// 备份只在不存在时创建，避免反复汉化把原版覆盖成半成品。
BqQuestApplyResult applyBqQuestTextsToFile(
  String path,
  Iterable<BqQuestText> texts, {
  void Function(String reason)? onSkip,
}) {
  final f = File(path);
  final before = f.readAsStringSync();
  final skipped = <String>[];
  final out = applyBqQuestTextsToString(
    before,
    texts,
    onSkip: (r) {
      skipped.add(r);
      onSkip?.call(r);
    },
  );
  final changed = out != before;
  String? backupPath;
  if (changed) {
    final bak = File('$path.bak');
    if (!bak.existsSync()) {
      bak.writeAsStringSync(before);
      backupPath = bak.path;
    } else {
      backupPath = bak.path;
    }
    f.writeAsStringSync(out);
  }
  final written = changed
      ? texts.where((t) => !t.isEmpty && out.contains(t.translation.trim())).length
      : 0;
  return BqQuestApplyResult(
    textsWritten: written,
    backupPath: backupPath,
    skipped: skipped,
    changed: changed,
    sizeBefore: before.length,
    sizeAfter: changed ? out.length : before.length,
  );
}

/// 用 `.bak` 还原任务书；没有备份时返回失败原因。
(bool, String) restoreBqQuestsBackup(String path) {
  final bak = File('$path.bak');
  if (!bak.existsSync()) return (false, '没有找到 $path.bak');
  try {
    bak.copySync(path);
    return (true, '已还原 ${path.split(RegExp(r'[\\/]')).last}（备份保留）');
  } catch (e) {
    return (false, '$e');
  }
}

/// 该路径像不像任务书：`DefaultQuests.json`，或位于
/// `config/betterquesting/`、`config/hqm/` 下的任意 `.json`。
bool looksLikeBqQuestPath(String path) {
  final lower = path.toLowerCase().replaceAll('\\', '/');
  if (!lower.endsWith('.json')) return false;
  final name = lower.split('/').last;
  if (name == 'defaultquests.json') return true;
  return lower.contains('/config/betterquesting/') ||
      lower.contains('/config/hqm/');
}

/// 扫整合包解包目录里的全部任务书 JSON。
///
/// 单个文件坏掉（半截 JSON、权限问题）只跳过，不打断整包流水线。
List<BqQuestFileScan> scanBqQuestsDir(String root) {
  final dir = Directory(root);
  if (!dir.existsSync()) return const [];
  final out = <BqQuestFileScan>[];
  for (final e in dir.listSync(recursive: true, followLinks: false)) {
    if (e is! File) continue;
    if (!looksLikeBqQuestPath(e.path)) continue;
    try {
      final scan = scanBqQuestsFile(e.path);
      if (scan.texts.isNotEmpty) out.add(scan);
    } catch (_) {
      // 坏文件跳过：整包流水线不能因为一个 quest JSON 停下。
    }
  }
  out.sort((a, b) => a.path.compareTo(b.path));
  return out;
}
