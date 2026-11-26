/// 下载结果的中文名对照：用 MC百科的中文检索给英文资源名补一列中文名。
///
/// 设计要点：
/// - MC百科是资料站、下载要过验证码，这里只借它的**中文检索**做名称对照；
///   真正下载仍走 Modrinth / CurseForge，或跳 MC百科网页。
/// - 搜索失败、无匹配都不影响原结果，只是不显示中文名。
/// - 会话内缓存 + 限量查询（默认前 8 条），避免给百科站造成压力。
library;

import 'dart:convert';

import 'package:flutter/foundation.dart' show visibleForTesting;

import '../core/data_source.dart' show DataSourceParseException;
import '../core/http_client.dart' show newHttpClient;
import '../core/mod_names.dart' show ModNameRecord;
import '../core/pcl_fuzzy_search.dart'
    show PclSearchEntry, pclBuildEnglishKeyword, pclSearch;
import '../core/zh_converter.dart' show toSimplifiedChinese;
import '../core/zh_name_store.dart' show ZhNameStore;
import 'mcmod_center.dart'
    show McmodHit, parseMcmodSearchHtml, searchMcmod, stripMarkup;
import 'mod_center.dart' show CenterItem, CenterKind;

const _searchApi = 'https://search.mcmod.cn/s';
const _ua = {
  'User-Agent':
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0 Safari/537.36',
  'Accept-Language': 'zh-CN,zh;q=0.9',
};

/// 会话内缓存：查询词（规范化）→ 中文名；查不到也缓存空串避免重复请求。
final Map<String, String> _cache = <String, String>{};

/// MC百科搜索页地址（结果行「MC百科 ↗」跳转用）。
String mcmodSearchUrl(String query) =>
    '$_searchApi?${Uri(queryParameters: {'key': query.trim(), 'filter': '0'}).query}';

/// 是否含汉字。
bool hasChinese(String s) => RegExp(r'[\u4e00-\u9fff]').hasMatch(s);

/// 搜索词是否需要先做中文→英文解析。
bool needsChineseResolution(String query) => hasChinese(query);

const _englishStopwords = <String>{
  'mc', 'minecraft', 'mod', 'mods', 'pack', 'resource', 'resources',
  'shader', 'shaders', 'data', 'datapack', 'the', 'for', 'and', 'of',
  'a', 'an', 'with', 'by', 'wiki', '百科', '中文', '模组', '整合包',
};

/// 从括号完整英文名里剔除的噪音词：它们通常是版本/平台/非官方标记，
/// 去掉后同一本体在不同条目里的英文名才能归并投票。
const _englishNoiseWords = <String>{
  'unofficial', 'official', 'fabric', 'forge', 'neoforge', 'quilt',
  'port', 'ported', 'reborn', 'remake', 'rewrite', 'redux', 'edition',
  'version', 'light', 'lite', 'plus', 'retro', 'legacy',
};

