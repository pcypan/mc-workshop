/// PCL 风格「下载中心」：Mod / 资源包 / 光影 / 整合包的搜索、筛选、下载与安装。
///
/// - Modrinth：官方 v2 API（免 key），文件自带 SHA1，交给 [NetFile] 校验。
/// - CurseForge：走 PCL 源码注释里记录的国内镜像 mod.mcimirror.top，免 key；
///   CDN 也按 PCL 的映射替换为同一镜像加速。
/// - 整合包：Modrinth .mrpack 与 CurseForge manifest.zip，装进当前选中的实例。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive.dart';
import 'package:archive/archive_io.dart';

import '../core/data_source.dart'
    show DataSourceParseException, SourceId, looksLikeModrinthSearch;
import '../core/download.dart' show assertWithinDir, loaderModrinth;
import '../core/http_client.dart' show newHttpClient;
import '../core/modpack.dart'
    show
        ModpackKind,
        decodeZipTolerant,
        isMcbbsLoaderOrGameAddon,
        manifestIsMcbbs,
        mcbbsMcVersion,
        mrpackEnvClient,
        mrpackIndex,
        parseMcbbsAddonId,
        resolvePackManifest,
        safeModpackTarget;
import '../core/modpack_resources.dart'
    show
        CfLinkCache,
        CfModLink,
        LocalModIndex,
        cfApiKeyPool,
        cfFilePageUrl,
        resolveCfModLink,
        resolveCfSlug;
import 'download_manager.dart' show DownloadManager;
import 'download_registry.dart' show DownloadItemStatus, DownloadSession;
import 'downloader.dart' show runPool;
import 'net_engine.dart';

const _mrApi = 'https://api.modrinth.com/v2';
const _cfApi = 'https://mod.mcimirror.top/curseforge/v1';
const _cfOfficialApi = 'https://api.curseforge.com/v1';
const _cfGameId = 432;

/// 整合包安装时的文件下载并发。默认 6 在几百个 Mod 的包上会被单文件往返
/// 拖长；PCL 同级的批量安装用十几到几十并发。
const int _kPackDownloadConcurrency = 16;

/// CurseForge 直链解析并发。每个条目至少一次镜像往返，逐个 await 在
/// 300 个 Mod 的 CF 包上要几分钟；8 路并发足够把这一段压到几十秒，
/// 又不至于把按 IP 限流的镜像一次打满。
const int _kCfResolveConcurrency = 8;

const _ua = {
  'User-Agent': 'MCModLocalizer/4.0 (download center)',
  'Accept': 'application/json',
};

enum CenterKind { mod, resourcepack, shader, modpack, datapack }

/// both = Modrinth + CurseForge；mcmod = 仅 MC百科中文检索（跳转网页下载）。
enum CenterPlatform { both, modrinth, curseforge, mcmod }

/// 排序维度：两个平台的排序参数不同，这里统一成三种常用口径。
enum CenterSort { relevance, downloads, updated }

extension CenterSortX on CenterSort {
  /// Modrinth `search.index` 参数。
  String get mrIndex => switch (this) {
        CenterSort.relevance => 'relevance',
        CenterSort.downloads => 'downloads',
        CenterSort.updated => 'updated',
      };

  /// CurseForge `sortField` 参数（1=Featured 近似相关度，2=热度，3=最近更新）。
  int get cfSortField => switch (this) {
        CenterSort.relevance => 1,
        CenterSort.downloads => 2,
        CenterSort.updated => 3,
      };
}

/// 一条资源类别：用统一 key 标识，同时携带两平台的筛选值。
class CenterCategory {
  const CenterCategory(
    this.key,
    this.label,
    this.mrSlug,
    this.cfId,
  );

  /// 统一标识（传给 [searchCenter.category]）。
  final String key;
  final String label;

  /// Modrinth facet 使用的分类 slug；空串表示该平台无对应类别。
  final String mrSlug;

  /// CurseForge 的 categoryId；null 表示该平台无对应类别。
  final int? cfId;
}

/// Mod 常用类别（MR slug / CF categoryId 已按实际接口核对）。
const List<CenterCategory> kModCategories = [
  CenterCategory('technology', '科技', 'technology', 412),
  CenterCategory('magic', '魔法', 'magic', 419),
  CenterCategory('adventure', '冒险', 'adventure', 422),
  CenterCategory('optimization', '优化', 'optimization', 6814),
  CenterCategory('storage', '存储', 'storage', 420),
  CenterCategory('utility', '实用', 'utility', 5191),
  CenterCategory('library', '库', 'library', 421),
  CenterCategory('decoration', '装饰', 'decoration', 424),
  CenterCategory('worldgen', '世界生成', 'worldgen', 406),
  CenterCategory('food', '食物', 'food', 436),
];

/// 整合包常用类别。
const List<CenterCategory> kModpackCategories = [
  CenterCategory('technology', '科技', 'technology', 4472),
  CenterCategory('magic', '魔法', 'magic', 4473),
  CenterCategory('adventure', '冒险', 'adventure', 4475),
  CenterCategory('quests', '任务', 'quests', 4478),
  CenterCategory('lightweight', '轻量', 'lightweight', 4481),
  CenterCategory('multiplayer', '多人', 'multiplayer', 4484),
  CenterCategory('challenging', '挑战', 'challenging', 4479),
  CenterCategory('combat', '战斗', 'combat', 4483),
];

/// 资源包常用类别（按分辨率，两平台口径最一致）。
const List<CenterCategory> kResourcePackCategories = [
  CenterCategory('16x', '16x', '16x', 393),
  CenterCategory('32x', '32x', '32x', 394),
  CenterCategory('64x', '64x', '64x', 395),
  CenterCategory('128x', '128x', '128x', 396),
  CenterCategory('256x', '256x', '256x', 397),
  CenterCategory('512x', '512x+', '512x+', 398),
  CenterCategory('realistic', '写实', 'realistic', 400),
  CenterCategory('animated', '动态', 'animated', 404),
];

/// 光影常用类别。
const List<CenterCategory> kShaderCategories = [
  CenterCategory('realistic', '写实', 'realistic', 6553),
  CenterCategory('fantasy', '幻想', 'fantasy', 6554),
  CenterCategory('vanilla', '原版', 'vanilla-like', 6555),
  CenterCategory('performance', '低配', 'potato', null),
  CenterCategory('reflections', '反射', 'reflections', null),
];

/// 数据包常用类别（MR datapack 项目类型 slug；CF 的 Data Packs class 只有
/// 少数稳定子分类，其余留 null 表示该平台不按此类别筛选）。
const List<CenterCategory> kDatapackCategories = [
  CenterCategory('adventure', '冒险', 'adventure', 406),
  CenterCategory('technology', '科技', 'technology', 412),
  CenterCategory('magic', '魔法', 'magic', 419),
  CenterCategory('worldgen', '世界生成', 'worldgen', 409),
  CenterCategory('optimization', '优化', 'optimization', null),
  CenterCategory('utility', '实用', 'utility', null),
  CenterCategory('storage', '存储', 'storage', null),
  CenterCategory('food', '食物', 'food', null),
];

/// 取某分类下的可选类别列表。
List<CenterCategory> centerCategories(CenterKind kind) => switch (kind) {
      CenterKind.mod => kModCategories,
      CenterKind.modpack => kModpackCategories,
      CenterKind.resourcepack => kResourcePackCategories,
      CenterKind.shader => kShaderCategories,
      CenterKind.datapack => kDatapackCategories,
    };

/// 按统一 key 找类别；找不到返回 null（表示不筛选类别）。
CenterCategory? centerCategoryByKey(CenterKind kind, String key) {
  if (key.isEmpty) return null;
  for (final cat in centerCategories(kind)) {
    if (cat.key == key) return cat;
  }
  return null;
}

/// 常用 MC 版本，作为「游戏版本」筛选下拉的固定选项。
const List<String> kCenterVersions = [
  '1.21.4',
  '1.21.1',
  '1.20.6',
  '1.20.4',
  '1.20.1',
  '1.19.4',
  '1.18.2',
  '1.16.5',
  '1.12.2',
];

/// 常用加载器筛选值（空串表示跟随当前实例）。
const List<String> kCenterLoaders = ['forge', 'fabric', 'neoforge', 'quilt'];

/// 游戏类别英文 slug → 中文标签（科技 / 魔法 / 冒险 等）。
/// 优先复用各类别常量的 label，再补充搜索 API 常见但筛选栏没有的类别。
const Map<String, String> kGameCategoryZh = {
  'technology': '科技',
  'magic': '魔法',
  'adventure': '冒险',
  'optimization': '优化',
  'storage': '存储',
  'utility': '实用',
  'library': '库',
  'decoration': '装饰',
  'worldgen': '世界生成',
  'food': '食物',
  'quests': '任务',
  'lightweight': '轻量',
  'multiplayer': '多人',
  'challenging': '挑战',
  'combat': '战斗',
  'exploration': '探索',
  'building': '建筑',
  'server': '服务器',
  'client': '客户端',
  'kitchen-sink': '大杂烩',
  'hardcore': '硬核',
  'pvp': 'PVP',
  'survival': '生存',
  'realistic': '写实',
  'fantasy': '幻想',
  'animated': '动态',
  'modded': '整合',
};

/// 从平台返回的分类提取「游戏类别」中文标签（排除加载器/环境类 slug）。
/// [categories] 元素可以是字符串（Modrinth）或含 name/slug 的 Map（CurseForge）。
List<String> extractGameCategories(Object? categories) {
  if (categories is! List) return const [];
  final out = <String>[];
  final seen = <String>{};
  for (final raw in categories) {
    String key;
    if (raw is String) {
      key = raw.toLowerCase().trim();
    } else if (raw is Map) {
      key = '${raw['slug'] ?? raw['name'] ?? ''}'.toLowerCase().trim();
    } else {
      continue;
    }
    final zh = kGameCategoryZh[key];
    if (zh != null && !seen.contains(zh)) {
      seen.add(zh);
      out.add(zh);
    }
  }
  return out;
}

/// 从平台返回的分类数组里提取加载器类型（forge / fabric / neoforge / quilt）。
///
/// Modrinth 的 `display_categories` 是展示分类（technology / lightweight 等），
/// 真正的加载器放在 `categories` 里；早期误用 display_categories 当 loaders，
/// 导致结果行和版本筛选都拿不到加载器类型。这里统一归一化为小写并按
/// neoforge → forge → fabric → quilt 的常见优先级去重返回。
List<String> extractLoaders(Object? categories) {
  if (categories is! List) return const [];
  final found = <String>{};
  for (final raw in categories) {
    final s = '$raw'.toLowerCase().trim();
    if (kCenterLoaders.contains(s)) found.add(s);
  }
  // 保持稳定的展示顺序，避免不同命中顺序导致 UI 抖动。
  return [
    for (final l in kCenterLoaders)
      if (found.contains(l)) l,
  ];
}

/// 组装搜索结果列表：可直下结果（Modrinth / CurseForge）永远排在前面，
/// MC百科「网页资料」结果排到末尾兜底。
///
/// 背景：中文检索时 MC百科结果曾排首位，而它的按钮也写着「下载」，
/// 点开却只有网页面板、看不到版本列表——用户以为「下载 bug 没修好」。
/// 现在把能真正下载、能展开版本列表的结果放前面，MC百科资料沉到末尾；
/// 单平台 `mcmod`（用户主动选中文资料站）时保持原样，全部都是 MC百科结果。
///
/// - [base]：海外平台可直下结果
/// - [zh]：MC百科中文资料结果（不可直下，需网页验证码下载）
/// - [platform]：当前来源筛选
List<CenterItem> assembleSearchResults(
  List<CenterItem> base,
  List<CenterItem> zh,
  CenterPlatform platform,
) {
  if (platform == CenterPlatform.mcmod) {
    // 用户主动选了中文资料站：结果本就来自 searchMcmod，base 为空。
    return [...base, ...zh];
  }
  if (platform == CenterPlatform.both) {
    // 双平台 + 中文检索：可直下优先，MC百科资料置后作补充。
    return [...base, ...zh];
  }
  // Modrinth / CurseForge 单平台：不混入其他来源的结果。
  return base;
}

