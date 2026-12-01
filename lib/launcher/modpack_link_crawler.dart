/// 整合包「更多」页：按分类抓取公开整合包链接 + 从 B站帖子提取网盘分享链接。
///
/// 四个来源：Modrinth / CurseForge（国内镜像）/ MC百科 / B站网盘分享，
/// 每个来源单独抓取、错误隔离：单个源失败或改版解析不出来时，其余源照常展示，
/// 并把该源的错误带给 UI 提示，不让一个站点的故障把整页变成空白。
///
/// 网盘分享来自 B站公开接口的两类帖子：
/// ① 视频帖 —— 搜索视频 → 读简介 → 提取网盘链接（带 10 分钟缓存）；
/// ② 专栏图文帖 —— 搜索文章 → 直接从摘要提取网盘链接（无需二次请求）。
/// 知乎 / 贴吧的公开搜索接口均需登录或触发安全验证，无法稳定抓取，故不接入。
/// 不依赖 MC百科，避免「网盘分类其实都是 MC百科资源」的问题。
///
/// 支持 1-based 分页（每页默认 20 条）：由调用方点分类 / 翻页时按需请求，
/// 不在页面打开时自动抓取。
library;

import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' show Response;

import '../core/http_client.dart' show newHttpClient;
import 'mcmod_center.dart' show searchMcmod;
import 'mod_center.dart'
    show CenterItem, CenterKind, CenterPlatform, CenterSort, searchCenter;

/// B站公开接口（无需登录，实测 2026-12-01 可用）。
const String _biliSearchApi =
    'https://api.bilibili.com/x/web-interface/search/type';
const String _biliViewApi = 'https://api.bilibili.com/x/web-interface/view';
// B站对请求头敏感：概率性返回 HTTP 412 或 HTTP 200 + code:-412（实测）。
// 带一个合法格式的 buvid3 cookie 后稳定通过；不要带 Origin（反而增加 412 概率）。
const Map<String, String> _biliHeaders = {
  'User-Agent':
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0 Safari/537.36',
  'Referer': 'https://www.bilibili.com/',
  'Accept': 'application/json, text/plain, */*',
  'Accept-Language': 'zh-CN,zh;q=0.9',
  'Cookie': 'buvid3=00000000-0000-0000-0000-000000000000infoc',
};
const String _biliKeyword = '我的世界 整合包 网盘';

/// 分类选项（UI 与爬虫共用，避免两处字符串漂移）。
const List<(String label, String key)> kModpackCategories = [
  ('全部', 'all'),
  ('Modrinth', 'modrinth'),
  ('CurseForge', 'curseforge'),
  ('MC百科', 'mcmod'),
  ('网盘', 'netdisk'),
];

/// 一条整合包链接（来源无关的统一展示模型）。
class ModpackLink {
  final String source; // modrinth / curseforge / mcmod / netdisk
  final String title;
  final String description;
  final String url;
  final int downloads;

  const ModpackLink({
    required this.source,
    required this.title,
    required this.description,
    required this.url,
    this.downloads = 0,
  });

  String get sourceLabel => switch (source) {
        'modrinth' => 'Modrinth',
        'curseforge' => 'CurseForge',
        'mcmod' => 'MC百科',
        'netdisk' => '网盘',
        _ => source,
      };
}

/// 单个源的抓取结果：条目 + 可选错误（错误隔离用）。
class ModpackSourceResult {
  final String source;
  final List<ModpackLink> links;
  final String? error;

  const ModpackSourceResult(this.source, this.links, [this.error]);
}

/// 整合包链接抓取结果。
class ModpackCrawlResult {
  final List<ModpackLink> links;
  final Map<String, String> errors; // source -> 友好提示

  /// 是否可能还有下一页（任一源本页返回满页即为 true）。
  final bool hasMore;

  const ModpackCrawlResult(this.links, this.errors, [this.hasMore = false]);

  bool get isEmpty => links.isEmpty;
}

/// 把 [CenterItem] 转成统一链接条目；无有效页面链接时返回 null。
ModpackLink? _fromCenterItem(CenterItem item) {
  final url = item.pageUrl.trim();
  if (url.isEmpty ||
      (!url.startsWith('http://') && !url.startsWith('https://'))) {
    return null;
  }
  final title = item.zhName?.trim().isNotEmpty == true
      ? item.zhName!.trim()
      : item.title.trim();
  return ModpackLink(
    source: item.platform,
    title: title.isEmpty ? '未命名整合包' : title,
    description: item.description.trim(),
    url: url,
    downloads: item.downloads,
  );
}

