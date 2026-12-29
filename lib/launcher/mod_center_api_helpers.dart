part of 'mod_center.dart';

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