class CenterItem {
  final String platform;
  final String id;
  final String slug;
  final String title;
  final String description;
  final String author;
  final List<String> loaders;
  final List<String> gameVersions;
  final int downloads;
  final String? iconUrl;
  final String pageUrl;

  /// 关注/收藏数（Modrinth hits 的 follows），用于结果行展示热度。
  final int follows;

  /// 项目类型（mod / modpack / resourcepack / shader / datapack）。
  final String projectType;

  /// 游戏类别中文标签（科技 / 魔法 / 冒险 等）。
  final List<String> gameCategories;

  /// MC百科反查到的中文名（仅 Modrinth / CurseForge 结果有值）。
  final String? zhName;

  const CenterItem({
    required this.platform,
    required this.id,
    this.slug = '',
    this.title = '',
    this.description = '',
    this.author = '',
    this.loaders = const [],
    this.gameVersions = const [],
    this.downloads = 0,
    this.iconUrl,
    this.pageUrl = '',
    this.follows = 0,
    this.projectType = '',
    this.gameCategories = const [],
    this.zhName,
  });

  CenterItem copyWith({String? zhName}) => CenterItem(
        platform: platform,
        id: id,
        slug: slug,
        title: title,
        description: description,
        author: author,
        loaders: loaders,
        gameVersions: gameVersions,
        downloads: downloads,
        iconUrl: iconUrl,
        pageUrl: pageUrl,
        follows: follows,
        projectType: projectType,
        gameCategories: gameCategories,
        zhName: zhName ?? this.zhName,
      );

  String get platformLabel => switch (platform) {
        'modrinth' => 'Modrinth',
        'mcmod' => 'MC百科',
        _ => 'CurseForge',
      };
}

class CenterFile {
  final String name;
  final String url;
  final int size;
  final String? sha1;
  final String version;
  final String releaseType;
  final List<String> gameVersions;
  final List<String> loaders;

  const CenterFile({
    required this.name,
    required this.url,
    this.size = 0,
    this.sha1,
    this.version = '',
    this.releaseType = 'release',
    this.gameVersions = const [],
    this.loaders = const [],
  });
}

/// 搜索。任一平台失败不影响另一个；两个都失败才抛。
Future<List<CenterItem>> searchCenter(
  String query, {
  CenterKind kind = CenterKind.mod,
  String gameVersion = '',
  String loader = '',
  CenterPlatform platform = CenterPlatform.both,
  String category = '',
  CenterSort sort = CenterSort.relevance,
  int limit = 20,

  /// 1-based 页码；0 = 旧行为（取第一页）。供「更多整合包」分页浏览使用。
  int page = 0,
}) async {
  // 统一 key → 平台各自的值；无效 key 视为不筛选。
  final cat = centerCategoryByKey(kind, category);
  final results = <CenterItem>[];
  Object? lastError;
  if (platform != CenterPlatform.curseforge) {
    try {
      results.addAll(
        await _mrSearch(
          query,
          kind: kind,
          gameVersion: gameVersion,
          loader: loader,
          mrCategory: cat?.mrSlug ?? '',
          sort: sort,
          limit: limit,
          page: page,
        ),
      );
    } catch (e) {
      lastError = e;
    }
  }
  if (platform != CenterPlatform.modrinth) {
    try {
      results.addAll(
        await _cfSearch(
          query,
          kind: kind,
          gameVersion: gameVersion,
          loader: loader,
          cfCategory: cat?.cfId,
          sort: sort,
          limit: limit,
          page: page,
        ),
      );
    } catch (e) {
      lastError = e;
    }
  }
  if (results.isEmpty && lastError != null) throw lastError;
  return results;
}

Future<List<CenterItem>> _mrSearch(
  String query, {
  required CenterKind kind,
  required String gameVersion,
  required String loader,
  required String mrCategory,
  required CenterSort sort,
  required int limit,
  int page = 0,
}) async {
  final facets = <List<String>>[
    ['project_type:${_mrType(kind)}'],
  ];
  if (gameVersion.isNotEmpty) facets.add(['versions:$gameVersion']);
  final mrLoader = loaderModrinth[loader];
  if (mrLoader != null && mrLoader.isNotEmpty) {
    facets.add(['categories:$mrLoader']);
  }
  if (mrCategory.isNotEmpty) facets.add(['categories:$mrCategory']);
  final qs = <(String, String)>[
    ('query', query),
    ('limit', '$limit'),
    ('index', sort.mrIndex),
    ('facets', jsonEncode(facets)),
    if (page > 0) ('offset', '${(page - 1) * limit}'),
  ];
  final url = '$_mrApi/search?${qs.map((p) => '${p.$1}=${Uri.encodeQueryComponent(p.$2)}').join('&')}';
  final data = await _getJson(url);
  if (!looksLikeModrinthSearch(data)) {
    throw DataSourceParseException(
      SourceId.modrinth,
      '搜索接口未返回 hits 列表（可能已变更）',
    );
  }
  final hits = data['hits'] as List;
  return hits.whereType<Map<String, dynamic>>().map((h) {
    final slug = '${h['slug'] ?? ''}';
    return CenterItem(
      platform: 'modrinth',
      id: '${h['project_id'] ?? ''}',
      slug: slug,
      title: '${h['title'] ?? slug}',
      description: '${h['description'] ?? ''}',
      author: '${h['author'] ?? ''}',
      // 加载器在 categories（display_categories 是 technology/lightweight 等展示分类）。
      loaders: extractLoaders(h['categories']),
      gameVersions: (h['versions'] as List? ?? const [])
          .map((e) => '$e')
          .toList(),
      downloads: h['downloads'] as int? ?? 0,
      follows: h['follows'] as int? ?? 0,
      projectType: '${h['project_type'] ?? ''}',
      gameCategories: extractGameCategories(h['categories']),
      iconUrl: h['icon_url'] as String?,
      pageUrl: slug.isEmpty ? '' : 'https://modrinth.com/${_mrType(kind)}/$slug',
    );
  }).toList();
}

Future<List<CenterItem>> _cfSearch(
  String query, {
  required CenterKind kind,
  required String gameVersion,
  required String loader,
  required int? cfCategory,
  required CenterSort sort,
  required int limit,
  int page = 0,
}) async {
  final params = <(String, String)>[
    ('gameId', '$_cfGameId'),
    ('classId', '${_cfClass(kind)}'),
    ('pageSize', '$limit'),
    ('sortField', '${sort.cfSortField}'),
    ('sortOrder', 'desc'),
    if (page > 0) ('pageIndex', '${page - 1}'),
  ];
  if (query.trim().isNotEmpty) params.add(('searchFilter', query.trim()));
  if (gameVersion.isNotEmpty) params.add(('gameVersion', gameVersion));
  if (cfCategory != null) params.add(('categoryId', '$cfCategory'));
  final lt = _cfLoader(loader);
  if (lt != null) params.add(('modLoaderType', '$lt'));
  final path = '/mods/search?${params.map((p) => '${p.$1}=${Uri.encodeQueryComponent(p.$2)}').join('&')}';
  final data = await _getCfJson(path);
  final mods = data['data'];
  if (mods is! List) return const [];
  return mods.whereType<Map<String, dynamic>>().map((m) {
    final links = m['links'];
    final slug = '${m['slug'] ?? ''}';
    final logo = m['logo'];
    // latestFilesIndexes 同时带 MC 版本和加载器类型（modLoader 数字码）。
    final indexes = (m['latestFilesIndexes'] as List?) ?? const [];
    final versions = <String>{};
    final loaders = <String>{};
    for (final ix in indexes.whereType<Map<String, dynamic>>()) {
      final gv = ix['gameVersion'];
      if (gv != null && '$gv'.isNotEmpty) versions.add('$gv');
      final loader = _cfLoaderName((ix['modLoader'] as num?)?.toInt() ?? 0);
      if (loader.isNotEmpty) loaders.add(loader);
    }
    return CenterItem(
      platform: 'curseforge',
      id: '${m['id'] ?? ''}',
      slug: slug,
      title: '${m['name'] ?? slug}',
      description: '${m['summary'] ?? ''}',
      author: '',
      loaders: [
        for (final l in kCenterLoaders)
          if (loaders.contains(l)) l,
      ],
      gameVersions: versions.toList(),
      downloads: m['downloadCount'] as int? ?? 0,
      follows: m['favoriteCount'] as int? ?? 0,
      projectType: _cfPath(kind),
      gameCategories: extractGameCategories(m['categories']),
      iconUrl: logo is Map ? logo['url'] as String? : null,
      pageUrl: links is Map
          ? '${links['websiteUrl'] ?? ''}'
          : 'https://www.curseforge.com/minecraft/${_cfPath(kind)}/$slug',
    );
  }).toList();
}

/// 拉某个项目的版本列表，统一成 [CenterFile]。
Future<List<CenterFile>> fetchCenterFiles(
  CenterItem item, {
  int limit = 30,
}) async {
  if (item.id.isEmpty) return const [];
  if (item.platform == 'modrinth') {
    final data = await _getJson('$_mrApi/project/${item.id}/version?limit=$limit');
    if (data is! List) return const [];
    return data.whereType<Map<String, dynamic>>().map((v) {
      final files = (v['files'] as List?) ?? const [];
      final f = files.isNotEmpty && files.first is Map
          ? Map<String, dynamic>.from(files.first as Map)
          : <String, dynamic>{};
      final hashes = f['hashes'];
      return CenterFile(
        name: '${f['filename'] ?? ''}',
        url: '${f['url'] ?? ''}',
        size: (f['size'] as num?)?.toInt() ?? 0,
        sha1: hashes is Map ? hashes['sha1'] as String? : null,
        version: '${v['version_number'] ?? v['name'] ?? ''}',
        releaseType: '${v['version_type'] ?? 'release'}',
        gameVersions: (v['game_versions'] as List? ?? const [])
            .map((e) => '$e')
            .toList(),
        loaders: (v['loaders'] as List? ?? const [])
            .map((e) => '$e')
            .toList(),
      );
    }).where((f) => f.name.isNotEmpty && f.url.isNotEmpty).toList();
  }

  final data = await _getCfJson('/mods/${item.id}/files?pageSize=$limit');
  final files = data['data'];
  if (files is! List) return const [];
  final projectId = int.tryParse(item.id);
  final out = <CenterFile>[];
  for (final f in files.whereType<Map<String, dynamic>>()) {
    var url = f['downloadUrl'];
    // 作者关闭第三方下载时 downloadUrl 为空，用统一解析兜底（同样走 Key 回退）。
    final fileId = (f['id'] as num?)?.toInt() ?? 0;
    if ((url is! String || url.isEmpty) && projectId != null && fileId > 0) {
      final link = await resolveCfModLink(projectId, fileId);
      if (link != null) url = link.url;
    }
    final hashes = (f['hashes'] as List?) ?? const [];
    String? sha1;
    for (final h in hashes.whereType<Map<String, dynamic>>()) {
      final algo = (h['algo'] as num?)?.toInt() ?? 0;
      if (algo == 1) sha1 = h['value'] as String?;
    }
    final file = CenterFile(
      name: '${f['fileName'] ?? ''}',
      url: url is String ? url : '',
      size: (f['fileLength'] as num?)?.toInt() ?? 0,
      sha1: sha1,
      version: '${f['displayName'] ?? ''}',
      releaseType: (f['releaseType'] as num?)?.toInt() == 1
          ? 'release'
          : (f['releaseType'] as num?)?.toInt() == 2
              ? 'beta'
              : 'alpha',
      gameVersions: (f['gameVersions'] as List? ?? const [])
          .map((e) => '$e')
          .toList(),
      loaders: const [],
    );
    if (file.name.isNotEmpty && file.url.isNotEmpty) out.add(file);
  }
  return out;
}

