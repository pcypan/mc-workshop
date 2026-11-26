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
/// 写入安全：本类可能被多个页面同时持有（资源获取页是长生命周期对象）。每个
/// 实例只记录自己真正改过的 key，[save] 写盘前重新读取磁盘最新表并合并，
/// 避免旧快照全量覆盖把别的入口刚写入的翻译前身份记录抹掉。
///
/// 纯 Dart（dart:io/dart:convert），便于脱离 UI 单测。
library;

import 'dart:convert';
import 'dart:io';

import 'zh_converter.dart' show toSimplifiedChinese;

/// 静态资源名称对照表（位于 AppConfig.dataDir 下）：内置 WikiEntries + MC百科
/// 爬取数据，由脚本离线生成；运行时只读，软件不会改写它。
const String kResourceNamesFileName = 'resource_names.json';

/// 动态 mod 名称表：翻译前哈希锁定、MOD 管理在线回写、用户手动译名都写这里。
/// 与静态表分开，避免每次翻译/回写都重写上万条对照数据。
const String kModsNameFileName = 'mods_name.json';

/// 在线缓存表：资源获取页联网查到的中文名缓存，运行期可写。
///
/// 与静态表 [kResourceNamesFileName] 分开：静态表由离线脚本生成、运行期只读，
/// 资源获取页的在线结果写进这张表，下次搜索零请求命中，也不会污染静态表。
const String kResourceNamesOnlineFileName = 'resource_names_online.json';

/// 旧名 `mod_names.json` 仅用于升级迁移，见 [ModNameTable.load]。
const String kLegacyResourceNamesFileName = 'mod_names.json';

/// 记录来源：用户手动指定，优先级最高，自动查询不得覆盖。
const String kModNameSourceUser = 'user';
/// 记录来源：MC百科在线反查。
const String kModNameSourceMcmod = 'mcmod';
/// 记录来源：Modrinth 项目信息。
const String kModNameSourceModrinth = 'modrinth';
/// 记录来源：随软件分发的 PCL WikiEntries 对照数据（优先级最低）。
const String kModNameSourceBuiltin = 'builtin';