/// 从 MC百科中文标题里提取「用于海外搜索的英文关键词」。
///
/// MC百科标题常见写法：`[JEI] JEI物品管理器 (Just Enough Items)`。
/// 优先级（实测 Modrinth/CurseForge 命中率）：
/// 1. **圆括号里的完整英文名**（Just Enough Items / The Twilight Forest）——
///    最接近海外平台的真实项目名，命中率最高，且不受搜索结果排序波动影响；
/// 2. **方括号缩写**（JEI / EMI）——不少缩写恰好等于 slug，但像 TF 这类缩写
///    会搜出一堆无关结果，故仅在无完整英文名时兜底；
/// 3. 标题里的英文 token（出现次数最多者）。
///
/// 返回 (关键词, 可信度)：可信度用于投票时打破平手，完整英文名 > 缩写 > token。
(String, int)? extractEnglishName(String title) {
  final bracket = RegExp(r'\[([A-Za-z][A-Za-z0-9_-]{1,})\]')
      .firstMatch(title)?.group(1);

  // 实测规律：MC百科方括号里的缩写就是该 Mod 的通用代号，多数直接等于
  // Modrinth/CurseForge 的 slug（JEI / AoA3 / TC4 / Mekanism…），命中率最高、
  // 且不受搜索结果排序波动影响，因此作为首选。
  // 仅当缩写过短（≤2 字符，如 TF/IE，搜出来全是无关结果）时，才退回
  // 圆括号里的完整英文名（The Twilight Forest / Immersive Engineering）。
  if (bracket != null &&
      bracket.length >= 3 &&
      !_englishStopwords.contains(bracket.toLowerCase())) {
    return (bracket, 3);
  }

  for (final m in RegExp(r'\(([^)]*)\)').allMatches(title)) {
    var inner = (m.group(1) ?? '').split(':').first;
    // 正则允许空格，所以 "The Twilight Forest Unofficial" 会作为整串匹配；
    // 需再按空白拆词，剔除"非官方/移植/版型"等噪音，让同一主体的多个候选
    // 归并到同一关键词投票（否则主名被后缀分票，选出搜不准的尾巴名）。
    inner = RegExp(r'[A-Za-z][A-Za-z0-9 ._'"'"'-]{1,}')
        .allMatches(inner)
        .expand((e) => e.group(0)!.split(RegExp(r'\s+')))
        .map((e) => e.trim())
        .where((s) =>
            s.length >= 2 && !_englishNoiseWords.contains(s.toLowerCase()))
        .join(' ')
        .trim();
    if (inner.length >= 4 && !hasChinese(inner)) {
      if (inner.contains(' ')) {
        // 带 [缩写] 的行是本体的概率远高于无括号的附属 Mod，给更高权重，
        // 让「暮色森林」的 [TF] The Twilight Forest 压过 Twilight Delight 等附属。
        return (inner, bracket != null ? 4 : 2);
      }
      // 单个完整英文词（「机械动力 (Create)」「飞轮 (Flywheel)」）：
      // 无方括号缩写时它是本行唯一可信关键词，按完整英文名给 2 分，
      // 避免落到下面 token 统计后被附属 Mod 的缩写（如 CBC）压过。
      if (bracket == null) return (inner, 2);
    }
  }
  // 缩写过短但无完整英文名可用时，仍返回缩写（总比取无关 token 强）。
  if (bracket != null && !_englishStopwords.contains(bracket.toLowerCase())) {
    return (bracket, 2);
  }
  // 3) 标题里出现次数最多的英文 token。
  final tokens = RegExp(r'[A-Za-z][A-Za-z0-9_-]{1,}')
      .allMatches(title)
      .map((m) => m.group(0)!)
      .where((t) => !_englishStopwords.contains(t.toLowerCase()))
      .toList();
  if (tokens.isEmpty) return null;
  final counts = <String, int>{};
  for (final t in tokens) {
    final k = t.toLowerCase();
    counts[k] = (counts[k] ?? 0) + 1;
  }
  var maxCount = 0;
  for (final n in counts.values) {
    if (n > maxCount) maxCount = n;
  }
  return (tokens.firstWhere((t) => counts[t.toLowerCase()] == maxCount), 1);
}

/// 中文检索的解析结果：[english] 用于继续搜 Modrinth/CurseForge，
/// [items] 是 MC百科的中文结果（可直接展示，点击跳网页下载）。
class ChineseQueryResolution {
  const ChineseQueryResolution({
    required this.english,
    this.items = const [],
    this.notice = '',
    this.fromLocal = false,
  });

  final String english;
  final List<CenterItem> items;

  /// 英文关键词是否来自本地 resource_names.json（离线命中）。
  final bool fromLocal;

  /// 解析过程中的可提示状态（如 MC百科限流），供 UI 告知用户为什么
  /// 结果可能偏少，而不是让用户误以为"资源凭空消失"。
  final String notice;
}