/// 判断远端文件是否适配当前实例（MC 版本 + 加载器）。
///
/// 用于「自动/一键更新」这类会直接替换玩家文件的场景：宁可不更新，也不能
/// 把一个 1.21 的 jar 塞进 1.20.1 的 mods 里——那会让游戏直接启动失败，
/// 而玩家看不出是哪一步出的错。
///
/// 放宽规则（避免过度严格导致「全都无适配」）：
/// - 上游只给主版本号（`1.20`）时按前缀视为兼容 `1.20.x`，反之亦然；
/// - `quilt` 实例接受 `fabric` 文件（Quilt 兼容 Fabric API），反之不成立；
/// - 任一参数为空时不作该项限制。
bool isFileCompatible(
  CenterFile f, {
  String gameVersion = '',
  String loader = '',
}) {
  if (gameVersion.isNotEmpty && f.gameVersions.isNotEmpty) {
    final ok = f.gameVersions.any(
      (v) =>
          v == gameVersion ||
          gameVersion.startsWith('$v.') ||
          v.startsWith('$gameVersion.'),
    );
    if (!ok) return false;
  }
  if (loader.isNotEmpty) {
    final l = loader.toLowerCase();
    var ok = f.loaders.any((x) => x.toLowerCase() == l) ||
        f.gameVersions.any((x) => x.toLowerCase() == l);
    if (!ok && l == 'quilt') {
      ok = f.loaders.any((x) => x.toLowerCase() == 'fabric');
    }
    // 文件没标注任何 loader 时无法判断，按兼容处理（交给用户/后续校验）。
    if (!ok && f.loaders.isNotEmpty) return false;
  }
  return true;
}

/// 从版本列表里挑最合适的一个：优先版本匹配 + loader 匹配 + release。
///
/// [requireCompatible] 为 true 时先做硬过滤（[isFileCompatible]），
/// 过滤后为空就返回 null——「不更新」比「装错版本」安全。资源下载页那种
/// 用户自己挑的场景保持默认 false 的宽松打分。
CenterFile? pickCenterFile(
  List<CenterFile> files, {
  String gameVersion = '',
  String loader = '',
  bool preferRelease = true,
  bool requireCompatible = false,
}) {
  if (files.isEmpty) return null;
  final pool = requireCompatible
      ? files
          .where((f) =>
              isFileCompatible(f, gameVersion: gameVersion, loader: loader))
          .toList()
      : files;
  if (pool.isEmpty) return null;
  int score(CenterFile f) {
    var s = 0;
    if (gameVersion.isNotEmpty && f.gameVersions.contains(gameVersion)) s += 8;
    if (loader.isNotEmpty) {
      final l = loader.toLowerCase();
      if (f.loaders.any((x) => x.toLowerCase() == l) ||
          f.gameVersions.any((x) => x.toLowerCase() == l)) {
        s += 4;
      }
    }
    if (preferRelease && f.releaseType == 'release') s += 2;
    return s;
  }

  var best = pool.first;
  var bestScore = score(best);
  for (final f in pool.skip(1)) {
    final sc = score(f);
    if (sc > bestScore) {
      best = f;
      bestScore = sc;
    }
  }
  return best;
}

/// 下载一个搜索结果文件到 [dir]，走 PCL 引擎（镜像 + SHA1 校验）。
Future<String> downloadCenterFile(
  CenterFile file,
  String dir, {
  void Function(NetProgress)? onProgress,
  bool Function()? cancel,

  /// 传入后把这次下载登记到统一的下载管理页（会话进度 / 暂停 / 取消）。
  /// 不传时保持原有直连行为，老调用方无需改动。
  DownloadManager? manager,

  /// 会话登记完成时回调，供调用页面绑定暂停/继续按钮。
  void Function(DownloadSession session)? onSessionReady,
}) async {
  if (!Directory(dir).existsSync()) Directory(dir).createSync(recursive: true);
  final name = file.name.split(RegExp(r'[\\/]')).last;
  if (name.isEmpty) throw Exception('远端返回了空文件名');
  final out = '$dir${Platform.pathSeparator}$name';
  assertWithinDir(dir, out);

  // 统一走 DlSources.mod()：CurseForge CDN 换国内镜像、原址兜底，
  // Modrinth CDN 保持原址（无可靠国内镜像）。多源自动回退。
  final srcs = DlSources.forFile(file.url);

  final nf = NetFile(
    srcs,
    out,
    checker: FileChecker(
      minSize: file.size > 0 ? file.size : 1,
      actualSize: file.size,
      hash: file.sha1,
    ),
  );
  if (manager != null) {
    final session = await manager.runNetTask(
      '下载 $name',
      [nf],
      onProgress: onProgress,
      cancel: cancel,
      onSessionReady: onSessionReady,
    );
    // runNetTask 不抛异常，失败体现在会话条目上。这里必须还原成
    // 「失败即抛」的老契约，否则调用方（如 Mod 更新）会误判为成功，
    // 在下载失败时把旧版移进回收站。
    final failed = session.items.where(
      (e) => e.status == DownloadItemStatus.failed ||
          e.status == DownloadItemStatus.cancelled,
    );
    if (failed.isNotEmpty) {
      final reason = failed.map((e) => e.error.isEmpty ? '下载失败' : e.error)
          .join('；');
      throw Exception(reason);
    }
  } else {
    await nf.download(onProgress: onProgress, cancel: cancel);
  }
  return out;
}

/// 整合包安装失败的文件信息：路径 + 失败原因，供 UI 明确告诉用户缺了什么。
class ModpackMissingFile {
  final String path;
  final String reason;

  const ModpackMissingFile(this.path, this.reason);

  @override
  String toString() => '$path（$reason）';
}

/// 本地复用判定结果：[none] 没命中，[exists] 目标已在，[copy] 需从 [src] 复制。
enum _ReuseDecision { none, exists, copy }

/// 只做判定、不动磁盘。
///
/// 目标已有同名文件 → 直接保留；本地任一来源命中同一 Mod（与汉化页共用
/// [LocalModIndex] 口径：文件名 → 身份键 → slug → modId）→ 记为可复制。
/// 不按清单 hash 否决——汉化会改写 jar，hash 必然对不上，硬校验等于每次
/// 重装都把汉化成果覆盖掉。真正下载下来的文件仍由 [FileChecker] 校验。
///
/// 真正的复制在后台 isolate 批量做（见 [_ReuseBatch]），主线程不再逐个
/// `copySync` 几十 MB 的 jar。
({_ReuseDecision kind, String src}) _decideLocalReuse(
  LocalModIndex index,
  String out,
  String rel, {
  int size = 0,
}) {
  if (File(out).existsSync()) return (kind: _ReuseDecision.exists, src: '');
  // 索引只收 jar；config / 资源包等非 Mod 文件仅做「目标已存在」判断，
  // 不能拿同名 jar 去顶替。
  if (!rel.toLowerCase().endsWith('.jar')) {
    return (kind: _ReuseDecision.none, src: '');
  }
  final src = index.find(rel, size: size);
  if (src == null) return (kind: _ReuseDecision.none, src: '');
  if (src.toLowerCase() == out.toLowerCase()) {
    return (kind: _ReuseDecision.exists, src: '');
  }
  return (kind: _ReuseDecision.copy, src: src);
}

/// 复用复制批次：收集待复制的 (源, 目标)，一次性丢后台 isolate 复制；
/// 单条复制失败（源被占用 / 跨盘失败）执行回退回调去下载，与旧版逐条
/// 同步复制失败时的语义一致。
class _ReuseBatch {
  final _jobs = <(String, String)>[];
  final _fallbacks = <void Function()>[];

  bool get isEmpty => _jobs.isEmpty;

  void defer(String src, String out, void Function() onCopyFailed) {
    _jobs.add((src, out));
    _fallbacks.add(onCopyFailed);
  }

  /// 返回成功复制的条数；失败条目执行其回退回调。
  Future<int> flush() async {
    if (_jobs.isEmpty) return 0;
    final jobs = List<(String, String)>.of(_jobs);
    final results = await Isolate.run(() {
      final ok = <bool>[];
      for (final (src, out) in jobs) {
        try {
          final t = File(out);
          t.parent.createSync(recursive: true);
          File(src).copySync(out);
          ok.add(true);
        } catch (_) {
          ok.add(false);
        }
      }
      return ok;
    });
    var done = 0;
    for (var i = 0; i < results.length; i++) {
      if (results[i]) {
        done++;
      } else {
        _fallbacks[i]();
      }
    }
    return done;
  }
}

/// 本地 Mod 索引扫描放后台：复用来源可能是整个游戏目录 / 汉化工作目录，
/// 大目录递归 listSync 会顿住主线程，这里整段丢 isolate。
Future<LocalModIndex> _scanLocalModIndexInIsolate(List<String> roots) =>
    Isolate.run(() => LocalModIndex.scan(roots));

/// 统一整合包安装入口：按压缩包内容识别 Modrinth / CurseForge。
///
/// 整合并包包页签与下载中心到这一个实现：不再靠扩展名判断（改名、
/// 大小写、双重扩展都能正确处理），也不再有两份 overrides 逻辑。
/// 在后台 isolate 流式读取整合包，只保留「清单 JSON + overrides/client-overrides」
/// 条目并重新编码成精简字节，回传给下游解码。
///
/// 背景：旧实现 `readAsBytesSync() + decodeBytes()` 把 1~2 GB 整包读进主线程
/// 内存再复制一份解码，是大包安装卡顿的主因。这里改为：
///   - InputFileStream 只流式解析中央目录，内存与包大小无关；
///   - 只解压真正需要的条目（清单很小、overrides 通常几十 MB，远端 Mod 本就不在包里）；
///   - 全程在 isolate，主线程保持响应。
/// 重新编码后下游 `_installMrpackBytes` / `_installCurseforgeBytes` 逻辑零改动。
/// 后台精简结果的完整回传：精简字节 + 同一遍扫描里识别出的清单信息。
///
/// 主线程据此直接分流到各安装器，不必再把精简包整体 `decodeBytes` 一遍
/// （包内 overrides 有几十 MB，同步 inflate 正是安装卡顿的来源之一）。
typedef SlimPackInfo = ({
  List<int> bytes,
  String? manifestEntry,
  String manifestPrefix,
  ModpackKind? kind,
  String manifestJson,
});