/// 抓取 Modrinth / CurseForge 热门整合包（无关键词，按下载量排序，支持页码）。
Future<ModpackSourceResult> _crawlPlatforms({
  required CenterPlatform platform,
  required int limit,
  required int page,
}) async {
  final source = switch (platform) {
    CenterPlatform.modrinth => 'modrinth',
    CenterPlatform.curseforge => 'curseforge',
    CenterPlatform.both => 'modrinth+curseforge',
    CenterPlatform.mcmod => 'mcmod',
  };
  try {
    final items = await searchCenter(
      '',
      kind: CenterKind.modpack,
      platform: platform,
      sort: CenterSort.downloads,
      limit: limit,
      page: page,
    );
    final out = <ModpackLink>[];
    for (final item in items) {
      final link = _fromCenterItem(item);
      if (link != null) out.add(link);
    }
    return ModpackSourceResult(source, out);
  } catch (e) {
    return ModpackSourceResult(source, const [], '$e');
  }
}

/// 抓取 MC百科整合包列表（搜索页，关键词「整合包」）。
///
/// 传入 [packsFuture] 时复用它的结果：与网盘提取共用一次搜索，
/// 避免 MC百科对同一关键词的两次请求触发「搜索太频繁」限流。
Future<ModpackSourceResult> _crawlMcmod({
  required int limit,
  required int page,
  Future<List<CenterItem>>? packsFuture,
}) async {
  try {
    final items = packsFuture ??
        searchMcmod(
          '整合包',
          kind: CenterKind.modpack,
          limit: limit,
          page: page,
        );
    final out = <ModpackLink>[];
    for (final item in await items) {
      final link = _fromCenterItem(item);
      if (link != null) out.add(link);
    }
    return ModpackSourceResult('mcmod', out);
  } catch (e) {
    return ModpackSourceResult('mcmod', const [], '$e');
  }
}

/// 公开网盘分享链接的域名 → 展示名。只认 http(s)，避免 javascript: 等注入。
const Map<String, String> kNetdiskHosts = {
  'pan.quark.cn': '夸克网盘',
  'pan.baidu.com': '百度网盘',
  'www.aliyundrive.com': '阿里云盘',
  'alipan.com': '阿里云盘',
  'www.123pan.com': '123 云盘',
  'www.123684.com': '123 云盘',
  'cloud.189.cn': '天翼云盘',
  'pan.xiaomucd.cn': '小木云盘',
  'pan.xunlei.com': '迅雷云盘',
  'share.weiyun.com': '微云',
};

/// 动态子域的网盘：蓝奏云（*.lanzou*.com）、123 云盘分享域（*.123865.com）。
String? _netdiskLabelForHost(String host) {
  final exact = kNetdiskHosts[host];
  if (exact != null) return exact;
  if (RegExp(r'(^|\.)lanzou[\w-]*\.com$').hasMatch(host)) return '蓝奏云';
  if (host.endsWith('.123865.com')) return '123 云盘';
  return null;
}

/// 清理 B站搜索结果标题里的高亮标签（`<em class="keyword">关键词</em>`）。
String cleanBiliTitle(String title) => title
    .replaceAll(RegExp(r'</?em[^>]*>', caseSensitive: false), '')
    .replaceAll('&amp;', '&')
    .replaceAll('&quot;', '"')
    .replaceAll('&#39;', "'")
    .trim();

