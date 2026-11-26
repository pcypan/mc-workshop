/// 资源名称对照表：翻译前用哈希锁定项目身份，翻译后按稳定键查表显示中文。
///
/// 覆盖范围不止 Mod，还包括整合包、光影、资源包、数据包等「资源获取」入口
/// 里的项目；表里同时存正向（项目 → 中文名）与反向（中文名 → 项目）索引，
/// 因此文件名里的 mod_names 只是历史命名，实际含义是「资源名称对照」。
///
/// 背景：翻译会改写 jar 内语言文件，全文件哈希必然变化（PCL 那套哈希匹配会
/// 因此失效、退化成文件名）。本表在翻译前用原版哈希查出项目身份与中英文名并
/// 固化；之后按文件名（原地汉化保持文件名不变）、modId 或 slug 查表，彻底
/// 绕开哈希。
///
/// 纯 Dart（dart:io/dart:convert），便于脱离 UI 单测。
library;

import 'dart:convert';
import 'dart:io';

import 'zh_converter.dart' show toSimplifiedChinese;

/// 资源名称对照表文件名（位于 AppConfig.dataDir 下）。
/// 旧名 `mod_names.json` 仅用于升级迁移，见 [ModNameTable.load]。
const String kResourceNamesFileName = 'resource_names.json';
const String kLegacyResourceNamesFileName = 'mod_names.json';

/// 记录来源：用户手动指定，优先级最高，自动查询不得覆盖。
const String kModNameSourceUser = 'user';
/// 记录来源：MC百科在线反查。
const String kModNameSourceMcmod = 'mcmod';
/// 记录来源：Modrinth 项目信息。
const String kModNameSourceModrinth = 'modrinth';
/// 记录来源：随软件分发的 PCL WikiEntries 对照数据（优先级最低）。
const String kModNameSourceBuiltin = 'builtin';

/// 中文名归一化：繁转简 + 小写 + 去掉非中英文数字字符，供反向索引使用。
String normalizeChineseKey(String s) => toSimplifiedChinese(s)
    .toLowerCase()
    .replaceAll(RegExp(r'[^a-z0-9\u4e00-\u9fff]'), '');

/// 规范化 mod 文件名作为主键：去掉 .jar.disabled / .jar.disabled.N 后缀，
/// 统一小写（Windows 文件系统大小写不敏感，小写键更稳定）。
String normalizeModKey(String name) {
  var s = name.trim();
  s = s.replaceFirst(RegExp(r'\.disabled(\.\d+)?$', caseSensitive: false), '');
  return s.toLowerCase();
}

/// 文件名里典型的项目后缀噪音（加载器标记）；遇到含数字的 token 一律视为版本尾巴。
const Set<String> kModSlugNoiseTokens = <String>{
  'forge',
  'fabric',
  'neoforge',
  'quilt',
  'mc',
};

/// 从 mod 文件名提取可能的平台 slug 候选（长名优先）。
///
/// 用于让内置 WikiEntries 对照也能匹配本地已装 mod：
/// `jei-1.20.1-forge.jar` → ['jei', ...]；
/// `industrial-craft-2-1.20.1.jar` → ['industrial-craft', ...]。
/// 只做字符串处理，匹配优先级由调用方按返回顺序决定。
List<String> modSlugCandidates(String input) {
  var s = normalizeModKey(input);
  s = s.replaceFirst(RegExp(r'\.(jar|zip|litemod)$'), '');
  if (s.isEmpty) return const <String>[];
  final out = <String>{s};
  final tokens = s.split(RegExp(r'[-_]+')).where((t) => t.isNotEmpty).toList();
  final kept = <String>[];
  for (final token in tokens) {
    if (kModSlugNoiseTokens.contains(token)) continue;
    if (token.contains(RegExp(r'\d'))) break;
    kept.add(token);
  }
  for (var n = kept.length; n >= 1; n--) {
    out.add(kept.take(n).join('-'));
  }
  out.remove('');
  return out.toList();
}

/// 一个 mod 的身份与译名记录。
class ModNameRecord {
  /// 英文项目名（Modrinth title 或 jar 元数据名）。
  final String english;