SlimPackInfo _slimPackSync(String archivePath) {
  final input = InputFileStream(archivePath);
  late Archive zip;
  try {
    zip = decodeZipTolerant(input);
    final slim = Archive();
    // 清单可能在一级目录下（MyPack/mcbbs.packmeta），内容与清单同级。
    // 先定位清单拿到前缀，后面的「是否 overrides」「是否顶层内容」都按
    // 剥掉前缀后的相对路径判断，否则带目录的包会被整包裁空。
    final hit = resolvePackManifest(zip.files.map((f) => f.name));
    final pk = (hit?.prefix ?? '').toLowerCase();
    String relOf(String low) =>
        (pk.isNotEmpty && low.startsWith(pk)) ? low.substring(pk.length) : low;
    // 是否存在 overrides/ 条目决定要不要保留顶层游戏目录：标准 mrpack /
    // CF 包有 overrides，顶层 mods/ 是无关内容；一键汉化的展平包没有
    // overrides，config/mods 直接躺在顶层，必须留下。
    final hasOverridePrefix = zip.files.any((f) {
      final low = f.name.replaceAll(r'\', '/').toLowerCase();
      final rel = relOf(low);
      return rel.startsWith('overrides/') || rel.startsWith('client-overrides/');
    });
    for (final f in zip.files) {
      final n = f.name.replaceAll(r'\', '/');
      final low = n.toLowerCase();
      if (n.endsWith('/')) continue;
      final rel = relOf(low);
      // 五种清单都要留下，且都在一等目录时也留（与 resolvePackManifest 的
      // 可识别范围保持一致）；overrides/ 里的同名 json 是内容，不算清单。
      const manifestNames = {
        'modrinth.index.json',
        'manifest.json',
        'mcbbs.packmeta',
        'mmc-pack.json',
        'modpack.json',
      };
      final segs = low.split('/');
      final isManifest = manifestNames.contains(segs.last) &&
          (segs.length == 1 ||
              (segs.length == 2 &&
                  !const {
                    'overrides',
                    'client-overrides',
                    'server-overrides',
                    '.minecraft',
                    'mods',
                    'config',
                  }.contains(segs.first)));
      final isOverride = rel.startsWith('overrides/') ||
          rel.startsWith('client-overrides/');
      // 一键汉化重打包产物是「展平」的 CF 包：config/mods/kubejs 直接在
      // 顶层，没有 overrides/ 前缀。若在这里丢掉，下游根本判断不出它是
      // 展平包（看不到任何可复制内容），装出来只剩从 CF 下载的 Mod。
      // 只保留游戏目录里已知会用到的顶层目录与根级配置文件，避免把
      // 整个大包（可能有几百 MB 素材）重新读进内存。
      final top = rel.split('/').first;
      final isFlattenedContent = !hasOverridePrefix && const <String>{
        'mods',
        'config',
        'defaultconfigs',
        'kubejs',
        'resourcepacks',
        'shaderpacks',
        'saves',
        'customnpcs',
        'tacz',
        'local',
        '.minecraft',
      }.contains(top);
      final isRootFile = rel.split('/').length == 1 &&
          (rel.endsWith('.txt') ||
              rel.endsWith('.json') ||
              rel.endsWith('.properties') ||
              // MultiMC 实例名/配置在根级 instance.cfg；根级 servers.dat
              // 也属于实例配置。两者都很小，保留后由复制阶段决定取舍。
              rel.endsWith('.cfg') ||
              rel.endsWith('.dat'));
      if (!isManifest && !isOverride && !isFlattenedContent && !isRootFile) {
        continue;
      }
      final content = f.content;
      slim.addFile(ArchiveFile(n, content.length, content));
    }
    String manifestJson = '';
    if (hit != null) {
      for (final f in slim.files) {
        if (f.name == hit.entryName) {
          manifestJson = utf8.decode(f.content, allowMalformed: true);
          break;
        }
      }
    }
    return (
      bytes: ZipEncoder().encode(slim),
      manifestEntry: hit?.entryName,
      manifestPrefix: hit?.prefix ?? '',
      kind: hit?.kind,
      manifestJson: manifestJson,
    );
  } finally {
    input.close();
  }
}

/// 流式 + isolate 精简整合包；携带清单信息一起回传，见 [SlimPackInfo]。
Future<SlimPackInfo> slimPackInIsolate(String archivePath) =>
    Isolate.run(() => _slimPackSync(archivePath));

/// 只取精简字节的兼容入口（旧调用方与测试在用）。
Future<List<int>> slimPackBytesInIsolate(String archivePath) =>
    Isolate.run(() => _slimPackSync(archivePath).bytes);

/// 返回 (已安装文件数, 实例名)。
Future<(int, String)> installModpack(
  String archivePath,
  String mcDir, {

  /// 传入后把整合包的文件批量下载登记到统一下载管理页。
  DownloadManager? manager,
  void Function(NetProgress)? onProgress,
  bool Function()? cancel,
  void Function(int failed)? onFailures,
  void Function(List<ModpackMissingFile> missing)? onMissing,

  /// client=optional / CF required=false 的 Mod 清单：不自动下载，仅回调供提示
  /// （PCL 同款语义）。与一键汉化页共用的缓存文件由 [linkCache] 传入。
  void Function(List<String> paths)? onOptionalMods,

  /// 与一键汉化共用的 CurseForge 直链缓存；不传则每次重新查 API。
  CfLinkCache? linkCache,

  /// 用户勾选「同时安装可选 Mod」时置 true：optional 项照常下载。
  bool includeOptionalMods = false,

  /// 仅补下模式：跳过游戏版本校验（目标目录还没装游戏环境）,只下载文件。
  bool requireVersion = true,

  /// 已安装游戏版本的目录（通常是游戏中心的 .minecraft 根）。整合包可以
  /// 装到独立目录，但依赖的 Minecraft 版本在游戏目录里，校验要看这里。
  /// 可传多个（PCL 导入的多个游戏根）。为空时只查 [mcDir]，兼容旧调用。
  List<String> versionRoots = const [],

  /// 本地可复用的 Mod 来源目录（汉化工作目录、游戏库实例等）。
  ///
  /// 与汉化页共用 [LocalModIndex] 判定：目标已有同名文件、或本地任一来源
  /// 命中（文件名 / 身份键 / modId）就不再下载，直接复制或原样保留。
  /// 汉化会改写 jar，大小与清单 hash 不再一致，这里刻意不按 hash 否决，
  /// 否则重装会把汉化成果覆盖掉。
  List<String> reuseModRoots = const [],

  /// 外层阶段会话的暂停门：传入后整合包文件下载也随外层暂停/继续。
  Future<void> Function()? gate,
}) async {
  final f = File(archivePath);
  if (!f.existsSync()) {
    if (Directory(archivePath).existsSync()) {
      throw Exception('这是整合包目录，请先重打包为 .mrpack 再安装');
    }
    throw Exception('整合包文件不存在：$archivePath');
  }
  if (mcDir.isEmpty || !Directory(mcDir).existsSync()) {
    throw Exception('游戏目录不存在：$mcDir');
  }
  // 流式 + isolate：只提取清单与 overrides，清单解析也在后台一并做完，
  // 主线程不再整包 decodeBytes（几十 MB overrides 的 inflate 会冻结界面）。
  final slim = await slimPackInIsolate(archivePath);
  final entry = slim.manifestEntry;
  final kind0 = slim.kind;
  if (entry == null || kind0 == null) {
    throw Exception(
      '未识别的整合包：需要 modrinth.index.json / manifest.json / '
      'mcbbs.packmeta / mmc-pack.json / modpack.json 之一',
    );
  }
  // 与识别层、安装需求层共用 resolvePackManifest：同一张清单表、同一套
  // 优先级，五种格式都能落到各自的分支，不再出现「预览认得、安装报未识别」。
  final manifestJson = _decodeManifestText(entry, slim.manifestJson);
  // manifest.json 带 addons 的是 MCBBS 包（PCL 同款判别），改判后按 addons 下载。
  var kind = kind0;
  if (kind == ModpackKind.curseforge && manifestIsMcbbs(manifestJson)) {
    kind = ModpackKind.mcbbs;
  }
  final bytes = slim.bytes;
  final prefix = slim.manifestPrefix;
  switch (kind) {
    case ModpackKind.mrpack:
      return _installMrpackBytes(
        bytes,
        mcDir,
        indexEntry: entry,
        packPrefix: prefix,
        manifestJson: manifestJson,
        manager: manager,
        onProgress: onProgress,
        cancel: cancel,
        onFailures: onFailures,
        onMissing: onMissing,
        onOptionalMods: onOptionalMods,
        includeOptionalMods: includeOptionalMods,
        requireVersion: requireVersion,
        versionRoots: versionRoots,
        reuseModRoots: reuseModRoots,
        gate: gate,
      );
    case ModpackKind.curseforge:
      return _installCurseforgeBytes(
        bytes,
        mcDir,
        manifestEntry: entry,
        packPrefix: prefix,
        manifestJson: manifestJson,
        manager: manager,
        onProgress: onProgress,
        cancel: cancel,
        onFailures: onFailures,
        onMissing: onMissing,
        onOptionalMods: onOptionalMods,
        linkCache: linkCache,
        includeOptionalMods: includeOptionalMods,
        requireVersion: requireVersion,
        versionRoots: versionRoots,
        reuseModRoots: reuseModRoots,
        gate: gate,
      );
    case ModpackKind.mcbbs:
      return _installMcbbsBytes(
        bytes,
        mcDir,
        manifestEntry: entry,
        packPrefix: prefix,
        manifestJson: manifestJson,
        manager: manager,
        onProgress: onProgress,
        cancel: cancel,
        onFailures: onFailures,
        onMissing: onMissing,
        onOptionalMods: onOptionalMods,
        linkCache: linkCache,
        includeOptionalMods: includeOptionalMods,
        requireVersion: requireVersion,
        versionRoots: versionRoots,
        reuseModRoots: reuseModRoots,
        gate: gate,
      );
    case ModpackKind.mmc:
    case ModpackKind.hmcl:
      // 这两种清单只描述版本/加载器，没有远端文件列表：把包内 mods/config
      // 原样复制进目标实例即可（内容可能在 overrides/、.minecraft/ 或包根）。
      return _installContentOnlyBytes(
        bytes,
        mcDir,
        kind: kind,
        manifestEntry: entry,
        packPrefix: prefix,
        requireVersion: requireVersion,
        versionRoots: versionRoots,
      );
    default:
      throw Exception('不支持的整合包类型：${kind.name}');
  }
}

/// 把后台回传的清单文本解析成 JSON 对象；失败给出与旧实现一致的提示。
Map<String, dynamic> _decodeManifestText(String entry, String text) {
  Object? decoded;
  try {
    decoded = jsonDecode(text);
  } catch (e) {
    throw Exception('整合包清单 $entry 解析失败：$e');
  }
  if (decoded is Map) return Map<String, dynamic>.from(decoded);
  throw Exception('整合包清单 $entry 格式异常（不是 JSON 对象）');
}

/// 从 zip 里读出清单 JSON（按条目名精确匹配），失败抛明确异常。
Map<String, dynamic> _packJsonFromEntry(Archive zip, String entry) {
  ArchiveFile? rec;
  for (final f in zip.files) {
    if (f.name == entry) {
      rec = f;
      break;
    }
  }
  if (rec == null) throw Exception('整合包清单 $entry 在包内不存在');
  Object? decoded;
  try {
    decoded = jsonDecode(utf8.decode(rec.content, allowMalformed: true));
  } catch (e) {
    throw Exception('整合包清单 $entry 解析失败：$e');
  }
  if (decoded is Map) return Map<String, dynamic>.from(decoded);
  throw Exception('整合包清单 $entry 格式异常（不是 JSON 对象）');
}

/// 检查某个 Minecraft 版本是否已安装。
///
/// 依次在 [mcDir] 与 [versionRoots]（游戏目录）下查 `versions/<包含版本号>/`。
/// 整合包可以装到任意独立目录，但依赖版本一定在游戏目录里，所以两边都要看；
/// 否则用户明明在版本管理里装了对应版本，安装整合包却报「请先安装版本」。
bool _hasInstalledVersion(
  String required,
  String mcDir,
  List<String> versionRoots,
) {
  if (required.isEmpty) return true;
  final roots = <String>[mcDir, ...versionRoots];
  for (final root in roots) {
    if (root.trim().isEmpty) continue;
    try {
      final versionsDir = Directory('$root${Platform.pathSeparator}versions');
      if (!versionsDir.existsSync()) continue;
      final has = versionsDir.listSync().any(
            (e) =>
                e is Directory &&
                e.path.split(Platform.pathSeparator).last.contains(required),
          );
      if (has) return true;
    } catch (_) {
      // 单个目录不可读（权限/移动盘）不影响其它候选根。
    }
  }
  return false;
}

/// 安装 Modrinth .mrpack：下载全部文件 + 复制 overrides 到当前实例目录。
///
/// 返回 (已安装文件数, 实例名)。不创建新版本，依赖加载器由用户先装好。
Future<(int, String)> installMrpack(
  String archivePath,
  String mcDir, {
  void Function(NetProgress)? onProgress,
  bool Function()? cancel,
  void Function(int failed)? onFailures,
  void Function(List<ModpackMissingFile> missing)? onMissing,
  List<String> versionRoots = const [],
}) async {
  final f = File(archivePath);
  if (!f.existsSync()) throw Exception('整合包文件不存在：$archivePath');
  final slim = await slimPackInIsolate(archivePath);
  return _installMrpackBytes(
    slim.bytes,
    mcDir,
    indexEntry: slim.manifestEntry ?? mrpackIndex,
    manifestJson: slim.manifestEntry == null
        ? null
        : _decodeManifestText(slim.manifestEntry!, slim.manifestJson),
    onProgress: onProgress,
    cancel: cancel,
    onFailures: onFailures,
    onMissing: onMissing,
    versionRoots: versionRoots,
  );
}

Future<(int, String)> _installMrpackBytes(
  List<int> bytes,
  String mcDir, {

  /// 索引在 zip 内的条目名（清单允许放在一级目录下）。
  String indexEntry = mrpackIndex,

  /// 清单所在目录前缀（'' 或 'MyPack/'），内容目录跟它同级。
  String packPrefix = '',

  /// 已由后台 isolate 解析好的清单；为空时回退到主线程解码 [bytes]
  /// （仅内部兜底用，正常入口都会传）。
  Map<String, dynamic>? manifestJson,

  /// 传入后把文件批量下载登记到统一下载管理页。
  DownloadManager? manager,
  void Function(NetProgress)? onProgress,
  bool Function()? cancel,
  void Function(int failed)? onFailures,
  void Function(List<ModpackMissingFile> missing)? onMissing,
  void Function(List<String> paths)? onOptionalMods,
  bool includeOptionalMods = false,
  bool requireVersion = true,
  List<String> versionRoots = const [],
  List<String> reuseModRoots = const [],
  Future<void> Function()? gate,
}) async {
  final Object idx = manifestJson ??
      (() {
        final zip = ZipDecoder().decodeBytes(bytes);
        return _packJsonFromEntry(zip, indexEntry);
      })();
  if (idx is! Map) throw Exception('mrpack 索引格式异常');
  final name = '${idx['name'] ?? 'modpack'}';
  final deps = idx['dependencies'];
  final requiredMc = deps is Map ? '${deps['minecraft'] ?? ''}' : '';
  if (requireVersion && !_hasInstalledVersion(requiredMc, mcDir, versionRoots)) {
    throw Exception('整合包需要 Minecraft $requiredMc，请先在游戏中心安装该版本及其加载器');
  }

  final rawFiles = idx['files'];
  final tasks = <NetFile>[];
  final parseMissing = <ModpackMissingFile>[];
  final optionalMods = <String>[];
  // 与汉化页共用的本地索引：目标目录 + 汉化工作目录 + 游戏库实例。
  // 扫描丢后台 isolate；命中的复用复制先收集，统一批量后台复制。
  final localIndex = await _scanLocalModIndexInIsolate([mcDir, ...reuseModRoots]);
  final reuse = _ReuseBatch();
  var reused = 0;
  if (rawFiles is List) {
    for (final e in rawFiles.whereType<Map<String, dynamic>>()) {
      final rel = '${e['path'] ?? ''}'.replaceAll('\\', '/');
      // PCL 同款 env 语义：client=unsupported 跳过、optional 不自动下载。
      final env = mrpackEnvClient(e);
      if (env == 'unsupported') continue;
      if (env == 'optional' && !includeOptionalMods) {
        optionalMods.add(rel);
        continue;
      }
      // 与整合包页签共用同一套白名单校验（release 下 assert 不可靠）。
      final out = rel.isEmpty ? null : safeModpackTarget(mcDir, rel);
      if (out == null) throw Exception('整合包含非法文件路径：$rel');
      final dec = _decideLocalReuse(
        localIndex,
        out,
        rel,
        size: (e['fileSize'] as num?)?.toInt() ?? 0,
      );
      if (dec.kind == _ReuseDecision.exists) {
        reused++;
        continue;
      }
      NetFile? buildTask() {
        return _mrpackNetFile(e, rel, out, parseMissing);
      }

      if (dec.kind == _ReuseDecision.copy) {
        reuse.defer(dec.src, out, () {
          final t = buildTask();
          if (t != null) tasks.add(t);
        });
        continue;
      }
      final t = buildTask();
      if (t != null) tasks.add(t);
    }
  }
  reused += await reuse.flush();
  final int failedCount;
  final List<String> failedPaths;
  final bool wasCancelled;
  if (manager != null) {
    final session = await manager.runNetTask(
      '下载整合包文件（$name）',
      tasks,
      concurrency: _kPackDownloadConcurrency,
      onProgress: onProgress,
      cancel: cancel,
      gate: gate,
    );
    wasCancelled = session.cancelled;
    final failed = session.items
        .where((e) => e.status == DownloadItemStatus.failed)
        .toList();
    failedCount = failed.length;
    failedPaths = failed.map((e) => e.path ?? e.id).toList();
  } else {
    final task = NetTask(tasks);
    await task.run(
      concurrency: _kPackDownloadConcurrency,
      onProgress: onProgress,
      cancel: cancel,
      gate: (j) async {
        if (gate != null) await gate();
      },
    );
    wasCancelled = task.isCancelled;
    failedCount = task.failed;
    failedPaths = task.failedFiles;
  }
  if (wasCancelled) throw const NetCancelled();
  if (failedCount > 0) onFailures?.call(failedCount);
  final missing = <ModpackMissingFile>[
    ...parseMissing,
    for (final p in failedPaths)
      ModpackMissingFile(p, '所有下载源均失败或校验不通过'),
  ];
  if (missing.isNotEmpty) onMissing?.call(missing);
  if (optionalMods.isNotEmpty) onOptionalMods?.call(optionalMods);

  var copied = 0;
  // overrides 解压与落盘整段丢后台 isolate：zip inflate 与逐文件写入
  // 都不再占主线程。
  copied =
      await _writeMrpackOverridesInIsolate(bytes, mcDir, packPrefix);
  return (tasks.length - failedCount + copied + reused, name);
}

/// 为 mrpack 清单条目构造下载任务。
///
/// 清单既没下载地址也没 SHA1（无法反查）时记入 [parseMissing] 并返回
/// null，由调用方决定是否提前返回；绝不静默丢弃。
NetFile? _mrpackNetFile(
  Map<String, dynamic> e,
  String rel,
  String out,
  List<ModpackMissingFile> parseMissing,
) {
  final hashes = e['hashes'];
  final sha = hashes is Map ? hashes['sha1'] as String? : null;
  final downloads = e['downloads'];
  final rawUrls =
      downloads is List ? downloads.whereType<String>().toList() : <String>[];
  // 统一源规则：清单里的每个下载地址都过 DlSources.forFile 展开/去重。
  final urls = <String>[];
  for (final u in rawUrls) {
    for (final resolved in DlSources.forFile(u)) {
      if (!urls.contains(resolved)) urls.add(resolved);
    }
  }
  if (urls.isEmpty) {
    // PCL 同款兜底：清单没给下载地址时用 sha1 从 Modrinth 反查，
    // 该端点 302 到真实 CDN，作为额外源交给 NetFile 自动回退。
    if (sha != null && sha.isNotEmpty && sha.length == 40) {
      urls.add('$_mrApi/version_file/$sha/download');
    } else {
      parseMissing.add(ModpackMissingFile(rel, '清单未提供下载地址或 SHA1'));
      return null;
    }
  }
  return NetFile(
    urls,
    out,
    checker: FileChecker(
      actualSize: (e['fileSize'] as num?)?.toInt() ?? 0,
      hash: sha,
    ),
  );
}

/// 后台把 mrpack 的 overrides/ 与 client-overrides/ 落到 [mcDir]。
///
/// 客户端侧同时接受 overrides/ 与 client-overrides/，忽略 server-overrides/；
/// 清单在一级目录下时（MyPack/modrinth.index.json），两个前缀都要带上清单
/// 前缀，同时保留裸前缀兜底。返回写入的文件数；非法路径抛 Exception。
Future<int> _writeMrpackOverridesInIsolate(
  List<int> bytes,
  String mcDir,
  String packPrefix,
) async {
  final r = await Isolate.run(() {
    try {
      final zip = ZipDecoder().decodeBytes(bytes);
      return (n: _writeMrpackOverrides(zip, mcDir, packPrefix), err: null);
    } catch (e) {
      return (n: 0, err: _isoErrText(e));
    }
  });
  if (r.err != null) throw Exception(r.err);
  return r.n;
}

/// [_writeMrpackOverridesInIsolate] 的同步实现（isolate 内执行）。
int _writeMrpackOverrides(Archive zip, String mcDir, String packPrefix) {
  final prefixes = <String>[
    if (packPrefix.isNotEmpty) ...[
      '${packPrefix}overrides/',
      '${packPrefix}client-overrides/',
    ],
    'overrides/',
    'client-overrides/',
  ];
  var copied = 0;
  for (final f in zip.files) {
    final n = f.name.replaceAll('\\', '/');
    if (n.endsWith('/')) continue;
    final low = n.toLowerCase();
    String? rel;
    for (final p in prefixes) {
      if (low.startsWith(p)) {
        rel = n.substring(p.length);
        break;
      }
    }
    if (rel == null || rel.isEmpty) continue;
    final out = safeModpackTarget(mcDir, rel);
    if (out == null) throw Exception('整合包 overrides 含非法路径：$rel');
    // mods 下已存在的 jar（通常是上一轮汉化产物）不被 overrides 覆盖，
    // 否则重装一次就把汉化抹掉；config 等其它文件照常更新。
    if (rel.toLowerCase().startsWith('mods/') && File(out).existsSync()) {
      continue;
    }
    final parent = Directory(File(out).parent.path);
    if (!parent.existsSync()) parent.createSync(recursive: true);
    File(out).writeAsBytesSync(f.content);
    copied++;
  }
  return copied;
}

/// isolate 内异常的纯文本：去掉 `Exception: ` 前缀，主线程还原时不会叠加。
String _isoErrText(Object e) {
  final s = '$e';
  return s.startsWith('Exception: ') ? s.substring(11) : s;
}

/// 安装 CurseForge 整合包（manifest.zip）：按 projectID/fileID 解析下载地址。
///
/// 与一键汉化共用 [resolveCfModLink] 与 [CfLinkCache]：同一份 (pid,fid) 直链
/// 只查一次 API，两个入口都受益；API 拿不到下载地址时仍用 forgecdn 兜底。
Future<(int, String)> installCurseforgePack(
  String archivePath,
  String mcDir, {
  void Function(NetProgress)? onProgress,
  bool Function()? cancel,
  void Function(int failed)? onFailures,
  void Function(List<ModpackMissingFile> missing)? onMissing,
  void Function(List<String> paths)? onOptionalMods,
  CfLinkCache? linkCache,
  bool includeOptionalMods = false,
  bool requireVersion = true,
  List<String> versionRoots = const [],
}) async {
  final f = File(archivePath);
  if (!f.existsSync()) throw Exception('整合包文件不存在：$archivePath');
  final slim = await slimPackInIsolate(archivePath);
  return _installCurseforgeBytes(
    slim.bytes,
    mcDir,
    manifestEntry: slim.manifestEntry ?? 'manifest.json',
    manifestJson: slim.manifestEntry == null
        ? null
        : _decodeManifestText(slim.manifestEntry!, slim.manifestJson),
    onProgress: onProgress,
    cancel: cancel,
    onFailures: onFailures,
    onMissing: onMissing,
    onOptionalMods: onOptionalMods,
    linkCache: linkCache,
    includeOptionalMods: includeOptionalMods,
    requireVersion: requireVersion,
    versionRoots: versionRoots,
  );
}

/// 从 manifest.json 取 MC 版本：CurseForge 在 `minecraft.version`，
/// MCBBS（带 addons）在 `manifest.mcVersion` / `manifest.minecraftVersion`
/// 或新版 addons 数组的 `{"id":"game","version":"1.20.1"}` 里。
/// 供下载阶段校验版本用，避免双清单包取错 CF 字段。
String packManifestMcVersion(Map m) {
  if (manifestIsMcbbs(m)) {
    final v = mcbbsMcVersion(m);
    if (v.isNotEmpty) return v;
  }
  final minecraft = m['minecraft'];
  return minecraft is Map ? '${minecraft['version'] ?? ''}' : '';
}

/// 并发解析一批 (projectID, fileID) 的 CurseForge 直链。
///
/// 失败先整批重试一轮；仍未拿到的补一次项目 slug，把可点的手动下载页
/// 拼进缺失原因，绝不静默吞条目。解析不出来的计入 [parseMissing]，
/// 返回值只含成功的条目。
Future<List<CfModLink>> _resolveCfLinks(
  List<(int, int)> pending, {
  bool Function()? cancel,
  CfLinkCache? linkCache,
  void Function(NetProgress)? onProgress,
  required List<ModpackMissingFile> parseMissing,
}) async {
  if (pending.isEmpty) return const [];
  final links = List<CfModLink?>.filled(pending.length, null);
  final linkErrors = List<String?>.filled(pending.length, null);
  final poolErrors = <String>[];
  final totalSteps = pending.length;
  var done = 0;
  Future<void> resolveAt(int i) async {
    final (pid, fid) = pending[i];
    try {
      links[i] = await resolveCfModLink(
        pid,
        fid,
        cancel: cancel,
        cache: linkCache,
      );
    } catch (e) {
      // 异常不再抛给并发池被静默吞掉：按条目下标记下，重试与缺失清单
      // 都能带上具体原因与可点的手动下载页。
      linkErrors[i] = '$e';
    }
    done++;
    final shown = done > totalSteps ? totalSteps : done;
    onProgress?.call(NetProgress(
      '解析直链',
      shown,
      totalSteps,
      'CurseForge 直链 $shown/$totalSteps',
    ));
  }

  poolErrors.addAll(await runPool<int>(
    List<int>.generate(pending.length, (i) => i),
    resolveAt,
    concurrency: _kCfResolveConcurrency,
    cancel: cancel,
  ));
  // 第二轮重试：网络抖动/限流导致的失败通常在这一轮恢复。
  final retry = <int>[
    for (var i = 0; i < pending.length; i++)
      if (links[i] == null) i,
  ];
  if (retry.isNotEmpty) {
    poolErrors.addAll(await runPool<int>(
      retry,
      resolveAt,
      concurrency: _kCfResolveConcurrency,
      cancel: cancel,
    ));
  }
  // 仍未解析出来的：并发补 slug，拼上可直接点开的手动下载页链接。
  final stillFailed = <int>[
    for (var i = 0; i < pending.length; i++)
      if (links[i] == null) i,
  ];
  final missingNotes = List<String?>.filled(pending.length, null);
  poolErrors.addAll(await runPool<int>(
    stillFailed,
    (i) async {
      final (pid, fid) = pending[i];
      try {
        final slug = await resolveCfSlug(pid, cache: linkCache);
        missingNotes[i] =
            '解析下载地址失败（已重试）→ ${cfFilePageUrl(pid, fid, slug: slug)}';
      } catch (e) {
        missingNotes[i] = '解析下载地址失败（已重试）｜补项目名异常：$e';
      }
    },
    concurrency: _kCfResolveConcurrency,
    cancel: cancel,
  ));
  // 并发池兜底：worker 内已捕获常规异常；若进度回调等更外层仍抛出错误，
  // 也并入原因，避免条目被无声漏掉。
  final poolErrorNote =
      poolErrors.isEmpty ? null : '解析异常（已重试）：${poolErrors.first}';
  for (final i in stillFailed) {
    final (pid, fid) = pending[i];
    parseMissing.add(ModpackMissingFile(
      'CurseForge #$pid/$fid',
      missingNotes[i] ??
          (linkErrors[i] != null
              ? '解析异常（已重试）：${linkErrors[i]}'
              : poolErrorNote ?? '解析下载地址失败（已重试）'),
    ));
  }
  return [for (final l in links) ?l];
}

Future<(int, String)> _installCurseforgeBytes(
  List<int> bytes,
  String mcDir, {

  /// 清单在 zip 内的条目名（允许一级目录，如 MyPack/manifest.json）。
  String manifestEntry = 'manifest.json',

  /// 清单所在目录前缀（'' 或 'MyPack/'），overrides 与之同级。
  String packPrefix = '',

  /// 已由后台 isolate 解析好的清单；为空时回退到主线程解码 [bytes]。
  Map<String, dynamic>? manifestJson,

  DownloadManager? manager,
  void Function(NetProgress)? onProgress,
  bool Function()? cancel,
  void Function(int failed)? onFailures,
  void Function(List<ModpackMissingFile> missing)? onMissing,
  void Function(List<String> paths)? onOptionalMods,
  CfLinkCache? linkCache,
  bool includeOptionalMods = false,
  bool requireVersion = true,
  List<String> versionRoots = const [],
  List<String> reuseModRoots = const [],
  Future<void> Function()? gate,
}) async {
  final Map<String, dynamic> m = manifestJson ??
      (() {
        final zip = ZipDecoder().decodeBytes(bytes);
        ArchiveFile? manifestRec;
        for (final f in zip.files) {
          if (f.name == manifestEntry ||
              f.name.toLowerCase() == manifestEntry.toLowerCase()) {
            manifestRec = f;
            break;
          }
        }
        if (manifestRec == null) {
          throw Exception(
              '不是有效的 CurseForge 整合包（缺 $manifestEntry）');
        }
        final decoded = jsonDecode(utf8.decode(manifestRec.content));
        if (decoded is! Map) throw Exception('整合包清单格式异常');
        return Map<String, dynamic>.from(decoded);
      })();
  final name = '${m['name'] ?? 'modpack'}';
  final mcVersion = packManifestMcVersion(m);
  if (requireVersion && !_hasInstalledVersion(mcVersion, mcDir, versionRoots)) {
    throw Exception('整合包需要 Minecraft $mcVersion，请先在游戏中心安装该版本');
  }

  final raw = m['files'];
  final modsDir = '$mcDir${Platform.pathSeparator}mods';
  if (!Directory(modsDir).existsSync()) Directory(modsDir).createSync(recursive: true);
  final files = <CfModLink>[];
  final parseMissing = <ModpackMissingFile>[];
  final optionalMods = <String>[];
  if (raw is List) {
    final entries = raw.whereType<Map<String, dynamic>>().toList();
    // 先做纯解析（不联网）：过滤非法条目与 optional，收集要查直链的 (pid, fid)。
    final pending = <(int, int)>[];
    for (final e in entries) {
      final pid = (e['projectID'] as num?)?.toInt() ??
          int.tryParse('${e['projectID'] ?? ''}');
      final fid = (e['fileID'] as num?)?.toInt() ??
          int.tryParse('${e['fileID'] ?? ''}');
      if (pid == null || fid == null) {
        parseMissing.add(
            ModpackMissingFile('projectID=${e['projectID']}/fileID=${e['fileID']}', '清单缺少 ID'));
        continue;
      }
      // PCL 同款：required=false 不自动安装，回调给用户自行决定。
      if (e['required'] == false && !includeOptionalMods) {
        optionalMods.add('CurseForge #$pid/$fid');
        continue;
      }
      pending.add((pid, fid));
    }
    // 并发解析直链：镜像没有批量端点，只能逐个查，但不必串行 await。
    // 失败重试与缺失清单在 _resolveCfLinks 里统一处理（CurseForge 与 MCBBS
    // 两个分支共用，避免两套直链解析各写一份、行为逐渐分叉）。
    files.addAll(await _resolveCfLinks(
      pending,
      cancel: cancel,
      linkCache: linkCache,
      onProgress: onProgress,
      parseMissing: parseMissing,
    ));
  }
  final tasks = <NetFile>[];
  // 与汉化页共用同一索引：同一 Mod 换个文件名、或已被汉化改写，都按
  // 身份键命中后直接复用，不再下载第二份（同名两份会让游戏 modId 冲突崩溃）。
  // 扫描与复制都在后台 isolate，主线程只做判定。
  final localIndex = await _scanLocalModIndexInIsolate([mcDir, ...reuseModRoots]);
  final reuse = _ReuseBatch();
  var reused = 0;
  for (final f in files) {
    final name = f.fileName.split(RegExp(r'[\\/]')).last;
    final out = safeModpackTarget(modsDir, name);
    if (out == null) {
      parseMissing.add(ModpackMissingFile(name, '非法文件名'));
      continue;
    }
    final dec = _decideLocalReuse(localIndex, out, 'mods/$name', size: f.size);
    if (dec.kind == _ReuseDecision.exists) {
      reused++;
      continue;
    }
    NetFile buildTask() => NetFile(
          DlSources.forFile(f.url),
          out,
          checker: FileChecker(actualSize: f.size),
        );

    if (dec.kind == _ReuseDecision.copy) {
      reuse.defer(dec.src, out, () => tasks.add(buildTask()));
      continue;
    }
    tasks.add(buildTask());
  }
  reused += await reuse.flush();
  final int failedCount;
  final List<String> failedPaths;
  final bool wasCancelled;
  if (manager != null) {
    final session = await manager.runNetTask(
      '下载整合包文件（$name）',
      tasks,
      concurrency: _kPackDownloadConcurrency,
      onProgress: onProgress,
      cancel: cancel,
      gate: gate,
    );
    wasCancelled = session.cancelled;
    final failed = session.items
        .where((e) => e.status == DownloadItemStatus.failed)
        .toList();
    failedCount = failed.length;
    failedPaths = failed.map((e) => e.path ?? e.id).toList();
  } else {
    final task = NetTask(tasks);
    await task.run(
      concurrency: _kPackDownloadConcurrency,
      onProgress: onProgress,
      cancel: cancel,
      gate: (j) async {
        if (gate != null) await gate();
      },
    );
    wasCancelled = task.isCancelled;
    failedCount = task.failed;
    failedPaths = task.failedFiles;
  }
  if (wasCancelled) throw const NetCancelled();
  if (failedCount > 0) onFailures?.call(failedCount);
  final missing = <ModpackMissingFile>[
    ...parseMissing,
    for (final p in failedPaths)
      ModpackMissingFile(p.split(RegExp(r'[\\/]')).last, '所有下载源均失败或校验不通过'),
  ];
  if (missing.isNotEmpty) onMissing?.call(missing);
  if (optionalMods.isNotEmpty) onOptionalMods?.call(optionalMods);

  // overrides 提取与落盘整段丢后台 isolate：zip inflate + 逐文件写入不再
  // 占主线程。
  final copied = await _writeCurseforgeOverridesInIsolate(
    bytes,
    mcDir,
    m,
    packPrefix,
  );
  return (tasks.length - failedCount + copied + reused, name);
}

/// 后台把 CurseForge 清单包里的 overrides 内容落到 [mcDir]。
/// 返回写入的文件数；非法路径抛 Exception。
Future<int> _writeCurseforgeOverridesInIsolate(
  List<int> bytes,
  String mcDir,
  Map<String, dynamic> m,
  String packPrefix,
) async {
  final r = await Isolate.run(() {
    try {
      final zip = ZipDecoder().decodeBytes(bytes);
      return (
        n: _writeCurseforgeOverrides(zip, mcDir, m, packPrefix),
        err: null,
      );
    } catch (e) {
      return (n: 0, err: _isoErrText(e));
    }
  });
  if (r.err != null) throw Exception(r.err);
  return r.n;
}

/// [_writeCurseforgeOverridesInIsolate] 的同步实现（isolate 内执行）。
int _writeCurseforgeOverrides(
  Archive zip,
  String mcDir,
  Map<String, dynamic> m,
  String packPrefix,
) {
  // manifest 里 overrides 可写成 "overrides/sub"：整段都是包内前缀，
  // 剥掉它之后才是相对游戏根目录的路径（旧实现 replaceAll('/', '') 是错的）。
  final ovParts = '${m['overrides'] ?? 'overrides'}'
      .replaceAll('\\', '/')
      .split('/')
      .where((s) => s.isNotEmpty && s != '.' && s != '..')
      .toList();
  // 清单可能在一级目录下（MyPack/manifest.json），overrides 与之同级。
  var prefix = '$packPrefix${ovParts.isEmpty ? 'overrides' : ovParts.join('/')}/';

  // 兼容「展平的 CurseForge 包」：一键汉化的重打包产物把 overrides 内容
  // 提到了 zip 根（mods/、config/、kubejs/ 直接位于顶层），但 manifest 的
  // overrides 字段还写着 "overrides"。严格按前缀匹配会一个文件都取不到，
  // 装出来的实例只有从 CF 下的 Mod，没有配置/资源包，游戏起来就是一堆
  // 默认配置。若包内没有任何该前缀条目，就按「已展平」处理——把清单同级
  // 的内容当 overrides 读，同时排除 manifest / modlist 这些清单文件。
  final prefixLow = prefix.toLowerCase();
  final hasPrefixed = zip.files.any(
    (f) => f.name.replaceAll(r'\', '/').toLowerCase().startsWith(prefixLow),
  );
  final flattened = !hasPrefixed;
  if (flattened) prefix = '';
  const rootMeta = <String>{
    'manifest.json',
    'modlist.html',
    'modrinth.index.json',
    'mcbbs.packmeta',
    'mmc-pack.json',
    'modpack.json',
  };
  var copied = 0;
  for (final f in zip.files) {
    final n = f.name.replaceAll(r'\', '/');
    if (n.endsWith('/')) continue;
    String rel;
    if (flattened) {
      // 展平包：内容与清单同级。清单带目录前缀时先剥掉前缀，
      // 否则会把 MyPack/mods/xx.jar 原样铺进实例根目录。
      rel = n;
      if (packPrefix.isNotEmpty) {
        if (!n.toLowerCase().startsWith(packPrefix.toLowerCase())) continue;
        rel = n.substring(packPrefix.length);
      }
      if (rel.isEmpty || rootMeta.contains(rel.toLowerCase())) continue;
    } else {
      if (!n.toLowerCase().startsWith(prefixLow)) continue;
      rel = n.substring(prefix.length);
      if (rel.isEmpty) continue;
    }
    final out = safeModpackTarget(mcDir, rel);
    if (out == null) throw Exception('整合包 overrides 含非法路径：$rel');
    // mods 下已存在的 jar（通常是上一轮汉化产物）不被 overrides 覆盖。
    if (rel.toLowerCase().startsWith('mods/') && File(out).existsSync()) {
      continue;
    }
    final parent = Directory(File(out).parent.path);
    if (!parent.existsSync()) parent.createSync(recursive: true);
    File(out).writeAsBytesSync(f.content);
    copied++;
  }
  return copied;
}

/// 安装 MCBBS 整合包（`mcbbs.packmeta`，或带 `addons` 的 `manifest.json`）。
///
/// `addons[]` 是远端文件清单：条目形如 `238222:4576555`（CurseForge
/// projectID:fileID），需要联网解析直链，与 CurseForge 分支共用
/// [_resolveCfLinks]；`forge` / `game` 这类声明加载器与版本的条目不下载。
/// 包内内容（config、资源包等）在 overrides/ 或清单同级目录，直接复制。
Future<(int, String)> _installMcbbsBytes(
  List<int> bytes,
  String mcDir, {
  required String manifestEntry,
  String packPrefix = '',

  /// 已由后台 isolate 解析好的清单；为空时回退到主线程解码 [bytes]。
  Map<String, dynamic>? manifestJson,
  DownloadManager? manager,
  void Function(NetProgress)? onProgress,
  bool Function()? cancel,
  void Function(int failed)? onFailures,
  void Function(List<ModpackMissingFile> missing)? onMissing,
  void Function(List<String> paths)? onOptionalMods,
  CfLinkCache? linkCache,
  bool includeOptionalMods = false,
  bool requireVersion = true,
  List<String> versionRoots = const [],
  List<String> reuseModRoots = const [],
  Future<void> Function()? gate,
}) async {
  final m = manifestJson ??
      _packJsonFromEntry(ZipDecoder().decodeBytes(bytes), manifestEntry);
  final manifest =
      m['manifest'] is Map ? Map<String, dynamic>.from(m['manifest'] as Map) : m;
  final name = '${manifest['name'] ?? m['name'] ?? 'modpack'}';
  final mcVersion = packManifestMcVersion(m);
  if (requireVersion &&
      mcVersion.isNotEmpty &&
      !_hasInstalledVersion(mcVersion, mcDir, versionRoots)) {
    throw Exception('整合包需要 Minecraft $mcVersion，请先在游戏中心安装该版本');
  }

  final addons = m['addons'];
  final pending = <(int, int)>[];
  final parseMissing = <ModpackMissingFile>[];
  final optionalMods = <String>[];
  if (addons is List) {
    for (final e in addons.whereType<Map>()) {
      final id = e['id'];
      // forge / game / fabric-loader 这些是版本与加载器声明，不是 Mod。
      if (isMcbbsLoaderOrGameAddon(id)) continue;
      final pair = parseMcbbsAddonId(id);
      if (pair == null) {
        parseMissing.add(ModpackMissingFile(
          '$id',
          '无法识别的 addons 条目（非 CurseForge 文件引用），需手动安装',
        ));
        continue;
      }
      if (e['required'] == false && !includeOptionalMods) {
        optionalMods.add('${pair.$1}:${pair.$2}');
        continue;
      }
      pending.add(pair);
    }
  }
  final files = await _resolveCfLinks(
    pending,
    cancel: cancel,
    linkCache: linkCache,
    onProgress: onProgress,
    parseMissing: parseMissing,
  );

  final sep = Platform.pathSeparator;
  final modsDir = '$mcDir${sep}mods';
  if (files.isNotEmpty && !Directory(modsDir).existsSync()) {
    Directory(modsDir).createSync(recursive: true);
  }
  final tasks = <NetFile>[];
  final localIndex = await _scanLocalModIndexInIsolate([mcDir, ...reuseModRoots]);
  final reuse = _ReuseBatch();
  var reused = 0;
  for (final f in files) {
    final fileName = f.fileName.split(RegExp(r'[\\/]')).last;
    final out = safeModpackTarget(modsDir, fileName);
    if (out == null) {
      parseMissing.add(ModpackMissingFile(fileName, '非法文件名'));
      continue;
    }
    final dec =
        _decideLocalReuse(localIndex, out, 'mods/$fileName', size: f.size);
    if (dec.kind == _ReuseDecision.exists) {
      reused++;
      continue;
    }
    NetFile buildTask() => NetFile(
          DlSources.forFile(f.url),
          out,
          checker: FileChecker(actualSize: f.size),
        );

    if (dec.kind == _ReuseDecision.copy) {
      reuse.defer(dec.src, out, () => tasks.add(buildTask()));
      continue;
    }
    tasks.add(buildTask());
  }
  reused += await reuse.flush();

  var failedCount = 0;
  var failedPaths = const <String>[];
  if (tasks.isNotEmpty) {
    final r = await _downloadPackTasks(
      tasks,
      name,
      manager: manager,
      onProgress: onProgress,
      cancel: cancel,
      gate: gate,
    );
    failedCount = r.$1;
    failedPaths = r.$2;
  }
  if (failedCount > 0) onFailures?.call(failedCount);
  final missing = <ModpackMissingFile>[
    ...parseMissing,
    for (final p in failedPaths)
      ModpackMissingFile(
        p.split(RegExp(r'[\\/]')).last,
        '所有下载源均失败或校验不通过',
      ),
  ];
  if (missing.isNotEmpty) onMissing?.call(missing);
  if (optionalMods.isNotEmpty) onOptionalMods?.call(optionalMods);

  final copied = await _copyPackContentInIsolate(
    bytes,
    mcDir,
    packPrefix,
    skipEntries: {manifestEntry},
  );
  return (tasks.length - failedCount + reused + copied, name);
}

/// 安装 MultiMC/Prism（mmc-pack.json）与 HMCL（modpack.json）整合包。
///
/// 这两种清单只描述版本与加载器，没有远端文件列表，包内 mods/config 要么
/// 在 overrides/、要么在 .minecraft/、要么直接铺在清单同级目录。整包复制
/// 即可，不再要求包里额外带一份 CurseForge / Modrinth 清单。
///
/// 解码 zip、解析清单、取实例名、逐文件写盘全部在后台 isolate；主线程只做
/// 版本校验和结果判定。
Future<(int, String)> _installContentOnlyBytes(
  List<int> bytes,
  String mcDir, {
  required ModpackKind kind,
  required String manifestEntry,
  String packPrefix = '',
  bool requireVersion = true,
  List<String> versionRoots = const [],
}) async {
  final r = await Isolate.run(() {
    try {
      final zip = ZipDecoder().decodeBytes(bytes);
      final m = _packJsonFromEntry(zip, manifestEntry);
      var name = '${m['name'] ?? ''}'.trim();
      var mcVersion = '';
      if (kind == ModpackKind.mmc) {
        final comps = m['components'];
        if (comps is List) {
          for (final c in comps.whereType<Map>()) {
            if ('${c['uid'] ?? ''}'.toLowerCase() == 'net.minecraft') {
              mcVersion = '${c['version'] ?? ''}'.trim();
            }
          }
        }
      } else {
        mcVersion = '${m['minecraft'] ?? m['mcVersion'] ?? m['gameVersion'] ?? ''}'
            .trim();
        if (mcVersion.isEmpty) {
          final ver = m['version'];
          final id = ver is Map ? '${ver['id'] ?? ''}' : '';
          final match = RegExp(r'\d+\.\d+(?:\.\d+)?').firstMatch(id);
          if (match != null) mcVersion = match.group(0)!;
        }
      }
      if (name.isEmpty) {
        // MultiMC 的实例名写在同级 instance.cfg 的 name= 里。
        name = _instanceCfgName(zip, packPrefix) ?? 'modpack';
      }
      final copied = _copyPackContent(
        zip,
        mcDir,
        packPrefix,
        skipEntries: {manifestEntry},
      );
      return (
        copied: copied,
        name: name,
        mcVersion: mcVersion,
        err: null,
      );
    } catch (e) {
      return (copied: 0, name: '', mcVersion: '', err: _isoErrText(e));
    }
  });
  if (r.err != null) throw Exception(r.err);
  if (requireVersion &&
      r.mcVersion.isNotEmpty &&
      !_hasInstalledVersion(r.mcVersion, mcDir, versionRoots)) {
    throw Exception('整合包需要 Minecraft ${r.mcVersion}，请先在游戏中心安装该版本');
  }
  if (r.copied == 0) {
    throw Exception('整合包内没有可安装的内容（mods / config / overrides 全空）');
  }
  return (r.copied, r.name);
}

/// 后台把精简包里的游戏内容复制进 [mcDir]（MCBBS 包使用）。
Future<int> _copyPackContentInIsolate(
  List<int> bytes,
  String mcDir,
  String packPrefix, {
  Set<String> skipEntries = const {},
}) async {
  final r = await Isolate.run(() {
    try {
      final zip = ZipDecoder().decodeBytes(bytes);
      return (
        n: _copyPackContent(zip, mcDir, packPrefix, skipEntries: skipEntries),
        err: null,
      );
    } catch (e) {
      return (n: 0, err: _isoErrText(e));
    }
  });
  if (r.err != null) throw Exception(r.err);
  return r.n;
}

/// 从 MultiMC 的 instance.cfg 里取实例名（`name=xxx` 一行）。
String? _instanceCfgName(Archive zip, String packPrefix) {
  final target = '${packPrefix}instance.cfg'.toLowerCase();
  for (final f in zip.files) {
    if (f.name.replaceAll(r'\', '/').toLowerCase() != target) continue;
    try {
      final text = utf8.decode(f.content, allowMalformed: true);
      final match =
          RegExp(r'^\s*name\s*=\s*(.+)$', multiLine: true).firstMatch(text);
      final name = match?.group(1)?.trim() ?? '';
      if (name.isNotEmpty) return name;
    } catch (_) {}
  }
  return null;
}

/// 把包内游戏内容复制进 [mcDir]。
///
/// 来源按 `overrides/` → `client-overrides/` → `.minecraft/` → 清单同级目录
/// 的顺序取第一个非空的，剥掉前缀后落盘；都不匹配时按「平铺包」处理，只
/// 认顶层已知内容目录（mods / config / kubejs…），避免把说明文档、截图之类的
/// 杂物也铺进游戏根。`versions/` `libraries/` `assets/` 由游戏本体准备流程
/// 负责，这里跳过，避免把上 GB 的文件再写一遍。
int _copyPackContent(
  Archive zip,
  String mcDir,
  String packPrefix, {
  Set<String> skipEntries = const {},
}) {
  final p = packPrefix.toLowerCase();
  final candidates = <String>[
    '${p}overrides/',
    '${p}client-overrides/',
    '$p.minecraft/',
    p,
  ];
  var chosen = '';
  for (final c in candidates) {
    if (c.isEmpty) continue;
    final has = zip.files.any((f) {
      final n = f.name.replaceAll(r'\', '/').toLowerCase();
      return !n.endsWith('/') &&
          n.startsWith(c) &&
          n.length > c.length &&
          !skipEntries.any((s) => s.toLowerCase() == n);
    });
    if (has) {
      chosen = c;
      break;
    }
  }
  // 平铺包：内容直接放在清单同级，没有任何 overrides/.minecraft 外壳。
  final loose = chosen.isEmpty;
  const contentDirs = {
    'mods',
    'config',
    'defaultconfigs',
    'kubejs',
    'resourcepacks',
    'shaderpacks',
    'saves',
    'customnpcs',
    'tacz',
    'local',
    'scripts',
    'openloader',
    'patchouli',
    'structures',
    'datapacks',
  };
  const skipDirs = {'versions', 'libraries', 'assets'};
  // 平铺包根目录里的启动器元数据/清单不搬进实例根（MultiMC 的
  // instance.cfg、HMCL modpack.json、MCBBS packmeta 等）。
  const skipRootFiles = {
    'instance.cfg',
    'mmc-pack.json',
    'modpack.json',
    'mcbbs.packmeta',
    'manifest.json',
    'modlist.html',
  };
  // 平铺包根目录下的关键配置文件（options.txt 等）也要保留；只认这几个
  // 明确属于游戏实例的文件，避免把说明文档/截图铺进实例根。
  const rootContentFiles = {
    'options.txt',
    'optionsof.txt',
    'optionsshaders.txt',
    'servers.dat',
  };
  final skipLow = skipEntries.map((s) => s.toLowerCase()).toSet();
  var copied = 0;
  for (final f in zip.files) {
    final n = f.name.replaceAll(r'\', '/');
    if (n.endsWith('/')) continue;
    final low = n.toLowerCase();
    if (skipLow.contains(low)) continue;
    String rel;
    if (loose) {
      if (p.isNotEmpty) {
        if (!low.startsWith(p)) continue;
        rel = n.substring(p.length);
      } else {
        rel = n;
      }
      final relLow = rel.toLowerCase();
      final isRootFile = !relLow.contains('/') && rootContentFiles.contains(relLow);
      if (!relLow.contains('/') && skipRootFiles.contains(relLow)) continue;
      if (rel.isEmpty ||
          (!isRootFile && !contentDirs.contains(relLow.split('/').first))) {
        continue;
      }
    } else {
      if (!low.startsWith(chosen)) continue;
      rel = n.substring(chosen.length);
    }
    if (rel.isEmpty) continue;
    if (skipDirs.contains(rel.toLowerCase().split('/').first)) continue;
    final out = safeModpackTarget(mcDir, rel);
    if (out == null) throw Exception('整合包内容含非法路径：$rel');
    // mods 下已存在的 jar（通常是上一轮汉化产物）不覆盖，避免重装抹掉汉化。
    if (rel.toLowerCase().startsWith('mods/') && File(out).existsSync()) {
      continue;
    }
    final parent = Directory(File(out).parent.path);
    if (!parent.existsSync()) parent.createSync(recursive: true);
    File(out).writeAsBytesSync(f.content);
    copied++;
  }
  return copied;
}

/// 统一下载整合包文件清单，返回 (失败数, 失败路径)。取消时抛 [NetCancelled]。
Future<(int, List<String>)> _downloadPackTasks(
  List<NetFile> tasks,
  String name, {
  DownloadManager? manager,
  void Function(NetProgress)? onProgress,
  bool Function()? cancel,
  Future<void> Function()? gate,
}) async {
  final int failedCount;
  final List<String> failedPaths;
  final bool wasCancelled;
  if (manager != null) {
    final session = await manager.runNetTask(
      '下载整合包文件（$name）',
      tasks,
      concurrency: _kPackDownloadConcurrency,
      onProgress: onProgress,
      cancel: cancel,
      gate: gate,
    );
    wasCancelled = session.cancelled;
    final failed = session.items
        .where((e) => e.status == DownloadItemStatus.failed)
        .toList();
    failedCount = failed.length;
    failedPaths = failed.map((e) => e.path ?? e.id).toList();
  } else {
    final task = NetTask(tasks);
    await task.run(
      concurrency: _kPackDownloadConcurrency,
      onProgress: onProgress,
      cancel: cancel,
      gate: (j) async {
        if (gate != null) await gate();
      },
    );
    wasCancelled = task.isCancelled;
    failedCount = task.failed;
    failedPaths = task.failedFiles;
  }
  if (wasCancelled) throw const NetCancelled();
  return (failedCount, failedPaths);
}

String _mrType(CenterKind k) => switch (k) {
      CenterKind.mod => 'mod',
      CenterKind.resourcepack => 'resourcepack',
      // Modrinth 的项目类型是 shader（不是 shaderpack），写成 shaderpack 时
      // facet 永远命中 0 条，光影搜索结果会是空的。
      CenterKind.shader => 'shader',
      CenterKind.modpack => 'modpack',
      CenterKind.datapack => 'datapack',
    };

int _cfClass(CenterKind k) => switch (k) {
      CenterKind.mod => 6,
      CenterKind.resourcepack => 12,
      CenterKind.shader => 6552,
      CenterKind.modpack => 4471,
      CenterKind.datapack => 6945,
    };

String _cfPath(CenterKind k) => switch (k) {
      CenterKind.mod => 'mc-mods',
      CenterKind.resourcepack => 'texture-packs',
      CenterKind.shader => 'shader-packs',
      CenterKind.modpack => 'modpacks',
      CenterKind.datapack => 'data-packs',
    };

int? _cfLoader(String loader) => switch (loader.toLowerCase()) {
      'forge' => 1,
      'fabric' => 4,
      'quilt' => 5,
      'neoforge' => 6,
      _ => null,
    };

/// CurseForge 搜索结果 latestFilesIndexes[].modLoader 数字码 → 统一小写名。
String _cfLoaderName(int code) => switch (code) {
      1 => 'forge',
      4 => 'fabric',
      5 => 'quilt',
      6 => 'neoforge',
      _ => '',
    };

Future<dynamic> _getJson(String url) async {
  final client = newHttpClient();
  try {
    final r = await client
        .get(Uri.parse(url), headers: _ua)
        .timeout(const Duration(seconds: 30));
    if (r.statusCode != 200) {
      throw Exception('HTTP ${r.statusCode}：$url');
    }
    return jsonDecode(utf8.decode(r.bodyBytes));
  } finally {
    client.close();
  }
}

/// CurseForge 元数据：公益镜像优先（免 Key），失败/无数据带 Key 回退官方 API。
/// 与 [resolveCfModLink] 共用同一个 Key 池，撞 429 就换下一枚继续查。
Future<dynamic> _getCfJson(String path) async {
  final pool = cfApiKeyPool;
  final client = newHttpClient();
  try {
    final mirrorUri = Uri.parse('$_cfApi$path');
    var mirror = await client
        .get(mirrorUri, headers: _ua)
        .timeout(const Duration(seconds: 30));
    // 镜像限流按 IP 算，换 Key 没用；等一秒重试镜像比直接转官方更省额度。
    if (mirror.statusCode == 429) {
      final wait = int.tryParse(mirror.headers['retry-after'] ?? '') ?? 0;
      await Future<void>.delayed(
          Duration(seconds: wait > 0 && wait <= 3 ? wait : 1));
      mirror = await client
          .get(mirrorUri, headers: _ua)
          .timeout(const Duration(seconds: 30));
    }
    if (mirror.statusCode == 200) {
      final decoded = jsonDecode(utf8.decode(mirror.bodyBytes));
      final data = decoded is Map ? decoded['data'] : null;
      if (data is List && data.isNotEmpty) return decoded;
    }

    if (!pool.hasUsable) {
      throw Exception('CurseForge 镜像无数据，且已配置的 Key 全部失效');
    }
    var tried = 0;
    while (tried < 8) {
      final key = pool.current();
      if (key == null || key.isEmpty) break;
      if (pool.allThrottled) {
        throw Exception('CurseForge Key 全部限流，请稍后再试');
      }
      tried++;
      await pool.throttle();
      final official = await client
          .get(
            Uri.parse('$_cfOfficialApi$path'),
            headers: {..._ua, 'x-api-key': key},
          )
          .timeout(const Duration(seconds: 30));
      if (official.statusCode == 200) {
        return jsonDecode(utf8.decode(official.bodyBytes));
      }
      if (official.statusCode == 429) {
        pool.markThrottled(key);
        continue;
      }
      if (official.statusCode == 401 || official.statusCode == 403) {
        pool.markInvalid(key);
        continue;
      }
      throw Exception('CurseForge 官方 API HTTP ${official.statusCode}');
    }
    throw Exception('CurseForge 官方 API 无可用 Key');
  } finally {
    client.close();
  }
}
