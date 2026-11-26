/// 资源获取页中文名的跨会话存储。
///
/// 复用 [ModNameTable]（userdata/mod_names.json）：资源项的键为
/// `center:<平台>:<项目 id>`，并以 slug 为副键。中文名查一次就落盘，
/// 下次离线直接命中；用户手动来源的记录永不覆盖。
library;

import 'mod_names.dart';

class ZhNameStore {
  ZhNameStore(this.path) : table = ModNameTable.load(path);

  /// mod_names.json 的完整路径。
  final String path;

  /// 底层映射表（供测试检视）。
  final ModNameTable table;

  bool _dirty = false;

  /// 查已有中文名；没有或为空时返回 null。
  String? lookup(String platform, String id, [String slug = '']) {
    final rec = table.lookupResource(platform, id, slug);
    if (rec == null || rec.chinese.isEmpty) return null;
    return rec.chinese;
  }

  /// 记住一条资源项的中文名。用户来源与已有更优数据不会被覆盖。
  void remember({
    required String platform,
    required String id,
    required String slug,
    required String english,
    required String chinese,
  }) {
    if (id.isEmpty || chinese.isEmpty) return;
    final existing = table.lookupResource(platform, id, slug);
    if (existing != null && existing.source == kModNameSourceUser) return;
    table.put(
      table.resourceKey(platform, id),
      ModNameRecord(
        english: english,
        chinese: chinese,
        slug: slug,
        projectId: id,
        source: kModNameSourceMcmod,
      ),
    );
    _dirty = true;
  }

  /// 有变更才写盘，避免每次搜索都造成磁盘 IO。
  /// 返回是否真的写入。
  bool save() {
    if (!_dirty) return false;
    _dirty = false;
    return table.save(path);
  }
}