/// 从一段 HTML 文本里提取公开网盘分享链接。
///
/// 规则：匹配 href="..." 或纯文本里的 http(s) URL，按 [kNetdiskHosts] 命中域名，
/// 去掉 HTML 转义与尾部标点，按 URL 去重。纯函数，便于 fixture 测试。
List<ModpackLink> extractNetdiskLinks(
  String html, {
  String title = '',
  String description = '',
}) {
  final out = <ModpackLink>[];
  final seen = <String>{};
  // 先解码常见 HTML 实体，避免 &amp; 破坏 query。
  final text = html
      .replaceAll('&amp;', '&')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>');
  final urlRe = RegExp(r'https?://[^\s<>)\]，。；]+', caseSensitive: false);
  for (final m in urlRe.allMatches(text)) {
    // 去掉 href="..." 带来的引号与尾部标点；URL 本身不含引号。
    var url = (m.group(0) ?? '').replaceAll(RegExp("[\"']"), '');
    url = url.replaceAll(RegExp(r'[，。；]+$'), '');
    Uri uri;
    try {
      uri = Uri.parse(url);
    } catch (_) {
      continue;
    }
    final host = uri.host.toLowerCase();
    final label = _netdiskLabelForHost(host);
    if (label == null) continue;
    // 部分 UP 主把「提取码:xxxx」直接粘在链接后面（被 URL 编码成 %E6%8F%90...），
    // 截断尾巴，提取码保留到描述里展示。
    var normalized = uri.toString();
    var extra = '';
    final tailMatch = RegExp(
      r'%E6%8F%90%E5%8F%96%E7%A0%81[:%](.+)$',
      caseSensitive: false,
    ).firstMatch(normalized);
    if (tailMatch != null) {
      // 专栏简介里可能出现畸形百分号编码，解码失败就丢弃提取码，保留干净链接。
      try {
        extra = Uri.decodeComponent(tailMatch.group(1) ?? '');
      } catch (_) {
        extra = '';
      }
      normalized = normalized.substring(0, tailMatch.start);
    }
    if (!seen.add(normalized)) continue;
    final baseDesc = description.isEmpty ? '$label分享链接' : description;
    out.add(ModpackLink(
      source: 'netdisk',
      title: title.isEmpty ? label : title,
      description: extra.isEmpty ? baseDesc : '$baseDesc · 提取码:$extra',
      url: normalized,
    ));
  }
  return out;
}

/// B站视频简介缓存：bvid → (缓存时间, 提取到的网盘链接)。
/// 10 分钟内复用，避免翻页/刷新反复请求同一批视频触发风控。
final Map<String, (DateTime, List<ModpackLink>)> _biliDescCache = {};

/// 清空 B站简介缓存（仅测试使用）。
void resetBilibiliCacheForTesting() => _biliDescCache.clear();

/// 搜索结果是否像整合包视频（避免把「整合包下载器教程」之类也算进去）。
bool _looksLikeModpackVideo(String text) {
  final s = text.toLowerCase();
  return s.contains('整合包') ||
      s.contains('模组包') ||
      s.contains('modpack') ||
      s.contains('懒人包');
}

/// 读单个 B站视频简介，提取网盘链接；带缓存与错误隔离。
Future<List<ModpackLink>> _netdiskLinksFromBiliVideo(
  Map<String, dynamic> video,
) async {
  final bvid = '${video['bvid'] ?? ''}';
  if (bvid.isEmpty) return const [];
  final cached = _biliDescCache[bvid];
  if (cached != null && DateTime.now().difference(cached.$1).inMinutes < 10) {
    return cached.$2;
  }
  try {
    final r = await _biliGet(Uri.parse('$_biliViewApi?bvid=$bvid'));
    if (r.statusCode != 200) return const [];
    final data = jsonDecode(utf8.decode(r.bodyBytes, allowMalformed: true));
    if (data is! Map || data['code'] != 0) return const [];
    final d = data['data'];
    if (d is! Map) return const [];
    final title = cleanBiliTitle('${video['title'] ?? d['title'] ?? ''}');
    final author = '${video['author'] ?? ''}';
    final links = extractNetdiskLinks(
      '${d['desc'] ?? ''}',
      title: title,
      description: author.isEmpty ? 'B站视频简介分享' : 'B站 @$author 分享',
    );
    _biliDescCache[bvid] = (DateTime.now(), links);
    return links;
  } catch (_) {
    // 单条视频失败静默跳过，其余视频照常提取。
    return const [];
  }
}

