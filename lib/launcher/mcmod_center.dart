/// MC百科（mcmod.cn）中文检索来源。
///
/// mcmod.cn 是资料/百科站，不是可程序化下载的 API：它的下载接口
/// `/action/doDownload/` 需要 token + 图形验证码，无法直连下载文件。
/// 因此本模块只做「中文检索 + 版本资料」，下载时跳转 MC百科网页，
/// 由用户在网页上过验证码完成下载。
///
/// - 搜索：`https://search.mcmod.cn/s?key=词&filter=0&page=N`
/// - Mod 结果：结果项链接 `/class/数字.html`
/// - 整合包结果：结果项链接 `/modpack/数字.html`
/// - 下载页：`https://www.mcmod.cn/download/<classId>.html`（含版本表）
/// - 整合包下载页：`https://www.mcmod.cn/modpack/<id>.html`
library;

import 'dart:convert';

import '../core/data_source.dart'
    show
        DataSourceParseException,
        SourceId,
        isMcmodRateLimited,
        looksLikeMcmodSearchPage;
import '../core/http_client.dart' show newHttpClient;
import 'mod_center.dart' show CenterFile, CenterItem, CenterKind;

const _searchApi = 'https://search.mcmod.cn/s';
const _site = 'https://www.mcmod.cn';

const _ua = {
  'User-Agent':
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/124.0 Safari/537.36',
  'Accept-Language': 'zh-CN,zh;q=0.9',
};

/// MC百科结果类型（从详情 URL 判定，比 filter 参数可靠）。
enum McmodType { mod, modpack, other }

/// 解析出的一个 MC百科搜索结果。
class McmodHit {
  const McmodHit({
    required this.id,
    required this.title,
    required this.url,
    required this.type,
    this.description = '',
    this.categoryId = '',
    this.categoryUrl = '',
  });

  final String id;
  final String title;
  final String url;
  final McmodType type;
  final String description;
  final String categoryId;
  final String categoryUrl;

  bool get isModpack => type == McmodType.modpack;

  /// 详情页地址（供跳转）。
  String get pageUrl {
    if (isModpack) return '$_site/modpack/$id.html';
    return '$_site/class/$id.html';
  }

  /// 下载页地址（供跳转；Mod 有专门的版本表下载页，整合包用详情页）。
  String get downloadUrl =>
      isModpack ? pageUrl : '$_site/download/$id.html';
}

/// HTML 实体解码：只处理 MC百科结果里常见的几种，避免引入 html 依赖。
String decodeHtmlEntities(String s) {
  return s
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&#39;', "'")
      .replaceAll('&nbsp;', ' ')
      .replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
        final n = int.tryParse(m.group(1) ?? '');
        return n == null ? (m.group(0) ?? '') : String.fromCharCode(n);
      });
}