  /// 中文译名（MC百科反查；为空表示只锁定身份、尚未拿到中文）。
  final String chinese;

  /// jar 内 modid（副键，用户改文件名后仍能匹配）。
  final String modId;

  /// 平台项目 slug（资源获取页副键，如 jei / sodium）。
  final String slug;

  /// 项目平台 id（modrinth / curseforge），仅作留存。
  final String projectId;

  /// 翻译前原版文件的 SHA1，用于回溯与更新检查。
  final String originalSha1;

  /// 记录来源（user / mcmod / modrinth）。
  final String source;

  /// 记录更新时间（毫秒时间戳）。
  final int updatedAt;

  const ModNameRecord({
    this.english = '',
    this.chinese = '',
    this.modId = '',
    this.slug = '',
    this.projectId = '',
    this.originalSha1 = '',
    this.source = kModNameSourceModrinth,
    this.updatedAt = 0,
  });

  Map<String, dynamic> toJson() => {
        'english': english,
        'chinese': chinese,
        'modId': modId,
        'slug': slug,
        'projectId': projectId,
        'originalSha1': originalSha1,
        'source': source,
        'updatedAt': updatedAt,
      };

  factory ModNameRecord.fromJson(Map<String, dynamic> j) => ModNameRecord(
        english: '${j['english'] ?? ''}',
        chinese: '${j['chinese'] ?? ''}',
        modId: '${j['modId'] ?? ''}',
        slug: '${j['slug'] ?? ''}',
        projectId: '${j['projectId'] ?? ''}',
        originalSha1: '${j['originalSha1'] ?? ''}',
        source: '${j['source'] ?? kModNameSourceModrinth}',
        updatedAt: (j['updatedAt'] as num?)?.toInt() ?? 0,
      );

  ModNameRecord copyWith({
    String? english,
    String? chinese,
    String? modId,
    String? slug,
    String? projectId,
    String? originalSha1,
    String? source,
    int? updatedAt,
  }) =>
      ModNameRecord(
        english: english ?? this.english,
        chinese: chinese ?? this.chinese,
        modId: modId ?? this.modId,
        slug: slug ?? this.slug,
        projectId: projectId ?? this.projectId,
        originalSha1: originalSha1 ?? this.originalSha1,
        source: source ?? this.source,
        updatedAt: updatedAt ?? this.updatedAt,
      );
}

/// mod 名称映射表。主键为规范化文件名，副键为 modId。
class ModNameTable {
  final Map<String, ModNameRecord> _byFile = <String, ModNameRecord>{};
  final Map<String, ModNameRecord> _byModId = <String, ModNameRecord>{};
  final Map<String, ModNameRecord> _bySlug = <String, ModNameRecord>{};
  final Map<String, ModNameRecord> _byChinese = <String, ModNameRecord>{};

  /// 已导入的内置对照数据版本（0 表示尚未导入）。
  int _builtinWikiVersion = 0;

  ModNameTable();

  int get length => _byFile.length;

  /// 已导入的内置对照数据版本。
  int get builtinWikiVersion => _builtinWikiVersion;

  /// 标记内置对照数据已导入，避免每次启动重复写盘。
  void markBuiltinImported(int version) {
    if (version > _builtinWikiVersion) _builtinWikiVersion = version;
  }

  /// 是否有任何记录（用于避免无谓写盘）。
  bool get isEmpty => _byFile.isEmpty;

  /// 按文件名查（规范化后），未命中 null。
  ModNameRecord? lookupByFileName(String fileName) =>
      _byFile[normalizeModKey(fileName)];

  /// 按 modId 查（不区分大小写），未命中 null。
  ModNameRecord? lookupByModId(String modId) =>
      modId.trim().isEmpty ? null : _byModId[modId.trim().toLowerCase()];

  /// 按平台项目 slug 查（不区分大小写），未命中 null。
  ModNameRecord? lookupBySlug(String slug) =>
      slug.trim().isEmpty ? null : _bySlug[slug.trim().toLowerCase()];

