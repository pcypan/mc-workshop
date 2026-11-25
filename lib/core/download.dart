/// 下载中心：Modrinth / CurseForge 搜索与下载。
///
/// 移植自 Python 版 mc_localizer_core.py 的 modrinth_search /
/// modrinth_resolve_download / curseforge_search /
/// curseforge_resolve_download / download_file。
library;

import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'http_client.dart' show newHttpClient;

const String modrinthApi = 'https://api.modrinth.com/v2';
const String curseforgeApi = 'https://api.curseforge.com/v1';
const int curseforgeGameId = 432; // Minecraft
const int curseforgeClassMod = 6; // Mods

/// 校验下载落点确实位于 [rootDir] 之内。
///
/// 下载文件名源自远端 API（不可信），上层虽已取过基名，这里再做一道
/// 落点复核，避免其它调用方绕过基名过滤后把文件写到目录之外。
/// 不依赖 path 包：直接规范化后做前缀比对。
///
/// 注意：[rootDir] 必须是调用方声明的、与落点无关的边界目录（如 downloads）。
/// 若传入 `File(outPath).parent.path`，则「落点在根内」恒成立，本检查退化为
/// 空操作——这一点在上一版里发生过，切勿再犯。
void assertWithinDir(String rootDir, String outPath) {
  // 规范化：转绝对路径 → 统一分隔符 → 逐段消解 `.` 与 `..` → 小写（Windows）。
  //
  // 必须自己消解 `..`：`File(p).absolute` 只拼当前目录，不会化简 `..`，
  // 于是 `downloads/../downloads2/x` 会「看起来」以 `downloads/` 开头，
  // 把前缀比对骗过去（上一版实测可绕过）。这里做纯词法化简，
  // 不碰文件系统，避免依赖符号链接/大小写等平台行为。
  String norm(String p) {
    final abs = File(p).absolute.path.replaceAll('\\', '/');
    final out = <String>[];
    for (final seg in abs.split('/')) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        final canPop = out.isNotEmpty &&
            out.last != '..' &&
            !(out.length == 1 && out.last.endsWith(':'));
        if (canPop) {
          out.removeLast();
        } else {
          out.add('..');
        }
        continue;
      }
      out.add(seg);
    }
    final joined = out.join('/');
    // POSIX 绝对路径需补回前导斜杠；Windows 盘符形如 `C:` 由其自身承载。
    final s = abs.startsWith('/') ? '/$joined' : joined;
    return Platform.isWindows ? s.toLowerCase() : s;
  }

  if (outPath.contains('\u0000')) {
    throw Exception('下载目标路径含非法字符');
  }
  final root = norm(rootDir);
  final target = norm(outPath);
  if (target != root && !target.startsWith('$root/')) {
    throw Exception('下载目标越界，已拒绝写入：$outPath');
  }
}

const Map<String, String> loaderModrinth = {
  'Forge': 'forge',
  'Fabric': 'fabric',
  'NeoForge': 'neoforge',
  'Quilt': 'quilt',
};

const Map<String, int> loaderCurseforge = {
  'Forge': 1,
  'Fabric': 4,
  'Quilt': 5,
  'NeoForge': 6,
};

const List<String> commonMcVersions = [
  '',
  '1.21.1',
  '1.21',
  '1.20.6',
  '1.20.4',
  '1.20.1',
  '1.20',
  '1.19.4',
  '1.19.2',
  '1.19',
  '1.18.2',
  '1.18',
  '1.17.1',
  '1.16.5',
  '1.16.4',
  '1.16.1',
  '1.15.2',
  '1.14.4',
  '1.12.2',
  '1.7.10',
];

const Map<String, String> _httpHeaders = {
  'User-Agent': 'MCModLocalizer/4.0 (+https://github.com/localizer)',
  'Accept': 'application/json',
};

Future<dynamic> _httpJson(
  String url, {
  Map<String, String>? headers,
  int timeout = 30,
}) async {
  final resp = await http
      .get(Uri.parse(url), headers: {..._httpHeaders, ...?headers})
      .timeout(Duration(seconds: timeout));
  if (resp.statusCode != 200) {
    throw Exception('HTTP ${resp.statusCode}: ${resp.body}');
  }
  return jsonDecode(utf8.decode(resp.bodyBytes));
}

/// 下载文件到 outPath，progressCb(downloaded, total) 周期回调。
/// total 可能为 0（未返回 Content-Length）。
///
/// [guardRoot] 传入允许写入的边界目录（如 `<dataDir>/downloads`）。给出时
/// 会校验最终落点确实位于其内，越界直接抛异常且不写盘。不传则只做非法字符检查。
Future<int> downloadFile(
  String url,
  String outPath, {
  void Function(int downloaded, int total)? progressCb,
  int timeout = 120,
  String? guardRoot,
}) async {
  final resp = await http
      .get(Uri.parse(url), headers: _httpHeaders)
      .timeout(Duration(seconds: timeout));
  if (resp.statusCode != 200) {
    throw Exception('HTTP ${resp.statusCode}: ${resp.body}');
  }
  final total = resp.contentLength ?? 0;
  final bytes = resp.bodyBytes;
  if (guardRoot != null) {
    assertWithinDir(guardRoot, outPath);
  } else if (outPath.contains('\u0000')) {
    throw Exception('下载目标路径含非法字符');
  }
  File(outPath).parent.createSync(recursive: true);
  File(outPath).writeAsBytesSync(bytes);
  progressCb?.call(bytes.length, total);
  return bytes.length;
}