/// 来源优先级：数字越大越可信。
///
/// 只有中文名会按优先级决定是否覆盖；其余身份字段一律「非空补全」。
/// 未知来源按 modrinth 处理，避免误把第三方记录当成最低优先级丢掉。
int sourcePriority(String source) => switch (source) {
      kModNameSourceUser => 4,
      kModNameSourceMcmod => 3,
      kModNameSourceModrinth => 2,
      kModNameSourceBuiltin => 1,
      _ => 2,
    };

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

  /// 本实例真正改动过的主键。[save] 只把这些记录合并回磁盘最新表。
  final Set<String> _dirtyKeys = <String>{};

  /// 已导入的内置对照数据版本（0 表示尚未导入）。
  int _builtinWikiVersion = 0;

  ModNameTable();

  int get length => _byFile.length;

  /// 全部记录（供本地模糊搜索遍历构建搜索项）。返回快照，修改请走 [put]。
  Iterable<ModNameRecord> get allRecords => _byFile.values;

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

  /// 写入一条记录，返回是否产生了实际变化。规则：
  /// - 用户来源（[kModNameSourceUser]）永不自动覆盖（除非新记录也是用户来源）；
  /// - 中文名按来源优先级覆盖，低优先级不能盖掉高优先级已有的中文；
  /// - 其余字段为空不覆盖已有值（避免在线查询失败把已有身份抹掉）；
  /// - 无实质变化时保留原 updatedAt，不标记为脏，避免无谓写盘；
  /// - 副键与中文反查索引在替换记录时同步更新，不留下指向旧对象的陈旧映射。
  bool put(String fileName, ModNameRecord record) {
    final key = normalizeModKey(fileName);
    if (key.isEmpty) return false;
    final now = record.updatedAt == 0
        ? DateTime.now().millisecondsSinceEpoch
        : record.updatedAt;
    final incoming = record.copyWith(updatedAt: now);
    final existing = _byFile[key];
    if (existing != null &&
        existing.source == kModNameSourceUser &&
        incoming.source != kModNameSourceUser) {
      return false;
    }

    final merged = existing == null ? incoming : _merge(existing, incoming);
    if (existing != null && !_recordChanged(existing, merged)) return false;

    if (existing != null) {
      _unregisterSecondary(_byModId, existing.modId, existing);
      _unregisterSecondary(_bySlug, existing.slug, existing);
      _unregisterChinese(existing.chinese, existing);
    }
    _byFile[key] = merged;
    _registerSecondary(_byModId, merged.modId, merged);
    _registerSecondary(_bySlug, merged.slug, merged);
    _registerChinese(merged);
    _dirtyKeys.add(key);
    return true;
  }

  /// 合并两条记录：身份字段非空补全，中文按来源优先级决定。
  ModNameRecord _merge(ModNameRecord existing, ModNameRecord incoming) {
    final canOverrideChinese = incoming.chinese.isNotEmpty &&
        (existing.chinese.isEmpty ||
            sourcePriority(incoming.source) >=
                sourcePriority(existing.source));
    return ModNameRecord(
      english:
          incoming.english.isNotEmpty ? incoming.english : existing.english,
      chinese: canOverrideChinese ? incoming.chinese : existing.chinese,
      modId: incoming.modId.isNotEmpty ? incoming.modId : existing.modId,
      slug: incoming.slug.isNotEmpty ? incoming.slug : existing.slug,
      projectId: incoming.projectId.isNotEmpty
          ? incoming.projectId
          : existing.projectId,
      originalSha1: incoming.originalSha1.isNotEmpty
          ? incoming.originalSha1
          : existing.originalSha1,
      source: canOverrideChinese ? incoming.source : existing.source,
      updatedAt: incoming.updatedAt,
    );
  }

  /// 比较除 updatedAt 外的实质字段，用于抑制「同样内容重复写盘」。
  bool _recordChanged(ModNameRecord a, ModNameRecord b) =>
      a.english != b.english ||
      a.chinese != b.chinese ||
      a.modId != b.modId ||
      a.slug != b.slug ||
      a.projectId != b.projectId ||
      a.originalSha1 != b.originalSha1 ||
      a.source != b.source;

  /// 副键注册：已有更高优先级记录时不抢占；同优先级允许新记录接管。
  void _registerSecondary(
    Map<String, ModNameRecord> index,
    String value,
    ModNameRecord record,
  ) {
    final key = value.trim().toLowerCase();
    if (key.isEmpty) return;
    final prev = index[key];
    if (prev == null ||
        sourcePriority(record.source) >= sourcePriority(prev.source)) {
      index[key] = record;
    }
  }

  /// 旧副键清理：只在索引仍指向被替换的旧记录时删除，避免误删其他记录的索引。
  void _unregisterSecondary(
    Map<String, ModNameRecord> index,
    String value,
    ModNameRecord oldRecord,
  ) {
    final key = value.trim().toLowerCase();
    if (key.isEmpty) return;
    if (identical(index[key], oldRecord)) index.remove(key);
  }

  /// 中文反查注册：已有更高优先级记录时保留原映射。
  void _registerChinese(ModNameRecord record) {
    if (record.chinese.isEmpty) return;
    final key = normalizeChineseKey(record.chinese);
    if (key.isEmpty) return;
    final prev = _byChinese[key];
    if (prev == null ||
        sourcePriority(record.source) >= sourcePriority(prev.source)) {
      _byChinese[key] = record;
    }
  }

  /// 中文反查清理：中文被改写后移除旧键，不再返回过期记录。
  void _unregisterChinese(String chinese, ModNameRecord oldRecord) {
    if (chinese.isEmpty) return;
    final key = normalizeChineseKey(chinese);
    if (key.isEmpty) return;
    if (identical(_byChinese[key], oldRecord)) _byChinese.remove(key);
  }

  /// 批量写入，返回是否新增或更新过任意记录。
  bool putAll(Map<String, ModNameRecord> records) {
    var changed = false;
    for (final entry in records.entries) {
      if (put(entry.key, entry.value)) changed = true;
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
      t._registerSecondary(t._byModId, r.modId, r);
      t._registerSecondary(t._bySlug, r.slug, r);
      t._registerChinese(r);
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
  ///
  /// 关键：写盘前重新读取磁盘最新表，只合并本实例改动过的 [_dirtyKeys]，
  /// 避免长生命周期页面用旧快照全量覆盖，抹掉翻译前身份锁定等并发写入。
  /// 写成功后把合并结果同步回本实例，后续查询不再使用陈旧数据。
  bool save(String path) {
    try {
      final fresh = ModNameTable.load(path);
      for (final key in _dirtyKeys) {
        final mine = _byFile[key];
        if (mine == null) continue;
        final disk = fresh._byFile[key];
        // 磁盘上的记录比本实例更新：说明别的入口刚写过，保留磁盘版本，
        // 防止旧快照把新写入的中文/身份字段倒退覆盖。updatedAt=0 视为未知时间。
        if (disk != null &&
            mine.updatedAt > 0 &&
            disk.updatedAt > mine.updatedAt) {
          continue;
        }
        fresh.put(key, mine);
      }
      if (_builtinWikiVersion > fresh._builtinWikiVersion) {
        fresh._builtinWikiVersion = _builtinWikiVersion;
      }

      final f = File(path);
      final parent = f.parent;
      if (!parent.existsSync()) parent.createSync(recursive: true);
      final tmp = File('$path.tmp');
      tmp.writeAsStringSync(jsonEncode(fresh.toJson()));
      tmp.renameSync(path);
      _adopt(fresh);
      _dirtyKeys.clear();
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 把磁盘合并结果接管为本实例数据，避免保存后继续用旧快照查表。
  void _adopt(ModNameTable other) {
    _byFile
      ..clear()
      ..addAll(other._byFile);
    _byModId
      ..clear()
      ..addAll(other._byModId);
    _bySlug
      ..clear()
      ..addAll(other._bySlug);
    _byChinese
      ..clear()
      ..addAll(other._byChinese);
    _builtinWikiVersion = other._builtinWikiVersion;
  }
}