/// 去掉 HTML 标签与 MC百科的标记语法（[h1=..]、[mark:..]、<em> 高亮等）。
String stripMarkup(String s) {
  var out = s.replaceAll(RegExp(r'<[^>]+>'), '');
  out = out.replaceAll(RegExp(r'\[(?:h|mark)[^\]]*\]'), ' ');
  out = decodeHtmlEntities(out);
  return out.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// 从结果项 URL 判定类型：`/modpack/数字.html` 为整合包，`/class/数字.html` 为 Mod。
McmodType _typeFromUrl(String url) {
  if (RegExp(r'/modpack/\d+\.html').hasMatch(url)) return McmodType.modpack;
  if (RegExp(r'/class/\d+\.html').hasMatch(url)) return McmodType.mod;
  return McmodType.other;
}

String? _matchGroup(String input, RegExp pattern, int group) {
  final m = pattern.firstMatch(input);
  return m?.group(group);
}

/// 解析搜索页 HTML 中的 result-item 列表。
///
/// 抽取顺序按 MC百科实际结构：`<div class="result-item">…</div>`，
/// 内部有 `.head a[href]`（标题+详情链接）、`.body`（简介）、
/// `.class-category a[href]`（分类）。无 html 包依赖，用分块 + 正则。
List<McmodHit> parseMcmodSearchHtml(String html) {
  final hits = <McmodHit>[];
  // 逐个 result-item 切块（到下一个 result-item 或 search-result-list 结束）。
  final startRe = RegExp(r'<div\s+class="result-item"');
  var cursor = 0;
  while (true) {
    final startMatch = startRe.firstMatch(html.substring(cursor));
    if (startMatch == null) break;
    final start = cursor + startMatch.start;
    final next = startRe.firstMatch(html.substring(start + 1));
    final end = next == null ? html.length : start + 1 + next.start;
    final block = html.substring(start, end);
    cursor = end;

    // 详情链接：整块里第一个指向 class/modpack 的 href（标题链接）。
    // 不能用 head 子块 —— 其内部的 class-category <div> 会提前闭合。
    final hrefMatch = RegExp(r'href="([^"]*?(?:class|modpack)/\d+\.html)"')
        .firstMatch(block);
    if (hrefMatch == null) continue;
    var href = hrefMatch.group(1) ?? '';
    if (href.startsWith('//')) href = 'https:$href';
    final type = _typeFromUrl(href);
    if (type == McmodType.other) continue;

    final id = _matchGroup(href, RegExp(r'/(\d+)\.html'), 1) ?? '';
    if (id.isEmpty) continue;

    // 标题：块里第一个含文字的 <a ...>标题</a>
    // （class-category 的分类 <a> 文字为空，会被跳过）。
    var title = '';
    for (final a in RegExp(r'<a[^>]*>(.*?)</a>', dotAll: true).allMatches(block)) {
      final text = stripMarkup(a.group(1) ?? '');
      if (text.isNotEmpty) {
        title = text;
        break;
      }
    }
    if (title.isEmpty) continue;

    // 简介：body 块。
    final bodyMatch = RegExp(
      r'<div\s+class="body"[^>]*>(.*?)</div>',
      dotAll: true,
    ).firstMatch(block);
    final description = stripMarkup(bodyMatch?.group(1) ?? '');

    // 分类：class/category/<id>-1.html。
    final catMatch = RegExp(
      r'class/category/(\d+)-\d+\.html',
    ).firstMatch(block);
    final categoryId = catMatch?.group(1) ?? '';
    final categoryUrl = categoryId.isEmpty
        ? ''
        : '$_site/class/category/$categoryId-1.html';

    hits.add(McmodHit(
      id: id,
      title: title,
      url: href,
      type: type,
      description: description,
      categoryId: categoryId,
      categoryUrl: categoryUrl,
    ));
  }
  return hits;
}

/// 搜索 MC百科。返回统一的 [CenterItem]，platform 固定为 'mcmod'。
Future<List<CenterItem>> searchMcmod(
  String query, {
  CenterKind kind = CenterKind.mod,
  int limit = 20,

  /// 1-based 页码；0 = 旧行为（从第一页累计到 [limit]）。供「更多整合包」分页浏览使用。
  int page = 0,
}) async {
  final q = query.trim();
  if (q.isEmpty) return const [];
  final startPage = page > 0 ? page : 1;
  final endPage = page > 0 ? page : (limit > 30 ? 2 : 1);
  final out = <CenterItem>[];
  for (var p = startPage; p <= endPage; p++) {
    final uri = Uri.parse(
      '$_searchApi?${Uri(queryParameters: {
            'key': q,
            'filter': '0',
            'page': '$p',
          }).query}',
    );
    // MC百科对高频请求返回 HTTP 200 的「搜索太频繁」页（无 result-item）。
    // 旧代码当成"无结果"静默吞掉，中文检索便随机解析不出英文名 → 海外
    // 用中文原词搜索 → 0 结果，用户看到的就是"资源变少/下载展开消失"。
    // 这里退避重试最多 3 次；仍被限流则抛异常，由上层明确提示。
    String html = '';
    for (var attempt = 0; attempt < 3; attempt++) {
      final r = await newHttpClient()
          .get(uri, headers: _ua)
          .timeout(const Duration(seconds: 30));
      if (r.statusCode != 200) {
        throw Exception('MC百科 HTTP ${r.statusCode}');
      }
      html = utf8.decode(r.bodyBytes, allowMalformed: true);
      if (isMcmodRateLimited(html)) {
        if (attempt < 2) {
          await Future<void>.delayed(Duration(milliseconds: 600 * (attempt + 1)));
          continue;
        }
        throw DataSourceParseException(
          SourceId.mcmod,
          '搜索太频繁（HTTP 200 限流页）',
          messageOverride: 'MC百科搜索太频繁，暂时拿不到结果。请稍等十几秒再搜，'
              '或切换到 Modrinth/CurseForge 用英文关键词搜索。',
        );
      }
      break;
    }
    // 改版/反爬页面：HTTP 200 但页面里没有任何可识别的搜索结构。
    // 此时若静默返回空，用户只看到「无结果」，无从判断是解析失效。
    if (!looksLikeMcmodSearchPage(html)) {
      throw DataSourceParseException(
        SourceId.mcmod,
        '搜索页结构无法识别（可能已改版或被拦截）',
      );
    }
    final wantModpack = kind == CenterKind.modpack;
    for (final hit in parseMcmodSearchHtml(html)) {
      // 只保留与当前分类一致的结果；资源包/光影在 MC百科体系里归入 Mod。
      if (kind != CenterKind.modpack && hit.isModpack) continue;
      if (wantModpack && !hit.isModpack) continue;
      out.add(CenterItem(
        platform: 'mcmod',
        id: hit.id,
        slug: hit.id,
        title: hit.title,
        description: hit.description,
        iconUrl: null,
        pageUrl: hit.pageUrl,
      ));
      if (out.length >= limit) break;
    }
    if (out.length >= limit) break;
  }
  return out;
}