/// 流式下载：边下边写盘，支持进度回调与取消。
///
/// [cancelRequested] 在下载循环中轮询，为 true 时抛 [DownloadCancelled]。
/// 适合大文件与并发队列（不会一次性把整个文件载入内存）。
Future<int> downloadFileStream(
  String url,
  String outPath, {
  void Function(int downloaded, int total)? progressCb,
  int timeout = 120,
  bool Function()? cancelRequested,
  String? guardRoot,
}) async {
  final client = newHttpClient();
  try {
    final req = http.Request('GET', Uri.parse(url));
    req.headers.addAll(_httpHeaders);
    final resp = await client.send(req).timeout(Duration(seconds: timeout));
    if (resp.statusCode != 200) {
      throw Exception('HTTP ${resp.statusCode}: ${resp.reasonPhrase}');
    }
    final total = resp.contentLength ?? 0;
    if (guardRoot != null) {
      assertWithinDir(guardRoot, outPath);
    } else if (outPath.contains('\u0000')) {
      throw Exception('下载目标路径含非法字符');
    }
    final file = File(outPath);
    file.parent.createSync(recursive: true);
    final sink = file.openWrite();
    var downloaded = 0;
    try {
      await for (final chunk in resp.stream) {
        if (cancelRequested != null && cancelRequested()) {
          throw const DownloadCancelled();
        }
        sink.add(chunk);
        downloaded += chunk.length;
        progressCb?.call(downloaded, total);
      }
      await sink.flush();
    } catch (e) {
      await sink.close();
      if (file.existsSync()) file.deleteSync();
      rethrow;
    }
    await sink.close();
    return downloaded;
  } finally {
    client.close();
  }
}

/// 下载被用户取消
class DownloadCancelled implements Exception {
  const DownloadCancelled();
  @override
  String toString() => '下载已取消';
}

/// 搜索结果条目
class ModSearchResult {
  final String source; // modrinth / curseforge
  final String projectId;
  final String slug;
  final String title;
  final String description;
  final List<String> loaders;
  final List<String> versions;
  final int downloads;
  final String? iconUrl;
  final String author;
  final String pageUrl;
  final Map<String, dynamic> raw;

  ModSearchResult({
    required this.source,
    this.projectId = '',
    this.slug = '',
    this.title = '',
    this.description = '',
    this.loaders = const [],
    this.versions = const [],
    this.downloads = 0,
    this.iconUrl,
    this.author = '',
    this.pageUrl = '',
    this.raw = const {},
  });
}

/// Modrinth 搜索（免 API key）。
Future<List<ModSearchResult>> modrinthSearch(
  String query, {
  String gameVersion = '',
  String loader = '',
  int limit = 25,
}) async {
  final params = <(String, String)>[
    ('query', query),
    ('limit', '$limit'),
    ('index', 'relevance'),
  ];
  if (gameVersion.isNotEmpty) params.add(('versions', gameVersion));
  final slug = loaderModrinth[loader];
  if (slug != null) params.add(('categories', slug));
  final qs = params
      .map((p) => '${p.$1}=${Uri.encodeQueryComponent(p.$2)}')
      .join('&');
  final url = '$modrinthApi/search?$qs';
  final data = await _httpJson(url) as Map<String, dynamic>;
  final hits = data['hits'] as List? ?? [];
  return hits.whereType<Map<String, dynamic>>().map((h) {
    return ModSearchResult(
      source: 'modrinth',
      projectId: '${h['project_id'] ?? ''}',
      slug: h['slug'] as String? ?? '',
      title: h['title'] as String? ?? '',
      description: ((h['description'] as String?) ?? '').substring(
        0,
        ((h['description'] as String?) ?? '').length > 200
            ? 200
            : ((h['description'] as String?) ?? '').length,
      ),
      loaders:
          (h['display_categories'] as List? ?? h['categories'] as List? ?? [])
              .map((e) => '$e')
              .toList(),
      versions: (h['versions'] as List? ?? []).map((e) => '$e').toList(),
      downloads: h['downloads'] as int? ?? 0,
      iconUrl: h['icon_url'] as String?,
      author: h['author'] as String? ?? '',
      pageUrl: h['slug'] != null ? 'https://modrinth.com/mod/${h['slug']}' : '',
    );
  }).toList();
}