/// 从 MC百科候选标题里投票选出英文资源名（纯函数，便于测试）。
///
/// 同一英文词在多条命中里出现得越多越可信；平手时保留最先出现的，
/// 避免标题顺序抖动导致解析结果变化。
///
/// [query] 可选：原始查询词，用于对候选做相关性加权。历史 bug：搜「JEI」
/// 时 JEI / JECh / JER 都是 3 分，词典序让 JECh 胜出；搜「机械动力」时
/// 附属 Mod 缩写 CBC 累加压过本体 Create。传入查询词后，与查询词直接
/// 匹配的候选会获得显著加权，避免"解析出一个相关但错误的项目名"。
String pickEnglishKeyword(Iterable<String> titles, {String query = ''}) {
  // 分数 = 单次可信度累加；可信度：完整英文名 4 > 缩写 3 > 完整英文名(无缩写) 2 > token 1。
  final scores = <String, int>{};
  // 记录每个关键词首次出现时的原文（保持英文大小写与原始形态），
  // 同时利用 Map 的插入顺序作为「平手时取最先出现」的稳定依据。
  final originals = <String, String>{};
  final q = query.trim();
  final qLower = q.toLowerCase();
  final compactQ = q.replaceAll(RegExp(r'\s+'), '');
  for (final title in titles) {
    final extracted = extractEnglishName(title);
    if (extracted == null) continue;
    final (en, confidence) = extracted;
    final k = en.toLowerCase();
    var score = confidence;
    if (q.isNotEmpty) {
      if (k == qLower) {
        // 查询词本身就是这个英文名（搜 JEI / Create）——最强信号。
        score += 12;
      } else if (hasChinese(q)) {
        // 中文查询：标题以查询词开头（"机械动力 (Create)"）说明是本体的概率
        // 远高于只是简介里出现的附属 Mod，给强加权。
        final compactTitle = title.replaceAll(RegExp(r'\s+'), '');
        if (compactTitle.startsWith(compactQ)) {
          score += 6;
        } else if (compactTitle.contains(compactQ)) {
          score += 3;
        }
      } else if (k.contains(qLower) || qLower.contains(k)) {
        // 英文查询但词不完全相等（如 Create vs Create Crafts）：弱加权。
        score += 4;
      }
    }
    scores[k] = (scores[k] ?? 0) + score;
    originals.putIfAbsent(k, () => en);
  }
  if (scores.isEmpty) return '';
  // 决胜键与传入顺序完全无关：先比分数，再比词典序（稳定、可复现）。
  // 这样同一批候选即使 MC百科排序抖动，也永远选出同一个词，不再漂移。
  final winner = scores.entries.reduce((a, b) {
    if (b.value != a.value) return b.value > a.value ? b : a;
    return b.key.compareTo(a.key) < 0 ? b : a; // 词典序小者胜
  });
  return originals[winner.key]!;
}

/// 用 MC百科把中文名解析成英文资源名，并保留中文结果。
/// 解析失败时返回空英文词，调用方会退回原词搜索。
///
/// 关键：MC百科搜索页（`/s?filter=0|1`）的结果几乎全是 Mod 条目
/// （`/class/<id>.html`），整合包条目（`/modpack/<id>.html`）命中数为 0。
/// 若按 `kind: modpack` 过滤，候选会被全部丢弃、英文永远解析不出来
/// ——这正是「搜整合包时中文检索解析失败」的根因。
/// 因此解析英文时统一按 Mod 分类取候选；仅展示结果时按原分类过滤：
/// 整合包场景下 MC百科本就没有对应条目，展示为空属正常，不影响海外搜索。
/// 用 PCL 风格模糊匹配从本地译名库解析中文查询词。
///
/// 合并所有传入 store 的全部记录（静态表 + 在线缓存表），按 PCL
/// `SearchSimilarity` 算加权相似度，完全匹配优先、相似度降序取 top，
/// 最后拼成英文关键词。没有有效结果时返回空串，调用方照旧联网。
@visibleForTesting
String resolveChineseFuzzy(String query, List<ZhNameStore?> stores) {
  if (query.trim().isEmpty) return '';
  final entries = <PclSearchEntry<ModNameRecord>>[];
  final seen = <String>{};
  for (final store in stores) {
    if (store == null) continue;
    // 搜索项由 store 懒构建并缓存：静态表运行期只读，只构建一次；
    // 每次搜索不再重复遍历全表 + 繁简转换（实测省去约 84ms）。
    for (final entry in store.searchEntries) {
      final rec = entry.item;
      // 两张表可能有相同 slug 的记录，跨表去重避免同一项目被拼两次。
      final key = rec.slug.isNotEmpty
          ? rec.slug.toLowerCase()
          : '${rec.english.toLowerCase()}|${rec.chinese}';
      if (!seen.add(key)) continue;
      entries.add(entry);
    }
  }
  if (entries.isEmpty) return '';
  // PCL 默认阈值 0.1 对中文长查询太松：实测「zzz不存在的模组qqq」也能凑到
  // 0.18 分并拼出无关英文词。真实命中通常在 1.5 以上（如
  // 「JEI物品管理器pro」→ 3.0），这里抬到 0.6，宁可少命中也不解析错。
  final results = pclSearch(
    entries,
    toSimplifiedChinese(query),
    minBlurSimilarity: 0.6,
  );
  return pclBuildEnglishKeyword(results);
}

