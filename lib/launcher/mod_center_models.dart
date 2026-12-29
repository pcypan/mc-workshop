part of 'mod_center.dart';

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