/// 一条 MC百科版本表记录（用于资料展示与跳转，不用于直连下载）。
class McmodFile {
  const McmodFile({
    required this.fileId,
    required this.name,
    required this.version,
    required this.loader,
    required this.releaseType,
    this.md5 = '',
    this.sha256 = '',
    this.size = 0,
  });

  final String fileId;
  final String name;
  final String version;
  final String loader;
  final String releaseType;
  final String md5;
  final String sha256;
  final int size;

  String get downloadUrl => '$_site/download/$fileId.html';
}

/// 解析 Mod 下载页的版本表 `<tr data-id=... data-version=... >`。
List<McmodFile> parseMcmodDownloadHtml(String html) {
  final out = <McmodFile>[];
  // data-head 用单引号且内含 '>'，不能靠 <tr ...> 定界；
  // 改以 data-id="数字" 为锚点，逐条切块后取属性。
  final anchor = RegExp(r'data-id="(\d+)"');
  final matches = anchor.allMatches(html).toList();
  for (var i = 0; i < matches.length; i++) {
    final m = matches[i];
    final start = m.start;
    final end = i + 1 < matches.length ? matches[i + 1].start : html.length;
    final block = html.substring(start, end);
    // 属性都在这条记录开头的标签内，取到 <td> 之前即可。
    final tdAt = block.indexOf('<td');
    final attrs = tdAt > 0 ? block.substring(0, tdAt) : block;
    String attr(String name) {
      // MC百科属性混用单双引号（data-head 用单引号且内含 >）。
      final dq = RegExp('$name="([^"]*)"').firstMatch(attrs);
      if (dq != null) return dq.group(1) ?? '';
      final sq = RegExp("$name='([^']*)'").firstMatch(attrs);
      return sq?.group(1) ?? '';
    }

    final fileId = m.group(1) ?? '';
    final version = attr('data-version');
    final fileName = attr('data-filename');
    final suffix = attr('data-suffix');
    if (fileId.isEmpty || version.isEmpty) continue;
    final name = suffix.isEmpty ? fileName : '$fileName.$suffix';

    final head = attr('data-head');
    // 加载器：从 data-head 的 class="download-api api-N" 后的文字取。
    final loaderMatch = RegExp(
      r'class="download-api[^"]*"[^>]*>([^<]+)</span>',
    ).firstMatch(head);
    final loader = stripMarkup(loaderMatch?.group(1) ?? '');
    // 类型：download-tags 里的「测试版/正式版」。
    final tagMatch = RegExp(
      r'class="download-tags[^"]*"[^>]*>([^<]+)</span>',
    ).firstMatch(head);
    final tag = stripMarkup(tagMatch?.group(1) ?? '');
    final releaseType = tag.contains('测试') ? 'beta' : 'release';

    out.add(McmodFile(
      fileId: fileId,
      name: name,
      version: version,
      loader: loader,
      releaseType: releaseType,
      md5: attr('data-md5'),
      sha256: attr('data-sha256'),
    ));
  }
  return out;
}

/// 取 MC百科资源的版本列表（用于展示 + 跳转下载页）。
Future<List<McmodFile>> fetchMcmodFiles(McmodHit hit) async {
  final url = hit.isModpack ? hit.pageUrl : hit.downloadUrl;
  final r = await newHttpClient()
      .get(Uri.parse(url), headers: _ua)
      .timeout(const Duration(seconds: 30));
  if (r.statusCode != 200) throw Exception('MC百科 HTTP ${r.statusCode}');
  final html = utf8.decode(r.bodyBytes, allowMalformed: true);
  return parseMcmodDownloadHtml(html);
}

/// 把 MC百科版本记录转成统一的 [CenterFile]（url 指向网页，不用于直下）。
CenterFile mcmodFileToCenterFile(McmodFile f) => CenterFile(
      name: f.name,
      url: f.downloadUrl,
      version: f.version,
      releaseType: f.releaseType,
      sha1: null, // MC百科只给 MD5/SHA256，CenterFile.sha1 是 SHA1，不能混用。
      gameVersions: const [],
      loaders: f.loader.isEmpty ? const [] : [f.loader.toLowerCase()],
    );