Future<ChineseQueryResolution> resolveChineseQuery(
  String query, {
  CenterKind kind = CenterKind.mod,
  int limit = 8,
  ZhNameStore? store,
  ZhNameStore? cacheStore,
}) async {
  // 本地译名表优先：内置 WikiEntries 对照 + 历次联网回写，离线也能解析。
  final localEnglish = store?.lookupEnglishByChinese(query);
  if (localEnglish != null && localEnglish.isNotEmpty) {
    return ChineseQueryResolution(english: localEnglish, fromLocal: true);
  }
  // 静态表未命中再查在线缓存表：联网查过的中文仍可离线反查英文。
  final cacheEnglish = cacheStore?.lookupEnglishByChinese(query);
  if (cacheEnglish != null && cacheEnglish.isNotEmpty) {
    return ChineseQueryResolution(english: cacheEnglish, fromLocal: true);
  }
  // 精确反查都没命中：用 PCL 风格的模糊匹配在本地译名库里再找一次。
  // 合并静态表 + 缓存表的全部记录，按相似度取 top 并拼成英文关键词，
  // 命中即零请求；拼不出有效词时照旧联网。
  final fuzzyEnglish = resolveChineseFuzzy(query, [store, cacheStore]);
  if (fuzzyEnglish.isNotEmpty) {
    return ChineseQueryResolution(english: fuzzyEnglish, fromLocal: true);
  }
  try {
    final candidates = await searchMcmod(
      toSimplifiedChinese(query),
      kind: CenterKind.mod,
      limit: limit,
    );
    final english = pickEnglishKeyword(
      candidates.map((e) => e.title),
      query: query,
    );
    final items = kind == CenterKind.modpack
        ? const <CenterItem>[]
        : candidates;
    return ChineseQueryResolution(english: english, items: items);
  } on DataSourceParseException catch (e) {
    // 限流/改版不能静默当成"解析失败"：把原因带出去，UI 才能解释
    // 为什么中文检索这次没有列出 MC百科结果、海外结果也可能偏少。
    return ChineseQueryResolution(english: '', notice: e.uiMessage);
  } catch (_) {
    return const ChineseQueryResolution(english: '');
  }
}

String _norm(String s) => toSimplifiedChinese(s)
    .toLowerCase()
    .replaceAll(RegExp(r'[^a-z0-9\u4e00-\u9fff]'), '');

/// 从 MC百科命中里挑最贴合的中文名。
///
/// 优先「标题含查询词」的中文标题；MC百科常见格式是 `[JEI] JEI物品管理器`，
/// 英文缩写与中文名同处一行，正好拿来对照。都没有就取第一条中文标题。
String? pickZhName(List<McmodHit> hits, String query) {
  final q = _norm(query);
  if (q.isEmpty) return null;
  final chinese = hits.where((h) => hasChinese(h.title)).toList();
  if (chinese.isEmpty) return null;
  for (final h in chinese) {
    final t = _norm(h.title);
    if (t.contains(q) || q.contains(t)) return h.title;
  }
  return chinese.first.title;
}

/// 用资源名向 MC百科查一次中文名（带缓存）。
Future<String?> _lookupOne(String query) async {
  final key = _norm(query);
  if (key.isEmpty) return null;
  if (_cache.containsKey(key)) {
    final hit = _cache[key]!;
    return hit.isEmpty ? null : hit;
  }
  final uri = Uri.parse(mcmodSearchUrl(toSimplifiedChinese(query)));
  final r = await newHttpClient()
      .get(uri, headers: _ua)
      .timeout(const Duration(seconds: 8));
  if (r.statusCode != 200) return null;
  final html = utf8.decode(r.bodyBytes, allowMalformed: true);
  final zh = pickZhName(parseMcmodSearchHtml(html), query);
  _cache[key] = zh ?? '';
  return zh;
}

