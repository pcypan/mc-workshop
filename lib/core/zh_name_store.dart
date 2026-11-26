/// 资源名称对照表的读写门面。
///
/// 现在有三张表，职责分开：
/// - 静态表 [kResourceNamesFileName]（内置 WikiEntries + MC百科爬取数据）：
///   只读，由脚本离线生成，软件运行期不改写，供资源获取页中文检索/显示，
///   也作为 MOD 管理页的动态表未命中时的兜底。
/// - 动态表 [kModsNameFileName]：翻译前哈希锁定、MOD 管理在线回写、用户译名，
///   运行期可写；用户来源记录永不自动覆盖。
/// - 在线缓存表 [kResourceNamesOnlineFileName]：资源获取页联网查到的中文名，
///   运行期可写，作为静态表未命中时的兜底，避免每次搜索都联网。
///
/// [ZhNameStore] 通过 [seedBuiltin] / [readOnly] 同时支持上述角色：
/// - 静态表：`ZhNameStore(staticPath, readOnly: true)`，不落盘、不回写；
///   首次加载时若尚未导入内置对照会补一次写入（仅此一次初始化写入）。
/// - 动态表 / 在线缓存表：`ZhNameStore(path, seedBuiltin: false)`，可 remember + save。
library;

import 'mod_names.dart';
import 'pcl_fuzzy_search.dart' show PclSearchEntry, pclEntryForRecord;
import 'resource_names_builtin.dart'
    show kBuiltinResourceVersion, parseBuiltinResourceNames;

class ZhNameStore {
  /// [seedBuiltin] 是否导入内置 WikiEntries（静态表需要，动态表不需要）。
  /// [readOnly] 只读模式下所有写入被吞掉，[save] 恒返回 false。
  ZhNameStore(
    this.path, {
    bool seedBuiltin = true,
    bool readOnly = false,
  })  : table = ModNameTable.load(path),
        // ignore: prefer_initializing_formals
        _seedBuiltin = seedBuiltin,
        // ignore: prefer_initializing_formals
        _readOnly = readOnly {
    if (_seedBuiltin) _importBuiltin();
  }

  /// 表文件的完整路径。
  final String path;

  /// 底层映射表（供测试检视）。
  final ModNameTable table;

  final bool _seedBuiltin;
  final bool _readOnly;

  bool _dirty = false;

  /// PCL 模糊搜索项的缓存。静态表运行期只读，构建一次后永久复用；
  /// 动态表/在线缓存表有写入时失效重建，见 [_invalidateSearchEntries]。
  List<PclSearchEntry<ModNameRecord>>? _searchEntriesCache;

  /// 是否只读（资源获取页用静态表时为 true）。
  bool get readOnly => _readOnly;

  /// 供 PCL 模糊搜索使用的搜索项，懒构建 + 缓存。
  ///
  /// 构建一次约需遍历全表并做繁简转换（3 万条约 80ms），缓存后每次搜索
  /// 只需打分排序（约 57ms），不再为每次输入重建搜索项。表内容变化时
  /// [putRecord] / [remember] 会调用 [_invalidateSearchEntries]。
  List<PclSearchEntry<ModNameRecord>> get searchEntries {
    final cached = _searchEntriesCache;
    if (cached != null) return cached;
    final entries = <PclSearchEntry<ModNameRecord>>[];
    final seen = <String>{};
    for (final rec in table.allRecords) {
      if (rec.chinese.isEmpty) continue;
      final key = rec.slug.isNotEmpty
          ? rec.slug.toLowerCase()
          : '${rec.english.toLowerCase()}|${rec.chinese}';
      if (!seen.add(key)) continue;
      entries.add(pclEntryForRecord(rec));
    }
    _searchEntriesCache = entries;
    return entries;
  }

  void _invalidateSearchEntries() => _searchEntriesCache = null;

  /// 首次加载时把内置对照写入文件。
  ///
  /// 内置数据是 PCL WikiEntries + MC百科全量爬取数据的合并结果，随软件分发；
  /// 新用户首次启动即写入全量 3 万多条，老用户升级时按版本号补缺。
  /// 已有记录（尤其用户手动来源）一律不动。动态表 seedBuiltin=false，不进这里。
  void _importBuiltin() {
    if (table.builtinWikiVersion >= kBuiltinResourceVersion) return;
    final builtin = parseBuiltinResourceNames();
    var added = false;
    for (final entry in builtin.entries) {
      if (table.lookupByFileName(entry.key) != null) continue;
      if (table.put(entry.key, entry.value)) added = true;
    }
    table.markBuiltinImported(kBuiltinResourceVersion);
    // 版本标记必须落盘：即使记录全部已存在（added=false），也要写一次，
    // 否则每次启动都重新解析内置数据。这是静态表唯一的初始化写入。
    _dirty = true;
    if (added) _invalidateSearchEntries();
  }

  /// 中文名反查英文查询词（优先 slug），供中文检索离线命中。
  String? lookupEnglishByChinese(String chinese) =>
      table.lookupEnglishByChinese(chinese);

  /// 查已有中文名；没有或为空时返回 null。
  String? lookup(String platform, String id, [String slug = '']) {
    final rec = table.lookupResource(platform, id, slug);
    if (rec == null || rec.chinese.isEmpty) return null;
    return rec.chinese;
  }

  /// 写入一条 mod 记录（MOD 管理页在线回写、测试用）。返回是否有实际变化。
  /// 只读模式直接拒绝；有变化时置脏，[save] 才会落盘。
  bool putRecord(String key, ModNameRecord record) {
    if (_readOnly) return false;
    final changed = table.put(key, record);
    if (changed) {
      _dirty = true;
      _invalidateSearchEntries();
    }
    return changed;
  }

  /// 记住一条资源项的中文名。只读模式直接吞掉（资源获取页在线结果不落盘）。
  /// 用户来源与已有更优数据不会被覆盖。
  void remember({
    required String platform,
    required String id,
    required String slug,
    required String english,
    required String chinese,
  }) {
    if (_readOnly) return;
    if (id.isEmpty || chinese.isEmpty) return;
    final existing = table.lookupResource(platform, id, slug);
    if (existing != null && existing.source == kModNameSourceUser) return;
    if (table.put(
      table.resourceKey(platform, id),
      ModNameRecord(
        english: english,
        chinese: chinese,
        slug: slug,
        projectId: id,
        source: kModNameSourceMcmod,
      ),
    )) {
      _dirty = true;
      _invalidateSearchEntries();
    }
  }

  /// 有变更才写盘，避免每次搜索都造成磁盘 IO。
  ///
  /// 只读模式只拦业务回写（[remember]），不拦首次内置对照的初始化落盘：
  /// 静态表由离线脚本生成，但脚本没跑过时需要先补一次内置对照，之后
  /// builtinWikiVersion 达标即不再有变更，运行期内容保持固定。
  bool save() {
    if (!_dirty) return false;
    _dirty = false;
    return table.save(path);
  }
}