/// B站请求：概率性风控（HTTP 412 或 HTTP 200 内 code=-412），退避重试最多 3 次。
Future<Response> _biliGet(Uri uri) async {
  Response? last;
  for (var attempt = 0; attempt < 3; attempt++) {
    try {
      last = await newHttpClient()
          .get(uri, headers: _biliHeaders)
          .timeout(const Duration(seconds: 20));
      final body = utf8.decode(last.bodyBytes, allowMalformed: true);
      final blocked = last.statusCode == 412 ||
          (last.statusCode == 200 && body.contains('"code":-412'));
      if (!blocked) return last;
    } catch (_) {
      // 网络异常按风控同样处理，下面统一退避。
    }
    if (attempt < 2) {
      await Future<void>.delayed(Duration(milliseconds: 500 * (attempt + 1)));
    }
  }
  return last ?? Response('', 0);
}

/// 从一段 B站搜索结果里取出 result 列表；失败时返回 null。
List<dynamic>? _biliSearchResults(Response r, String what) {
  if (r.statusCode != 200) {
    throw StateError('B站搜索 HTTP ${r.statusCode}（$what，可能触发风控，请稍后重试）');
  }
  final data = jsonDecode(utf8.decode(r.bodyBytes, allowMalformed: true));
  if (data is! Map || data['code'] != 0) {
    throw StateError(
      'B站搜索接口异常（$what）：${data is Map ? data['message'] : '未知错误'}',
    );
  }
  final results = (data['data'] as Map?)?['result'];
  return results is List ? results : const [];
}

/// 从 B站专栏（图文帖）搜索结果里直接提取网盘链接。
///
/// 专栏搜索接口的 desc 字段就是文章正文摘要，网盘链接直接写在里面，
/// 无需再逐条请求详情，成本更低、更不容易触发风控。
Future<List<ModpackLink>> _netdiskLinksFromBiliArticles(
  List<dynamic> results,
) async {
  final out = <ModpackLink>[];
  final seen = <String>{};
  for (final item in results) {
    if (item is! Map<String, dynamic>) continue;
    final title = cleanBiliTitle('${item['title'] ?? ''}');
    final author = '${item['author'] ?? ''}';
    final desc = '${item['desc'] ?? ''}';
    final text = '$title $desc';
    if (!_looksLikeModpackVideo(text)) continue;
    final links = extractNetdiskLinks(
      desc,
      title: title,
      description: author.isEmpty ? 'B站专栏分享' : 'B站专栏 @$author 分享',
    );
    for (final link in links.take(3)) {
      if (seen.add(link.url)) out.add(link);
    }
  }
  return out;
}

/// 从 B站搜索 + 视频简介 / 专栏图文帖抓取网盘分享链接（独立来源，不依赖 MC百科）。
///
/// 两条搜索并行：① 视频搜索 → 过滤整合包相关 → 分批读简介（每批 5 条，批间短暂停顿
/// 降低风控概率）→ 提取网盘链接；② 专栏搜索 → 直接从 desc 摘要提取。
/// 两路结果合并去重，每条内容最多取 3 个链接，避免单个来源刷屏。
/// 单路失败不影响另一路：只有两路都失败才向 UI 报错。
Future<ModpackSourceResult> _crawlBilibiliNetdisk({
  required int limit,
  required int page,
  int batchSize = 5,
  Duration batchDelay = const Duration(milliseconds: 200),
}) async {
  Uri searchUri(String type) => Uri.parse('$_biliSearchApi?${Uri(
        queryParameters: {
          'search_type': type,
          'keyword': _biliKeyword,
          'page': '$page',
        },
      ).query}');

  final videoFuture = _biliGet(searchUri('video'));
  final articleFuture = _biliGet(searchUri('article'));
  final errors = <String>[];

  // 视频源
  final videoLinksFuture = () async {
    try {
      final results = _biliSearchResults(await videoFuture, '视频');
      if (results == null || results.isEmpty) return <ModpackLink>[];
      final videos = <Map<String, dynamic>>[];
      for (final item in results) {
        if (item is! Map<String, dynamic>) continue;
        if ('${item['bvid'] ?? ''}'.isEmpty) continue;
        final text = '${item['title'] ?? ''} ${item['description'] ?? ''}';
        if (_looksLikeModpackVideo(text)) videos.add(item);
      }
      final out = <ModpackLink>[];
      final seen = <String>{};
      for (var i = 0; i < videos.length && out.length < limit; i += batchSize) {
        final batch = videos.skip(i).take(batchSize).toList();
        final batchLinks = await Future.wait(
          batch.map(_netdiskLinksFromBiliVideo),
        );
        for (final links in batchLinks) {
          for (final link in links.take(3)) {
            if (seen.add(link.url)) out.add(link);
            if (out.length >= limit) break;
          }
          if (out.length >= limit) break;
        }
        if (i + batchSize < videos.length && batchDelay.inMilliseconds > 0) {
          await Future<void>.delayed(batchDelay);
        }
      }
      return out;
    } catch (e) {
      errors.add('视频：$e');
      return <ModpackLink>[];
    }
  }();

  // 专栏源
  final articleLinksFuture = () async {
    try {
      final results = _biliSearchResults(await articleFuture, '专栏');
      if (results == null || results.isEmpty) return <ModpackLink>[];
      return await _netdiskLinksFromBiliArticles(results);
    } catch (e) {
      errors.add('专栏：$e');
      return <ModpackLink>[];
    }
  }();

  try {
    final parts = await Future.wait([videoLinksFuture, articleLinksFuture]);
    final out = <ModpackLink>[];
    final seen = <String>{};
    for (final part in parts) {
      for (final link in part) {
        if (seen.add(link.url)) out.add(link);
        if (out.length >= limit) break;
      }
      if (out.length >= limit) break;
    }
    final error = errors.isEmpty ? null : errors.join('；');
    return ModpackSourceResult('netdisk', out.take(limit).toList(), error);
  } catch (e) {
    return ModpackSourceResult('netdisk', const [], '$e');
  }
}