  /// 已装 mod 的中文名综合查询：文件名精确 → modId → 文件名提取的 slug。
  /// 任一步命中但中文为空时继续往下找，保证内置对照能补上只锁了身份的记录。
  ModNameRecord? lookupByFileNameOrSlug(String fileName, [String modId = '']) {
    final direct = lookupByFileName(fileName);
    if (direct != null && direct.chinese.isNotEmpty) return direct;
    final id = modId.trim().toLowerCase();
    if (id.isNotEmpty) {
      final byId = _byModId[id];
      if (byId != null && byId.chinese.isNotEmpty) return byId;
      final byIdSlug = _bySlug[id];
      if (byIdSlug != null && byIdSlug.chinese.isNotEmpty) return byIdSlug;
    }
    for (final slug in modSlugCandidates(fileName)) {
      final rec = _bySlug[slug];
      if (rec != null && rec.chinese.isNotEmpty) return rec;
    }
    return null;
  }

  /// 中文名 → 英文查询词（优先 slug）。用于中文检索离线命中。
  /// 先精确匹配，再做包含匹配；繁体输入会先归一化。
  String? lookupEnglishByChinese(String chinese) {
    final q = normalizeChineseKey(chinese);
    if (q.isEmpty) return null;
    final exact = _byChinese[q];
    if (exact != null) return _englishOf(exact);
    String? bestKey;
    for (final key in _byChinese.keys) {
      if (key.length < 2) continue;
      final contained = key.contains(q);
      // 查询词包含短别名时容易误命中（如「不存在的模组」里的「存在」），
      // 要求别名至少占查询词一半长度，避免给出无关结果。
      final containsKey = q.contains(key) && key.length * 2 >= q.length;
      if (!contained && !containsKey) continue;
      if (bestKey == null || key.length < bestKey.length) bestKey = key;
    }
    final best = bestKey == null ? null : _byChinese[bestKey];
    return best == null ? null : _englishOf(best);
  }

  String _englishOf(ModNameRecord r) =>
      r.slug.isNotEmpty ? r.slug : r.english;

  /// 资源获取页的记录键：平台 + 项目 id，避免与本地 mod 文件名撞键。
  String resourceKey(String platform, String id) =>
      'center:${platform.toLowerCase()}:${id.trim().toLowerCase()}';

  /// 资源获取页专用查询：先按平台 id，再按 slug 兜底。
  ModNameRecord? lookupResource(String platform, String id, [String slug = '']) =>
      lookupByFileName(resourceKey(platform, id)) ?? lookupBySlug(slug);

  /// 写入一条记录。规则：
  /// - 用户来源（[kModNameSourceUser]）永不自动覆盖；
  /// - 新记录为空的字段不覆盖已有值（避免在线查询失败把已有中文抹掉）；
  /// - 同一文件名下 modId 变化时清理旧副键，避免残留错误映射。
  void put(String fileName, ModNameRecord record) {
    final key = normalizeModKey(fileName);
    if (key.isEmpty) return;
    final now = record.updatedAt == 0
        ? DateTime.now().millisecondsSinceEpoch
        : record.updatedAt;
    final incoming = record.copyWith(updatedAt: now);
    final existing = _byFile[key];
    if (existing != null && existing.source == kModNameSourceUser) return;

    final merged = existing == null
        ? incoming
        : ModNameRecord(
            english: incoming.english.isNotEmpty
                ? incoming.english
                : existing.english,
            chinese: incoming.chinese.isNotEmpty
                ? incoming.chinese
                : existing.chinese,
            modId: incoming.modId.isNotEmpty ? incoming.modId : existing.modId,
            slug: incoming.slug.isNotEmpty ? incoming.slug : existing.slug,
            projectId: incoming.projectId.isNotEmpty
                ? incoming.projectId
                : existing.projectId,
            originalSha1: incoming.originalSha1.isNotEmpty
                ? incoming.originalSha1
                : existing.originalSha1,
            source: incoming.chinese.isNotEmpty
                ? incoming.source
                : existing.source,
            updatedAt: now,
          );
    if (existing != null &&
        existing.modId.isNotEmpty &&
        existing.modId.toLowerCase() != merged.modId.toLowerCase()) {
      _byModId.remove(existing.modId.toLowerCase());
    }
    if (existing != null &&
        existing.slug.isNotEmpty &&
        existing.slug.toLowerCase() != merged.slug.toLowerCase()) {
      _bySlug.remove(existing.slug.toLowerCase());
    }
    _byFile[key] = merged;
    if (merged.modId.isNotEmpty) {
      _byModId[merged.modId.toLowerCase()] = merged;
    }
    if (merged.slug.isNotEmpty) {
      _bySlug[merged.slug.toLowerCase()] = merged;
    }
    if (merged.chinese.isNotEmpty) {
      _byChinese.putIfAbsent(normalizeChineseKey(merged.chinese), () => merged);
    }
  }