/// 根据 project_id 找匹配版本的文件直链。返回 (url, filename)。
Future<(String?, String?)> modrinthResolveDownload(
  String projectId, {
  String gameVersion = '',
  String loader = '',
}) async {
  if (projectId.isEmpty) return (null, null);
  final url = '$modrinthApi/project/$projectId/version';
  final versions = await _httpJson(url) as List;
  var cands = <Map<String, dynamic>>[];
  for (final v in versions.whereType<Map<String, dynamic>>()) {
    final gv = (v['game_versions'] as List? ?? []).map((e) => '$e').toList();
    final ld = (v['loaders'] as List? ?? [])
        .map((e) => '$e'.toLowerCase())
        .toList();
    final okG = gameVersion.isEmpty || gv.contains(gameVersion);
    final okL = loader.isEmpty || ld.contains(loader.toLowerCase());
    if (okG && okL) cands.add(v);
  }
  if (cands.isEmpty) {
    cands = versions.whereType<Map<String, dynamic>>().toList();
  }
  if (cands.isEmpty) return (null, null);
  // 优先 primary 的 .jar
  for (final v in cands) {
    for (final f
        in (v['files'] as List? ?? []).whereType<Map<String, dynamic>>()) {
      if (f['primary'] == true && '${f['filename'] ?? ''}'.endsWith('.jar')) {
        return (f['url'] as String?, f['filename'] as String?);
      }
    }
  }
  for (final v in cands) {
    for (final f
        in (v['files'] as List? ?? []).whereType<Map<String, dynamic>>()) {
      if ('${f['filename'] ?? ''}'.endsWith('.jar')) {
        return (f['url'] as String?, f['filename'] as String?);
      }
    }
  }
  return (null, null);
}

/// CurseForge 搜索，需 API key。
Future<List<ModSearchResult>> curseforgeSearch(
  String apiKey, {
  String query = '',
  String gameVersion = '',
  String loader = '',
  int limit = 25,
}) async {
  if (apiKey.isEmpty) {
    throw Exception(
      'CurseForge 需要 API Key（免费申请）：https://console.curseforge.com/ '
      '——也可不填，只用 Modrinth 源。',
    );
  }
  final params = <(String, String)>[
    ('gameId', '$curseforgeGameId'),
    ('classId', '$curseforgeClassMod'),
    ('pageSize', '$limit'),
    ('sortField', '2'),
    ('sortOrder', 'desc'),
  ];
  if (query.isNotEmpty) params.add(('searchFilter', query));
  if (gameVersion.isNotEmpty) params.add(('gameVersion', gameVersion));
  final lt = loaderCurseforge[loader];
  if (lt != null) params.add(('modLoaderType', '$lt'));
  final qs = params
      .map((p) => '${p.$1}=${Uri.encodeQueryComponent(p.$2)}')
      .join('&');
  final url = '$curseforgeApi/mods/search?$qs';
  final data = await _httpJson(
    url,
    headers: {'x-api-key': apiKey},
  ) as Map<String, dynamic>;
  final mods = data['data'] as List? ?? [];
  return mods.whereType<Map<String, dynamic>>().map((m) {
    final links = m['links'];
    return ModSearchResult(
      source: 'curseforge',
      projectId: '${m['id'] ?? ''}',
      title: m['name'] as String? ?? '',
      description: ((m['summary'] as String?) ?? '').substring(
        0,
        ((m['summary'] as String?) ?? '').length > 200
            ? 200
            : ((m['summary'] as String?) ?? '').length,
      ),
      downloads: m['downloadCount'] as int? ?? 0,
      pageUrl: (links is Map && links['websiteUrl'] != null)
          ? '${links['websiteUrl']}'
          : '',
      raw: m,
    );
  }).toList();
}

/// 从 CurseForge mod 数据里找匹配版本的文件，返回 (url, filename)。
Future<(String?, String?)> curseforgeResolveDownload(
  String apiKey,
  ModSearchResult mod, {
  String gameVersion = '',
  String loader = '',
}) async {
  final raw = mod.raw;
  final files = raw['gameVersionLatestFiles'] as List? ?? [];
  Map<String, dynamic>? candidate;
  for (final f in files.whereType<Map<String, dynamic>>()) {
    final gv = '${f['gameVersion'] ?? ''}';
    final ml = '${f['modLoader'] ?? ''}';
    final okG = gameVersion.isEmpty || gv == gameVersion;
    final okL = loader.isEmpty || ml == loader;
    if (okG && okL) {
      candidate = f;
      break;
    }
  }
  if (candidate == null && files.isNotEmpty) {
    for (final f in files.whereType<Map<String, dynamic>>()) {
      final ml = '${f['modLoader'] ?? ''}';
      if (loader.isEmpty || ml == loader) {
        candidate = f;
        break;
      }
    }
  }
  if (candidate == null) return (null, null);
  final id = candidate['id'];
  if (id == null) return (null, null);
  // 拼直链：CurseForge 文件需要 curl 下载，直接给官网页面 URL
  final projectId = mod.projectId;
  if (projectId.isEmpty) return (null, null);
  final pageUrl =
      'https://www.curseforge.com/minecraft/mc-mods/$projectId'
      '/files/${candidate['fileDate'] ?? id}';
  return (pageUrl, '${candidate['fileName'] ?? ''}');
}
