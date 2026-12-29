part of 'mod_center.dart';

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