  /// 批量写入，返回是否新增或更新过任意记录。
  bool putAll(Map<String, ModNameRecord> records) {
    var changed = false;
    for (final entry in records.entries) {
      final before = lookupByFileName(entry.key);
      put(entry.key, entry.value);
      final after = lookupByFileName(entry.key);
      if (before == null || after?.updatedAt != before.updatedAt) {
        changed = true;
      }
    }
    return changed;
  }

  Map<String, dynamic> toJson() => {
        'format': 1,
        if (_builtinWikiVersion > 0) 'builtinWiki': _builtinWikiVersion,
        'records': {
          for (final entry in _byFile.entries)
            entry.key: entry.value.toJson(),
        },
      };

  factory ModNameTable.fromJson(Map<String, dynamic> j) {
    final t = ModNameTable();
    t._builtinWikiVersion = (j['builtinWiki'] as num?)?.toInt() ?? 0;
    final raw = j['records'];
    if (raw is! Map) return t;
    for (final entry in raw.entries) {
      final k = '${entry.key}';
      if (k.isEmpty) continue;
      final v = entry.value;
      if (v is! Map) continue;
      t._byFile[k] = ModNameRecord.fromJson(Map<String, dynamic>.from(v));
    }
    for (final r in t._byFile.values) {
      if (r.modId.isNotEmpty) t._byModId[r.modId.toLowerCase()] = r;
      if (r.slug.isNotEmpty) t._bySlug[r.slug.toLowerCase()] = r;
      if (r.chinese.isNotEmpty) {
        t._byChinese.putIfAbsent(normalizeChineseKey(r.chinese), () => r);
      }
    }
    return t;
  }

  /// 由新路径推导旧版文件名路径；参数不是以 [kResourceNamesFileName] 结尾时返回 null。
  static String? _legacyPathFor(String path) {
    if (!path.endsWith(kResourceNamesFileName)) return null;
    return '${path.substring(0, path.length - kResourceNamesFileName.length)}'
        '$kLegacyResourceNamesFileName';
  }

  /// 从路径读取；文件不存在或内容损坏时静默返回空表，绝不阻断主流程。
  ///
  /// 兼容升级：新表尚不存在但旧版 `mod_names.json` 存在时读取旧表，后续任意
  /// 一次 [save] 都会写到新路径完成迁移；旧文件不删除，便于回退。
  static ModNameTable load(String path) {
    try {
      var f = File(path);
      if (!f.existsSync()) {
        final legacy = _legacyPathFor(path);
        if (legacy != null && File(legacy).existsSync()) {
          f = File(legacy);
        }
      }
      if (!f.existsSync()) return ModNameTable();
      final decoded = jsonDecode(f.readAsStringSync());
      if (decoded is! Map) return ModNameTable();
      return ModNameTable.fromJson(Map<String, dynamic>.from(decoded));
    } catch (_) {
      return ModNameTable();
    }
  }

  /// 原子写入（先写 .tmp 再 rename）；目录不存在时自动创建。
  /// 返回是否成功。
  bool save(String path) {
    try {
      final f = File(path);
      final parent = f.parent;
      if (!parent.existsSync()) parent.createSync(recursive: true);
      final tmp = File('$path.tmp');
      tmp.writeAsStringSync(jsonEncode(toJson()));
      tmp.renameSync(path);
      return true;
    } catch (_) {
      return false;
    }
  }
}