/// 按分类聚合抓取整合包链接。
///
/// [category] 取 [kModpackCategories] 的 key：`all` / `modrinth` / `curseforge`
/// / `mcmod` / `netdisk`。[page] 为 1-based 页码，[pageSize] 每页条数。
/// 各源并行、错误隔离、按 URL 去重，并按下载量降序排列（网盘链接排在后面）。
///
/// [limit]、[includeMcmod]、[includeNetdisk] 为兼容旧调用/测试的可选参数。
Future<ModpackCrawlResult> crawlModpackLinks({
  String category = 'all',
  int page = 1,
  int pageSize = 20,
  int? limit,
  bool includeMcmod = true,
  bool includeNetdisk = true,
}) async {
  final size = limit ?? pageSize;
  final p = page < 1 ? 1 : page;

  final wantModrinth = category == 'all' || category == 'modrinth';
  final wantCurseforge = category == 'all' || category == 'curseforge';
  final wantMcmod = (category == 'all' || category == 'mcmod') && includeMcmod;
  final wantNetdisk = (category == 'all' || category == 'netdisk') && includeNetdisk;

  // MC百科搜索仅 mcmod 源使用；网盘源已改为 B站，不再依赖 MC百科。
  final mcmodPacksFuture = wantMcmod
      ? searchMcmod(
          '整合包',
          kind: CenterKind.modpack,
          limit: size,
          page: p,
        )
      : null;

  final futures = <Future<ModpackSourceResult>>[];
  if (wantModrinth || wantCurseforge) {
    futures.add(_crawlPlatforms(
      platform: category == 'modrinth'
          ? CenterPlatform.modrinth
          : category == 'curseforge'
              ? CenterPlatform.curseforge
              : CenterPlatform.both,
      limit: size,
      page: p,
    ));
  }
  if (wantMcmod && mcmodPacksFuture != null) {
    futures.add(_crawlMcmod(limit: size, page: p, packsFuture: mcmodPacksFuture));
  }
  if (wantNetdisk) {
    futures.add(_crawlBilibiliNetdisk(limit: size, page: p));
  }

  final results = await Future.wait(futures);

  final seen = <String>{};
  final links = <ModpackLink>[];
  final errors = <String, String>{};
  var hasMore = false;
  for (final res in results) {
    if (res.error != null && res.error!.trim().isNotEmpty) {
      errors[res.source] = res.error!;
    }
    if (res.links.length >= size) hasMore = true;
    for (final link in res.links) {
      if (seen.add(link.url)) links.add(link);
    }
  }
  // 平台链接按下载量降序；网盘链接无下载量排在后面（稳定排序保留原顺序）。
  links.sort((a, b) => b.downloads.compareTo(a.downloads));
  return ModpackCrawlResult(links.take(size).toList(), errors, hasMore);
}