/// 批量反查：只查前 [limit] 条，低并发 + 批间间隔，失败静默跳过。
/// 返回 `platform:id → 中文名` 的映射。
///
/// [store] 为只读静态表（内置 WikiEntries + 离线爬取数据），[cacheStore] 为可写
/// 的在线缓存表。查询先查静态表、再查缓存表，都未命中才联网；查到的中文写入
/// 缓存表并落盘，跨会话保留（用户来源记录不会被覆盖），不污染静态表。
///
/// MC百科对高频请求返回「搜索太频繁」限流页。批量反查是主要触发源，
/// 因此并发从 4 降到 2、批间隔 350ms、默认只查 6 条——中文名对照是锦上
/// 添花，绝不能因为抢额度反而让主搜索拿不到结果。
Future<Map<String, String>> lookupMcmodZhNames(
  List<CenterItem> items, {
  int limit = 6,
  ZhNameStore? store,
  ZhNameStore? cacheStore,
}) async {
  final out = <String, String>{};
  final pending = <CenterItem>[];
  for (final it in items) {
    if (it.platform == 'mcmod' || it.zhName != null) continue;
    // 先查静态表，未命中再查在线缓存表；两张表都没有才进联网队列。
    var cached = store?.lookup(it.platform, it.id, it.slug);
    if ((cached == null || cached.isEmpty) && cacheStore != null) {
      cached = cacheStore.lookup(it.platform, it.id, it.slug);
    }
    if (cached != null && cached.isNotEmpty) {
      out['${it.platform}:${it.id}'] = cached;
    } else {
      pending.add(it);
    }
  }
  final targets = pending.take(limit).toList();
  for (var start = 0; start < targets.length; start += 2) {
    if (start > 0) {
      await Future<void>.delayed(const Duration(milliseconds: 350));
    }
    final batch = targets.skip(start).take(2).toList();
    final results = await Future.wait(
      batch.map((it) async {
        final query = it.slug.isNotEmpty ? it.slug : it.title;
        try {
          return await _lookupOne(query);
        } catch (_) {
          return null;
        }
      }),
    );
    for (var i = 0; i < batch.length; i++) {
      final zh = results[i];
      if (zh == null || zh.isEmpty) continue;
      final it = batch[i];
      out['${it.platform}:${it.id}'] = zh;
      // 联网结果写在线缓存表，不碰只读静态表；下次搜索零请求命中。
      cacheStore?.remember(
        platform: it.platform,
        id: it.id,
        slug: it.slug,
        english: it.title,
        chinese: zh,
      );
    }
  }
  cacheStore?.save();
  return out;
}

/// 给「版本管理实例」的 mods 列表查中文名：输入 mod 英文名（可能带版本/
/// 加载器等噪音），返回 `英文名 → 中文名` 映射。带会话缓存、限量、低并发，
/// 失败静默跳过——中文名只是锦上添花，绝不能拖慢或阻断模组列表展示。
///
/// 与 [lookupMcmodZhNames] 的区别：那个面向下载中心 CenterItem，这个面向
/// 本地已装 mod 的名字字符串，查询词会先做噪音清理（见 [cleanModQuery]）。
Future<Map<String, String>> lookupModZhNames(
  Iterable<String> names, {
  int limit = 12,
}) async {
  final targets = <String>[];
  final seen = <String>{};
  for (final raw in names) {
    final q = cleanModQuery(raw);
    if (q.isEmpty || !seen.add(q.toLowerCase())) continue;
    targets.add(q);
  }
  final picked = targets.take(limit).toList();
  final out = <String, String>{};
  for (var start = 0; start < picked.length; start += 2) {
    if (start > 0) {
      await Future<void>.delayed(const Duration(milliseconds: 300));
    }
    final batch = picked.skip(start).take(2).toList();
    final results = await Future.wait(
      batch.map((q) async {
        try {
          return await _lookupOne(q);
        } catch (_) {
          return null;
        }
      }),
    );
    for (var i = 0; i < batch.length; i++) {
      final zh = results[i];
      if (zh != null && zh.isNotEmpty) out[batch[i]] = zh;
    }
  }
  return out;
}

/// 从 mod 元数据名里清出适合检索的查询词。
/// "JEI (Just Enough Items)" → "JEI"；"Sodium (Fabric)" → "Sodium"。
///
/// 公开供「翻译前锁定 mod 身份」复用：Modrinth title 也要先清理再查 MC百科。
String cleanModQuery(String name) {
  var s = name.trim();
  // 已有中文名无须再查。
  if (hasChinese(s)) return '';
  // 括号及其内容（常是完整英文名或加载器），保留括号前的短名作为查询词
  // ——MC百科搜索对短代号（JEI / EMI）命中更稳。
  final paren = s.indexOf('(');
  if (paren > 0) s = s.substring(0, paren).trim();
  // 去掉版本号尾巴与常见修饰。
  s = s.replaceFirst(RegExp(r'\s+v?\d+(\.\d+)*.*$'), '').trim();
  if (_englishStopwords.contains(s.toLowerCase())) return '';
  return s;
}

/// 便于测试注入缓存（避免联网）。
@visibleForTesting
void cacheZhNameForTest(String query, String zhName) =>
    _cache[_norm(query)] = zhName;

/// 便于测试清空缓存。
@visibleForTesting
void clearZhNameCacheForTest() => _cache.clear();

/// 测试用的纯解析入口：从 MC百科搜索 HTML 里提取中文名。
@visibleForTesting
String? pickZhNameFromHtml(String html, String query) =>
    pickZhName(parseMcmodSearchHtml(html), stripMarkup(query));
