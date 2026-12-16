/// 下载与安装：原版、Fabric/Quilt、Forge/NeoForge、资源补全。
///
/// 国内网络优先走 BMCLAPI 镜像（Mojang 官方域在国内经常龟速/超时），
/// 镜像失败自动回退官方地址；所有下载都支持取消与进度回调。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../core/http_client.dart' show newHttpClient;
import '../core/zip_path_guard.dart' show isSafeRelativeZipPath;
import 'download_coordinator.dart' show DownloadCoordinator;
import 'java_runtime.dart'
    show JavaInfo, findJavaRuntimesInIsolate, recommendedJavaMajor;
import 'launch_plan.dart' show kLaunchFeaturesForRepair;
import 'net_engine.dart';
import 'channel_health.dart';
import 'byte_token_bucket.dart';
import 'version_meta.dart';

/// 下载阶段（UI 直接显示 label）。
class DownloadTaskProgress {
  final String stage;
  final int done;
  final int total;
  final String message;
  const DownloadTaskProgress(this.stage, this.done, this.total, this.message);

  double get ratio => total <= 0 ? 0 : (done / total).clamp(0.0, 1.0);
}

class DownloadCancelledError implements Exception {
  const DownloadCancelledError();
  @override
  String toString() => '已取消';
}

/// 镜像开关：true = BMCLAPI（默认，国内快），false = 官方。
class DownloadSource {
  final bool useMirror;
  const DownloadSource({this.useMirror = true});

  static const _map = <String, String>{
    'https://piston-meta.mojang.com': 'https://bmclapi2.bangbang93.com',
    'https://launchermeta.mojang.com': 'https://bmclapi2.bangbang93.com',
    'https://launcher.mojang.com': 'https://bmclapi2.bangbang93.com',
    'https://piston-data.mojang.com': 'https://bmclapi2.bangbang93.com',
    'https://libraries.minecraft.net': 'https://bmclapi2.bangbang93.com/maven',
    'https://resources.download.minecraft.net':
        'https://bmclapi2.bangbang93.com/assets',
    'https://maven.minecraftforge.net': 'https://bmclapi2.bangbang93.com/maven',
    'https://files.minecraftforge.net/maven':
        'https://bmclapi2.bangbang93.com/maven',
    'https://maven.neoforged.net/releases':
        'https://bmclapi2.bangbang93.com/maven',
    'https://maven.fabricmc.net': 'https://bmclapi2.bangbang93.com/maven',
  };

  String rewrite(String url) {
    if (!useMirror) return url;
    for (final e in _map.entries) {
      if (url.startsWith(e.key)) {
        return url.replaceFirst(e.key, e.value);
      }
    }
    return url;
  }
}

/// 版本清单里的一条。
class RemoteVersion {
  final String id;
  final String type;
  final String url;
  final DateTime? releaseTime;
  const RemoteVersion(this.id, this.type, this.url, this.releaseTime);

  bool get isRelease => type == 'release';
}

const _ua = {'User-Agent': 'MCModLocalizer/4.0 (launcher module)'};

Future<Map<String, dynamic>> _getJson(
  String url, {
  int timeout = 30,
  bool Function()? cancel,
}) async {
  if (cancel?.call() == true) throw const DownloadCancelledError();
  final client = newHttpClient();
  try {
    final resp = await client
        .get(Uri.parse(url), headers: _ua)
        .timeout(Duration(seconds: timeout));
    if (resp.statusCode != 200) {
      throw Exception('HTTP ${resp.statusCode}：$url');
    }
    return Map<String, dynamic>.from(
      jsonDecode(utf8.decode(resp.bodyBytes)) as Map,
    );
  } finally {
    client.close();
  }
}

/// JSON 元数据请求的候选地址：镜像优先，原址兜底。
///
/// 单独抽出来便于测试断言候选顺序（真实请求依赖网络，不适合进单测）。
List<String> jsonSourceUrls(DownloadSource source, String url) {
  final mirrored = source.rewrite(url);
  return mirrored == url ? [url] : [mirrored, url];
}

/// 取远端 JSON：镜像优先，失败回退原址。
///
/// BMCLAPI 偶发整站不可达（连接直接失败）。版本 json、加载器 profile 这类
/// 元数据只走一次镜像且原先没有兜底，一旦镜像挂了整条安装流程就断在
/// 「版本描述」阶段，看起来像「4 个阶段全失败」。这里统一补上原址重试。
Future<Map<String, dynamic>> _getJsonWithFallback(
  DownloadSource source,
  String url, {
  bool Function()? cancel,
  int timeoutSeconds = 30,
}) async {
  final candidates = jsonSourceUrls(source, url);
  Object? lastError;
  for (var i = 0; i < candidates.length; i++) {
    try {
      return await _getJson(
        candidates[i],
        cancel: cancel,
        timeout: timeoutSeconds,
      );
    } catch (e) {
      lastError = e;
      // 镜像不通就落回原址；原址也失败才真正抛错。
    }
  }
  throw lastError ?? Exception('无法获取 $url');
}

/// 版本清单的内存缓存：安装页、原版游戏页、整合包安装都要这份 manifest
/// （约 200 KB）。几个入口连着打开时重复拉取既慢又容易被限速，这里按
/// 「镜像开关」缓存 3 分钟；用户点「刷新列表」时传 [force] 绕过缓存。
List<RemoteVersion>? _manifestCache;
DateTime _manifestCachedAt = DateTime.fromMillisecondsSinceEpoch(0);
bool _manifestCacheMirror = true;
const Duration _manifestTtl = Duration(minutes: 3);

/// 拉取全部可用版本（含快照），镜像优先。
Future<List<RemoteVersion>> fetchVersionManifest(
  DownloadSource source, {
  bool Function()? cancel,
  bool force = false,
  int timeoutSeconds = 30,
}) async {
  final cached = _manifestCache;
  if (!force &&
      cached != null &&
      _manifestCacheMirror == source.useMirror &&
      DateTime.now().difference(_manifestCachedAt) < _manifestTtl) {
    return cached;
  }
  const official =
      'https://piston-meta.mojang.com/mc/game/version_manifest_v2.json';
  final j = await _getJsonWithFallback(
    source,
    official,
    cancel: cancel,
    timeoutSeconds: timeoutSeconds,
  );
  final list = j['versions'];
  if (list is! List) return const [];
  final out = <RemoteVersion>[];
  for (final e in list) {
    if (e is! Map) continue;
    out.add(
      RemoteVersion(
        '${e['id'] ?? ''}',
        '${e['type'] ?? 'release'}',
        '${e['url'] ?? ''}',
        DateTime.tryParse('${e['releaseTime'] ?? ''}'),
      ),
    );
  }
  _manifestCache = out;
  _manifestCachedAt = DateTime.now();
  _manifestCacheMirror = source.useMirror;
  return out;
}

/// 按 PCL 的 DlSource* 规则把一个官方 URL 展开成候选源。
///
/// 关掉镜像时只保留原址；Mod 平台 CDN、Adoptium 等不走 MC 镜像。
List<String> _sourceUrls(DownloadSource source, String url) {
  if (!source.useMirror) return [url];
  if (url.startsWith('https://resources.download.minecraft.net') ||
      url.startsWith('http://resources.download.minecraft.net') ||
      url.startsWith('https://piston-data.mojang.com/') &&
          url.contains('/assets/')) {
    return DlSources.resource(url);
  }
  if (url.contains('libraries.minecraft.net') ||
      url.contains('maven.minecraftforge.net') ||
      url.contains('maven.neoforged.net') ||
      url.contains('maven.fabricmc.net') ||
      url.contains('maven.quiltmc.org') ||
      url.contains('files.minecraftforge.net') ||
      url.contains('bmclapi2.bangbang93.com/maven')) {
    return DlSources.library(url);
  }
  if (url.contains('piston-meta.mojang.com') ||
      url.contains('piston-data.mojang.com') ||
      url.contains('launchermeta.mojang.com') ||
      url.contains('launcher.mojang.com')) {
    return DlSources.launcherOrMeta(url);
  }
  return DlSources.mod(url);
}

/// 单个文件下载：PCL 引擎（多源回退 + 断点续传 + 分块 + SHA1/MD5 校验）。
/// [expectSize] 与 [hash] 来自版本清单，缺失时退化为最小尺寸检查。
///
/// [coordinator] 传入后同一目标路径的下载会 single-flight 串行化：整合包
/// 安装里「原版依赖库」与「Forge 支持库预取」会并行跑、库文件大面积重叠，
/// 两条链路同时写同一个 `.part` 会互相删文件导致校验失败。
Future<void> fetchFile(
  DownloadSource source,
  String url,
  String outPath, {
  void Function(int done, int total)? onBytes,
  bool Function()? cancel,
  Future<void> Function()? gate,
  Future<void> Function(int bytes)? throttle,
  int expectSize = 0,
  String? hash,
  /// 批次级通道健康：同一批文件共享一个实例，某通道连续失败后整批跳过。
  ChannelHealth? health,
  /// 同路径下载协调器（可选）：并行安装链路共用同一个实例避免写冲突。
  DownloadCoordinator? coordinator,
}) async {
  Future<void> run() async {
    final file = NetFile(
      _sourceUrls(source, url),
      outPath,
      checker: FileChecker(
        minSize: expectSize > 0 ? expectSize : 1,
        actualSize: expectSize,
        hash: hash,
      ),
      health: health,
    );
    await file.download(
      onProgress: (p) => onBytes?.call(p.done, p.total),
      cancel: cancel,
      gate: gate,
      throttle: throttle,
    );
  }

  if (coordinator != null) {
    await coordinator.runExclusive(outPath, run);
    return;
  }
  await run();
}

/// 资源索引后台检查的结果。
class AssetIndexUpdateResult {
  /// 是否真的替换了本地索引文件。
  final bool updated;
  /// 面向日志的简短说明（成功 / 已是最新 / 无下载地址）。
  final String detail;

  const AssetIndexUpdateResult({
    required this.updated,
    required this.detail,
  });
}

/// 后台检查并按需更新资源索引。
///
/// 与启动体检的「缺失才下载」不同：这里的目的是让已安装的索引保持最新
/// （PCL AssetsIndexExistsBehaviour 的后台态）。写入走 `<目标>.tmp` 临时文件，
/// 校验通过后才复制到目标位置；下载/校验失败时**保留旧索引**，绝不破坏
/// 正在使用的文件，也不阻塞启动流程。
///
/// [force] 对应「总是下载」策略：忽略本地已有文件强制刷新。
Future<AssetIndexUpdateResult> refreshAssetIndexInBackground(
  String mcDir,
  String versionId, {
  bool force = false,
  bool useMirror = true,
  bool Function()? cancel,
}) async {
  final sep = Platform.pathSeparator;
  final meta = VersionMeta.load('$mcDir${sep}versions', versionId);
  final id = resolveAssetIndexId(meta);
  final target = '$mcDir${sep}assets${sep}indexes$sep$id.json';

  final rawAi = meta.raw['assetIndex'];
  final ai = rawAi is Map ? Map<String, dynamic>.from(rawAi) : null;
  final url = meta.assetIndexUrl ?? ai?['url'] as String?;
  if (url == null || url.isEmpty) {
    return AssetIndexUpdateResult(
      updated: false,
      detail: '版本 $versionId 没有资源索引下载地址，跳过后台更新',
    );
  }
  final size = (ai?['size'] as num?)?.toInt() ?? 0;
  final hash = ai?['sha1'] as String?;
  final checker = FileChecker(
    minSize: size > 0 ? size : 1,
    actualSize: size,
    hash: hash,
    isJson: true,
  );
  if (!force && checker.verify(target) == null) {
    return const AssetIndexUpdateResult(
      updated: false,
      detail: '资源索引已是最新',
    );
  }

  final tmp = '$target.tmp';
  try {
    await fetchFile(
      DownloadSource(useMirror: useMirror),
      url,
      tmp,
      expectSize: size,
      hash: hash,
      cancel: cancel,
    );
    final bad = checker.verify(tmp);
    if (bad != null) throw Exception('临时索引校验失败：$bad');
    Directory(File(target).parent.path).createSync(recursive: true);
    // Windows 下 rename 不能覆盖已存在文件：先移走旧文件再复制。
    // 走到这里说明新索引已完整校验通过，旧文件不再需要。
    final old = File('$target.old');
    final targetFile = File(target);
    if (targetFile.existsSync()) {
      if (old.existsSync()) old.deleteSync();
      targetFile.renameSync(old.path);
    }
    try {
      File(tmp).copySync(target);
      if (old.existsSync()) old.deleteSync();
    } catch (e) {
      // 复制失败时把旧文件还原，绝不留下「索引缺失」的中间态。
      if (old.existsSync() && !targetFile.existsSync()) {
        old.renameSync(target);
      }
      rethrow;
    }
    return AssetIndexUpdateResult(
      updated: true,
      detail: '资源索引 $id 已后台更新',
    );
  } catch (e) {
    return AssetIndexUpdateResult(
      updated: false,
      detail: '资源索引后台更新失败（保留旧文件）：$e',
    );
  } finally {
    try {
      final f = File(tmp);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }
}

/// 并发池：固定并发跑完所有任务，任一失败不中断其余（返回失败列表）。
Future<List<String>> runPool<T>(
  List<T> items,
  Future<void> Function(T item) worker, {
  int concurrency = 8,
  bool Function()? cancel,
}) async {
  final errors = <String>[];
  var next = 0;
  Future<void> lane() async {
    while (true) {
      if (cancel?.call() == true) return;
      final i = next++;
      if (i >= items.length) return;
      try {
        await worker(items[i]);
      } catch (e) {
        errors.add('$e');
      }
    }
  }

  final lanes = <Future<void>>[];
  for (var i = 0; i < concurrency && i < items.length; i++) {
    lanes.add(lane());
  }
  await Future.wait(lanes);
  return errors;
}

/// 安装原版：[onProgress] 覆盖 json / client.jar / 库 / 资源四个阶段。
Future<void> installVanilla(
  String mcDir,
  RemoteVersion version,
  DownloadSource source, {
  void Function(DownloadTaskProgress)? onProgress,
  bool Function()? cancel,
  /// 协作式暂停门：暂停时停在分块/下一个请求前，恢复或取消后继续。
  Future<void> Function()? gate,
  /// 同路径下载协调器：与 Forge 支持库预取并行时共用，避免并发写同一 `.part`。
  DownloadCoordinator? coordinator,
  bool includeAssets = true,
}) async {
  final sep = Platform.pathSeparator;
  void report(String stage, int done, int total, String msg) =>
      onProgress?.call(DownloadTaskProgress(stage, done, total, msg));

  report('版本描述', 0, 1, '获取 ${version.id} 的 version json');
  // 镜像挂掉时回退官方：这一步没有兜底的话，整个安装会卡死在第一阶段。
  var metaJson = await _getJsonWithFallback(
    source,
    version.url,
    cancel: cancel,
  );
  final versionDir = '$mcDir${sep}versions$sep${version.id}';
  Directory(versionDir).createSync(recursive: true);
  final jsonPath = '$versionDir$sep${version.id}.json';
  File(jsonPath).writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert(metaJson),
  );
  report('版本描述', 1, 1, '已保存 ${version.id}.json');

  final meta = VersionMeta.fromJson(metaJson, fallbackId: version.id);
  final libDir = '$mcDir${sep}libraries';

  // ---- client.jar ----
  final downloads = metaJson['downloads'];
  String? clientUrl;
  String? clientHash;
  int clientSize = 0;
  if (downloads is Map && downloads['client'] is Map) {
    final c = Map<String, dynamic>.from(downloads['client'] as Map);
    clientUrl = c['url'] as String?;
    clientSize = (c['size'] as num?)?.toInt() ?? 0;
    clientHash = c['sha1'] as String?;
  }
  if (clientUrl != null) {
    report('客户端', 0, 1, '下载 ${version.id}.jar');
    await fetchFile(
      source,
      clientUrl,
      '$versionDir$sep${version.id}.jar',
      expectSize: clientSize,
      hash: clientHash,
      cancel: cancel,
      gate: gate,
      coordinator: coordinator,
      onBytes: (d, t) => report('客户端', d, t, '下载 ${version.id}.jar'),
    );
    report('客户端', 1, 1, '客户端就绪');
  }

  // ---- libraries（只下当前平台规则通过的）----
  final libs = meta.libraries
      .where((l) => l.allows(OsContext.windows, const {}))
      .where((l) => !l.isNativeArchive)
      .toList();
  var libDone = 0;
  final libErrors = await runPool(
    libs,
    (lib) async {
      final rel = lib.relativePath;
      final url = lib.downloadUrl;
      if (rel == null || url == null) return;
      final out = '$libDir$sep${rel.replaceAll('/', sep)}';
      if (File(out).existsSync()) {
        libDone++;
        return;
      }
      // 版本元数据自带 sha1/size，必须传给 FileChecker：此前全新安装只做
      // 「>1 字节」的最小检查，镜像返回截断/错误内容会被当成成功装进游戏。
      await fetchFile(
        source,
        url,
        out,
        expectSize: (lib.artifact?['size'] as num?)?.toInt() ?? 0,
        hash: lib.artifact?['sha1'] as String?,
        cancel: cancel,
        gate: gate,
        coordinator: coordinator,
      );
      libDone++;
      report('依赖库', libDone, libs.length, '已下载 $libDone/${libs.length}');
    },
    concurrency: 8,
    cancel: cancel,
  );
  if (libErrors.isNotEmpty) {
    report('依赖库', libDone, libs.length, '${libErrors.length} 个库下载失败');
  } else {
    report('依赖库', libs.length, libs.length, '依赖库就绪（${libs.length} 个）');
  }

  if (!includeAssets) return;

  // ---- 资源索引 ----
  final assetIndexRaw = metaJson['assetIndex'];
  if (assetIndexRaw is! Map) return;
  final ai = Map<String, dynamic>.from(assetIndexRaw);
  final aiId = '${ai['id'] ?? ''}';
  final aiUrl = ai['url'] as String?;
  if (aiId.isEmpty || aiUrl == null) return;
  final aiPath = '$mcDir${sep}assets${sep}indexes$sep$aiId.json';
  report('资源索引', 0, 1, '下载资源索引 $aiId');
  await fetchFile(
    source,
    aiUrl,
    aiPath,
    expectSize: (ai['size'] as num?)?.toInt() ?? 0,
    hash: ai['sha1'] as String?,
    cancel: cancel,
    gate: gate,
    coordinator: coordinator,
  );
  report('资源索引', 1, 1, '资源索引就绪');

  // ---- 资源对象（objects）----
  final Map<String, dynamic> index;
  try {
    index = Map<String, dynamic>.from(
      jsonDecode(File(aiPath).readAsStringSync()) as Map,
    );
  } catch (_) {
    return;
  }
  final objects = index['objects'];
  if (objects is! Map) return;
  final entries = <(String, String, int)>[];
  for (final e in objects.entries) {
    final v = e.value;
    if (v is! Map) continue;
    final hash = '${v['hash'] ?? ''}';
    if (hash.length < 2) continue;
    entries.add((hash, '${e.key}', (v['size'] as num?)?.toInt() ?? 0));
  }
  final objectsDir = '$mcDir${sep}assets${sep}objects';
  var done = 0;
  var skipped = 0;
  // 同一批共享通道健康：某源连续失败后改用其它源，而不是拿同一条死链路
  // 把 3600 个对象挨个撞一遍；限速令牌也接上，避免绕开全局限速。
  final health = ChannelHealth();
  Future<void> downloadOne((String, String, int) it) async {
    final (hash, _, size) = it;
    final sub = hash.substring(0, 2);
    final out = '$objectsDir$sep$sub$sep$hash';
    if (File(out).existsSync()) {
      final len = File(out).lengthSync();
      if (size <= 0 || len == size) {
        done++;
        skipped++;
        return;
      }
    }
    await fetchFile(
      source,
      'https://resources.download.minecraft.net/$sub/$hash',
      out,
      expectSize: size,
      // 资源索引里的 hash 就是文件内容 SHA1（路径也是由它拼出来的），
      // 必须传入校验；否则镜像返回错误内容会静默写进 objects 缓存。
      hash: hash,
      cancel: cancel,
      gate: gate,
      health: health,
      throttle: DownloadLimiter.instance.take,
      coordinator: coordinator,
    );
    done++;
    if (done % 20 == 0) {
      report('资源文件', done, entries.length, '已下载 $done/${entries.length}');
    }
  }

  final failed = <(String, String, int)>[];
  Future<void> runBatch(List<(String, String, int)> batch, int conc) =>
      runPool(
        batch,
        (it) async {
          try {
            await downloadOne(it);
          } catch (_) {
            failed.add(it);
          }
        },
        concurrency: conc,
        cancel: cancel,
      ).then((_) {});

  await runBatch(entries, 16);
  // 失败重试一轮：网络抖动、限流、镜像 5xx 都会让单个对象失败，
  // 单次尝试就放弃正是以前「只下到 186/3637 却报成功」的原因。
  if (failed.isNotEmpty && cancel?.call() != true) {
    report(
      '资源文件',
      done,
      entries.length,
      '${failed.length} 个失败，重试一轮（并发降到 4）',
    );
    final retry = List<(String, String, int)>.of(failed);
    failed.clear();
    await runBatch(retry, 4);
  }

  if (failed.isNotEmpty) {
    final msg =
        '资源文件缺失 ${failed.length}/${entries.length} 个（重试后仍失败）';
    report('资源文件', done, entries.length, msg);
    // 缺资源不是「小瑕疵」：启动时会退回默认皮肤/字体、部分方块显示紫黑，
    // 严重时直接在初始化阶段崩。以前这里只打一行日志就正常返回，
    // 上层以为装好了，玩家点启动才发现打不开。失败率超过 1%（且 >5 个）
    // 就直接判安装失败，把选择权留给玩家，而不是假装成功。
    final threshold = entries.length * 0.01;
    if (failed.length > 5 && failed.length > threshold) {
      throw Exception('$msg：请检查网络或改用镜像后重试安装');
    }
  } else {
    report(
      '资源文件',
      done,
      entries.length,
      '资源就绪：$done/${entries.length}（已有 $skipped）',
    );
  }
}

/// Fabric / Quilt 安装：拉 meta 的 profile json，落成独立版本的 version json。
/// 原版父版本必须已安装（json 里有 inheritsFrom）。
Future<String> installFabricLike(
  String mcDir, {
  required String mcVersion,
  required bool quilt,
  String loaderVersion = '',
  DownloadSource source = const DownloadSource(),
  void Function(DownloadTaskProgress)? onProgress,
  bool Function()? cancel,
  Future<void> Function()? gate,
  /// 同路径下载协调器：与其它并行安装链路共用时避免并发写冲突。
  DownloadCoordinator? coordinator,
}) async {
  final sep = Platform.pathSeparator;
  final metaBase = quilt
      ? 'https://meta.quiltmc.org/v3'
      : 'https://meta.fabricmc.net/v2';

  onProgress?.call(
    const DownloadTaskProgress('加载器', 0, 2, '查询可用加载器版本'),
  );
  var loader = loaderVersion;
  if (loader.isEmpty) {
    final list = await http
        .get(Uri.parse('$metaBase/versions/loader/$mcVersion'), headers: _ua)
        .timeout(const Duration(seconds: 20));
    if (list.statusCode != 200) {
      throw Exception('没有找到 $mcVersion 的${quilt ? 'Quilt' : 'Fabric'}加载器');
    }
    final arr = jsonDecode(utf8.decode(list.bodyBytes));
    if (arr is! List || arr.isEmpty) {
      throw Exception('$mcVersion 没有可用的${quilt ? 'Quilt' : 'Fabric'}加载器');
    }
    final first = arr.first;
    loader = first is Map
        ? '${(first['loader'] is Map ? first['loader']['version'] : null) ?? ''}'
        : '';
    if (loader.isEmpty) throw Exception('加载器版本解析失败');
  }
  onProgress?.call(
    DownloadTaskProgress('加载器', 1, 2, '加载器 $loader，获取 profile'),
  );

  final profileUrl =
      '$metaBase/versions/loader/$mcVersion/$loader/profile/json';
  final profile = await _getJson(profileUrl, cancel: cancel);
  final id = '${profile['id'] ?? '${quilt ? 'quilt' : 'fabric'}-loader-$loader-$mcVersion'}';
  final dir = '$mcDir${sep}versions$sep$id';
  Directory(dir).createSync(recursive: true);
  File('$dir$sep$id.json').writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert(profile),
  );
  onProgress?.call(DownloadTaskProgress('加载器', 2, 2, '已安装 $id'));

  // profile 里的库没有 downloads 字段，这里按 maven 坐标补下载。
  final meta = VersionMeta.fromJson(profile, fallbackId: id);
  final libsDir = '$mcDir${sep}libraries';
  final libs = meta.libraries
      .where((l) => l.allows(OsContext.windows, const {}))
      .toList();
  var done = 0;
  await runPool(
    libs,
    (lib) async {
      final rel = lib.relativePath;
      if (rel == null) return;
      final out = '$libsDir$sep${rel.replaceAll('/', sep)}';
      if (File(out).existsSync()) {
        done++;
        return;
      }
      final base = quilt
          ? 'https://maven.quiltmc.org/repository/release'
          : 'https://maven.fabricmc.net';
      await fetchFile(source, '$base/$rel', out,
          cancel: cancel, gate: gate, coordinator: coordinator);
      done++;
      onProgress?.call(
        DownloadTaskProgress('加载器库', done, libs.length, '$done/${libs.length}'),
      );
    },
    concurrency: 6,
    cancel: cancel,
  );
  return id;
}

/// 由 MC 版本 + 加载器版本拼出 installer 的官方下载地址与缓存文件名。
/// 抽成纯函数便于单测（PCL 的 Installer 自动匹配口径）。
({String fileId, String url, String jarName}) forgeInstallerInfo({
  required String mcVersion,
  required String loaderVersion,
  required bool neoForge,
}) {
  if (neoForge) {
    // NeoForge 版本号形如 21.1.172，本身已含 MC 版本。
    return (
      fileId: loaderVersion,
      url: 'https://maven.neoforged.net/releases/net/neoforged/neoforge/'
          '$loaderVersion/neoforge-$loaderVersion-installer.jar',
      jarName: 'neoforge-$loaderVersion-installer.jar',
    );
  }
  final fileId = '$mcVersion-$loaderVersion';
  return (
    fileId: fileId,
    url: 'https://maven.minecraftforge.net/net/minecraftforge/forge/'
        '$fileId/forge-$fileId-installer.jar',
    jarName: 'forge-$fileId-installer.jar',
  );
}

/// Forge 官方 installer 硬性要求目标目录有 `launcher_profiles.json`
/// （或 `launcher_profiles_microsoft_store.json`），否则直接报
/// "There is no minecraft launcher profile in ... you need to run the launcher first!"
/// 并以退出码 1 失败。我们自己的启动器管理的游戏根没有这个文件，
/// 所以整合包安装到全新目录时必现。这里补一份最小兼容 profile，
/// 让 installer 能继续生成合并后的 version json。
///
/// 幂等：已有文件绝不覆盖（用户的官方 profile 内容更完整）。
/// 只写 profiles/settings/version 三个 installer 需要的键。
void ensureLauncherProfile(String mcDir, String mcVersion) {
  final file = File('$mcDir${Platform.pathSeparator}launcher_profiles.json');
  if (file.existsSync()) return;
  final profile = <String, dynamic>{
    'profiles': <String, dynamic>{
      mcVersion: <String, dynamic>{
        'name': mcVersion,
        'lastVersionId': mcVersion,
        'type': 'release',
        'created': '2024-01-01T00:00:00.000Z',
        'lastUsed': '2024-01-01T00:00:00.000Z',
      },
    },
    'settings': <String, dynamic>{},
    'version': 3,
    'lastVersionId': mcVersion,
  };
  file.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(profile));
}

/// 把 installer 日志提炼成可操作的一句话。
///
/// Forge installer 启动时会先打印 7 行 Host 诊断，真正的失败原因在后面。
/// 旧代码取前 8 行，导致用户只看到 Host 列表、看不到原因（例如
/// "There is no minecraft launcher profile ... you need to run the launcher first"）。
/// 这里倒序找第一条真正的错误行，并附可操作提示。
String forgeInstallerFailure(String log, int exitCode) {
  final lines = log
      .split('\n')
      .map((e) => e.trim())
      .where((e) => e.isNotEmpty)
      .toList();

  // 从后往前找第一行"具体错误"语句，跳过 Host/JVM 诊断头与笼统收尾行。
  // Forge 日志末尾常有 "There was an error during installation" 这种无信息量的
  // 总结行，真正原因在它上面一行，不能拿总结行当原因。
  String? cause;
  for (var i = lines.length - 1; i >= 0; i--) {
    final l = lines[i];
    if (l.startsWith('Host:') ||
        l.startsWith('JVM info:') ||
        l.startsWith('Current Time:') ||
        l == 'java.net.preferIPv4Stack=true' ||
        l == 'There was an error during installation' ||
        l.startsWith('Target Directory:') ||
        l.startsWith('Data kindly mirrored')) {
      continue;
    }
    final lower = l.toLowerCase();
    if (lower.contains('exception') ||
        lower.contains('error') ||
        lower.contains('failed') ||
        lower.contains('unknown') ||
        lower.contains('need to') ||
        lower.contains('cannot') ||
        lower.contains('missing')) {
      cause = l;
      break;
    }
  }
  cause ??= lines.isEmpty ? '无输出' : lines.last;

  String hint = '';
  final lower = log.toLowerCase();
  if (lower.contains('you need to run the launcher first') ||
      lower.contains('no minecraft launcher profile')) {
    hint = '（游戏目录缺少官方启动器配置，请重试，工坊会自动补齐）';
  } else if (lower.contains('unrecognized option') ||
      lower.contains('could not find main class') ||
      lower.contains('unsupported class version')) {
    hint = '（Java 版本不兼容，试试 Java 17）';
  } else if (lower.contains('outofmemory') ||
      lower.contains('java heap space')) {
    hint = '（内存不足，重启工坊后重试）';
  } else if (lower.contains('accessdenied') ||
      lower.contains('permission denied')) {
    hint = '（文件被占用，关闭游戏与资源管理器后重试）';
  } else if (lower.contains('unknownhost') ||
      lower.contains('timeout') ||
      lower.contains('connect')) {
    hint = '（网络不通，Forge 安装器需要联网下载依赖，请检查代理或换网络）';
  }
  return '安装器退出码 $exitCode$hint：$cause';
}

/// 安装器进程连续多久没有任何输出就判定为挂死。
///
/// 实测常见挂法：Java 安装器连 maven.minecraftforge.net 的 TCP 已建立，
/// 但对方一个字节都不回；Java 默认没有读超时，[Process.run] 也没有超时，
/// 于是进程能 27 分钟零输出、CPU 几乎不动地一直挂着。安装器每做一个步骤
/// 都会往 stdout 打日志，超过这个时长完全无输出基本就是死连接。
const Duration installerIdleTimeout = Duration(minutes: 3);

/// 安装器无输出被终止时给用户看的原因。
String installerStalledMessage(Duration idle) =>
    '${idle.inMinutes > 0 ? '${idle.inMinutes} 分钟' : '${idle.inSeconds} 秒'}'
    '没有任何输出，安装器疑似网络挂死已终止（常见于连 maven.minecraftforge.net 卡住）；'
    '已下载的依赖会保留，直接重试即可';

/// [runInstallerProcess] 的结果。
class InstallerProcessResult {
  /// 进程退出码；被看门狗终止或读取不到时为 -1。
  final int exitCode;

  /// stdout + stderr 全文。
  final String log;

  /// 因长时间无输出被看门狗终止。
  final bool idleTimedOut;

  /// 被调用方取消。
  final bool cancelled;

  const InstallerProcessResult({
    required this.exitCode,
    required this.log,
    this.idleTimedOut = false,
    this.cancelled = false,
  });
}

/// 运行 Forge/NeoForge 安装器，带「无输出看门狗」与取消支持。
///
/// 与 [Process.run] 的区别：
/// - 持续收集 stdout/stderr，每收到一行就重新计时；
/// - 超过 [idleTimeout] 没有任何输出 → 杀掉进程并标记 [InstallerProcessResult.idleTimedOut]；
/// - [cancel] 返回 true → 杀掉进程并标记 cancelled。
Future<InstallerProcessResult> runInstallerProcess(
  String executable,
  List<String> args, {
  required String workingDirectory,
  Duration idleTimeout = installerIdleTimeout,
  bool Function()? cancel,
}) async {
  final proc = await Process.start(
    executable,
    args,
    workingDirectory: workingDirectory,
  );
  final buf = StringBuffer();
  final done = Completer<int>();
  var idleTimedOut = false;
  var cancelled = false;
  Timer? idleTimer;
  Timer? cancelTimer;
  Timer? killTimer;

  void killAndGuard() {
    proc.kill();
    // 个别情况下进程卡在内核态杀不掉：exitCode 永不完成会又把主流程挂住。
    // 兜底定时器要留句柄，进程正常退出后必须撤销，否则它会一直等到 5 秒
    // 才释放，或者在 done 已完成后重复 complete。
    killTimer?.cancel();
    killTimer = Timer(const Duration(seconds: 5), () {
      if (!done.isCompleted) done.complete(-1);
    });
  }

  void armIdle() {
    idleTimer?.cancel();
    idleTimer = Timer(idleTimeout, () {
      if (done.isCompleted) return;
      idleTimedOut = true;
      killAndGuard();
    });
  }

  final outDone = Completer<void>();
  final errDone = Completer<void>();
  // 流可能「先 onError 再 onDone」，直接 complete 会二次完成抛
  // StateError（且发生在 stream 回调里，没人接得住）。统一走幂等收尾。
  void finish(Completer<void> c) {
    if (!c.isCompleted) c.complete();
  }

  proc.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .listen((s) {
    buf.write(s);
    armIdle();
  }, onDone: () => finish(outDone), onError: (_) => finish(outDone));
  proc.stderr
      .transform(const Utf8Decoder(allowMalformed: true))
      .listen((s) {
    buf.write(s);
    armIdle();
  }, onDone: () => finish(errDone), onError: (_) => finish(errDone));

  proc.exitCode.then((code) {
    if (!done.isCompleted) done.complete(code);
  });
  armIdle();
  if (cancel != null) {
    cancelTimer = Timer.periodic(const Duration(milliseconds: 200), (_) {
      if (done.isCompleted) return;
      if (cancel.call()) {
        cancelled = true;
        killAndGuard();
      }
    });
  }

  var code = await done.future;
  idleTimer?.cancel();
  cancelTimer?.cancel();
  killTimer?.cancel();
  // 等输出流收尾，避免日志截断；被杀进程的管道可能迟迟不关，限时等待。
  try {
    await Future.wait([outDone.future, errDone.future])
        .timeout(const Duration(seconds: 3));
  } catch (_) {}
  if (idleTimedOut && code == 0) code = -1;
  return InstallerProcessResult(
    exitCode: cancelled || idleTimedOut ? -1 : code,
    log: buf.toString(),
    idleTimedOut: idleTimedOut,
    cancelled: cancelled,
  );
}

/// [resolveInstallerJava] 的结果。
///
/// 失败时也带上 [need] 与 [found]，报错文案能直接说清「需要几、本机只有几」，
/// 而不是把「没指定」和「版本不对」混成一句话。
class InstallerJava {
  /// 能跑 installer 的 java.exe；空串表示本机没有可用运行时。
  final String path;

  /// 按 MC 版本推荐的 Java 大版本。
  final int need;

  /// 本机探测到的版本描述（如 `Java 21.0.5`），仅用于提示。
  final List<String> found;

  const InstallerJava({
    required this.path,
    required this.need,
    required this.found,
  });

  bool get ok => path.isNotEmpty;
}

/// 决定用哪个 Java 跑 Forge/NeoForge installer。
///
/// 用户显式指定的路径优先；没指定（或指定文件已被删除）时按 MC 版本推荐的
/// 大版本自动探测本机运行时。这条兜底必须放在安装链路里：启动流程本来就会
/// 自己探测 Java，安装流程却要求「先去设置里选」，两边不对称，用户看到的就是
/// 「游戏能启动，装包却报缺 Java」。
Future<InstallerJava> resolveInstallerJava(
  String mcDir,
  String mcVersion,
  String javaPath, {
  /// 测试注入用：默认真实扫描本机。返回的列表按版本倒序。
  Future<List<JavaInfo>> Function()? probe,
}) async {
  final need = recommendedJavaMajor(mcVersion);
  final given = javaPath.trim();
  if (given.isNotEmpty && File(given).existsSync()) {
    return InstallerJava(path: given, need: need, found: const []);
  }

  List<JavaInfo> javas;
  try {
    javas = await (probe ??
        () => findJavaRuntimesInIsolate(minecraftDir: mcDir))();
  } catch (_) {
    // 探测失败按「没有」处理：报错已经能引导用户手动指定。
    javas = const [];
  }
  final found = [for (final j in javas) 'Java ${j.version}'];
  if (javas.isEmpty) return InstallerJava(path: '', need: need, found: found);

  // ① 精确匹配：1.20.1 → 17、1.16.5 → 8，这是 installer 最稳的组合。
  for (final j in javas) {
    if (j.major == need) {
      return InstallerJava(path: j.path, need: need, found: found);
    }
  }
  // ② 老版本 installer 只认 Java 8。没有 8 就用最小的大版本试一次
  //    （有 8 的机器在 ① 就返回了），失败时 installer 自身会报清晰错误。
  if (need <= 8) {
    final asc = [...javas]..sort((a, b) => a.major.compareTo(b.major));
    return InstallerJava(path: asc.first.path, need: need, found: found);
  }
  // ③ 新版本允许更高的 JDK（用 21 跑 17 的 installer 没问题），取最小的那个，
  //    避免动辄拉最新大版本。
  final newer = javas.where((j) => j.major > need).toList()
    ..sort((a, b) => a.major.compareTo(b.major));
  if (newer.isNotEmpty) {
    return InstallerJava(path: newer.first.path, need: need, found: found);
  }
  // ④ 只有更老的 JDK：跑 installer 必然崩在字节码版本上，
  //    不如明确报「版本不满足」，让用户去装对应 JDK。
  return InstallerJava(path: '', need: need, found: found);
}

/// 把 Maven 坐标（`group:artifact:version[:classifier][@ext]`）转成仓库内相对路径。
///
/// `net.minecraft:client:1.20.1-20230612.114412:mappings@txt`
/// → `net/minecraft/client/1.20.1-20230612.114412/client-1.20.1-20230612.114412-mappings.txt`
String mavenRelativePath(String coord) {
  var s = coord.trim();
  if (s.isEmpty) return '';
  if (s.startsWith('[') && s.endsWith(']')) {
    s = s.substring(1, s.length - 1);
  }
  var ext = 'jar';
  final at = s.indexOf('@');
  if (at >= 0) {
    ext = s.substring(at + 1);
    s = s.substring(0, at);
  }
  final parts = s.split(':');
  if (parts.length < 3) return '';
  final group = parts[0];
  final artifact = parts[1];
  final version = parts[2];
  final classifier = parts.length > 3 ? parts[3] : '';
  final fileName = classifier.isEmpty
      ? '$artifact-$version.$ext'
      : '$artifact-$version-$classifier.$ext';
  return '${group.replaceAll('.', '/')}/$artifact/$version/$fileName';
}

/// 从 `install_profile.json` 取出某一侧的 MOJMAPS 坐标。
String? mojmapsCoordFromProfile(Map<String, dynamic> profile, String side) {
  final data = profile['data'];
  if (data is! Map) return null;
  final mojmaps = data['MOJMAPS'];
  if (mojmaps is! Map) return null;
  final raw = mojmaps[side];
  if (raw is! String) return null;
  var s = raw.trim();
  if (s.startsWith('[') && s.endsWith(']')) {
    s = s.substring(1, s.length - 1);
  }
  return s.isEmpty ? null : s;
}

/// 预先备好 installer 要用的 Mojang mappings，并让它跳过这一步下载。
///
/// 这是整条 Forge 安装链里唯一既不做长度校验、也不重试的下载：
/// installertools 的 `DownloadMojmaps` 直接
/// `Files.copy(url.openStream(), output, REPLACE_EXISTING)` 落盘，连接被中途
/// 切断时只会留下半截文件，随后 `MERGE_MAPPING` 解析崩溃，报
/// `ArrayIndexOutOfBoundsException: Index 3 out of bounds for length 2` —— 与
/// Java、与整合包本身都无关。国内网络下 8 MB 的 client mappings 很容易断。
///
/// 处理：按清单里的 sha1 自己下稳（镜像 + 校验 + 重试，走 [fetchFile]），
/// 落到位后再给该 processor 追加官方支持的 `--skipIfExists`
/// （`DownloadMojmaps` 见到输出文件存在就直接返回），installer 不会再下第二次。
///
/// 返回 false 表示没能准备好 —— 此时**不打补丁**，让 installer 走它自己的
/// 下载路径，行为与改动前一致。
Future<bool> prepareInstallerMojmaps(
  String jarPath,
  String mcDir,
  String mcVersion, {
  required DownloadSource source,
  String side = 'client',
  String cacheDir = '',
  void Function(int done, int total)? onBytes,
  bool Function()? cancel,
  Future<void> Function()? gate,
  DownloadCoordinator? coordinator,
}) async {
  final sep = Platform.pathSeparator;
  final Archive archive;
  final Map<String, dynamic> profile;
  try {
    archive = ZipDecoder().decodeBytes(File(jarPath).readAsBytesSync());
    ArchiveFile? entry;
    for (final f in archive.files) {
      if (f.name == 'install_profile.json') {
        entry = f;
        break;
      }
    }
    if (entry == null) return false;
    final decoded = jsonDecode(utf8.decode(entry.content));
    if (decoded is! Map) return false;
    profile = Map<String, dynamic>.from(decoded);
  } catch (_) {
    return false;
  }

  final coord = mojmapsCoordFromProfile(profile, side);
  if (coord == null) return false;
  final rel = mavenRelativePath(coord);
  if (rel.isEmpty) return false;
  final target =
      '$mcDir${sep}libraries$sep${rel.replaceAll('/', sep)}';
  // 官方清单给出权威的 url / sha1 / size。
  String url = '';
  String wantSha1 = '';
  var wantSize = 0;
  try {
    String? versionUrl;
    for (final v in await fetchVersionManifest(source, cancel: cancel)) {
      if (v.id == mcVersion) {
        versionUrl = v.url;
        break;
      }
    }
    if (versionUrl == null) return false;
    final vj = await _getJsonWithFallback(source, versionUrl, cancel: cancel);
    final downloads = vj['downloads'];
    if (downloads is Map) {
      final m = downloads['${side}_mappings'];
      if (m is Map) {
        url = '${m['url'] ?? ''}';
        wantSha1 = '${m['sha1'] ?? ''}';
        final s = m['size'];
        if (s is int) wantSize = s;
      }
    }
  } catch (_) {
    return false;
  }
  if (url.isEmpty || wantSha1.isEmpty) return false;

  bool intact(String p) {
    final f = File(p);
    if (!f.existsSync()) return false;
    try {
      if (wantSize > 0 && f.lengthSync() != wantSize) return false;
      return sha1.convert(f.readAsBytesSync()).toString() == wantSha1;
    } catch (_) {
      return false;
    }
  }

  final cache = cacheDir.isNotEmpty
      ? cacheDir
      : '$mcDir${sep}launcher_cache';
  final cachePath =
      '$cache$sep${coord.replaceAll(':', '_').replaceAll('@', '_')}';
  if (!intact(cachePath)) {
    try {
      await fetchFile(
        source,
        url,
        cachePath,
        expectSize: wantSize,
        hash: wantSha1,
        onBytes: onBytes,
        cancel: cancel,
        gate: gate,
        coordinator: coordinator,
      );
    } catch (_) {
      return false;
    }
  }
  if (!intact(cachePath)) return false;

  if (!intact(target)) {
    try {
      final tf = File(target);
      tf.parent.createSync(recursive: true);
      File(cachePath).copySync(target);
    } catch (_) {
      return false;
    }
    if (!intact(target)) return false;
  }

  // 注意：**绝不能重写 installer jar 去追加 --skipIfExists**。
  // Forge installer 是签名 jar（META-INF/FORGE.SF + FORGE.RSA），改写
  // install_profile.json 后签名校验失败，JVM 直接拒绝执行，只打印一句
  // "A problem installing was detected, install cannot continue" —— 实测
  // 原始 jar 一次装成功，打过补丁的同一个 jar 必失败。
  // mappings 已经按 sha1 放到 installer 自己要的仓库路径，DownloadMojmaps
  // 命中本地文件即可，不需要任何命令行补丁。
  return true;
}

/// 检测缓存里的 installer 是否被旧版本打过 `--skipIfExists` 补丁。
///
/// 1.7.19 曾改写 install_profile.json 想跳过 mappings 下载，但 Forge
/// installer 是签名 jar（META-INF/FORGE.SF + FORGE.RSA），改写后 JVM 签名
/// 校验失败，只输出 "A problem installing was detected"。这类 jar 必须
/// 重新下载，否则新版本怎么修都还是会复用坏缓存。
///
/// 读不到 / 不是 zip 时返回 false，交给后续正常安装流程报错，不在这里阻断。
bool installerJarWasPatched(String path) {
  final f = File(path);
  if (!f.existsSync()) return false;
  try {
    final archive = ZipDecoder().decodeBytes(f.readAsBytesSync());
    ArchiveFile? entry;
    for (final e in archive.files) {
      if (e.name == 'install_profile.json') {
        entry = e;
        break;
      }
    }
    if (entry == null) return false;
    final decoded = jsonDecode(utf8.decode(entry.content));
    if (decoded is! Map) return false;
    final processors = decoded['processors'];
    if (processors is! List) return false;
    for (final p in processors) {
      if (p is! Map) continue;
      final args = p['args'];
      if (args is List && args.contains('--skipIfExists')) return true;
    }
    return false;
  } catch (_) {
    return false;
  }
}

/// Forge/NeoForge 安装准备完成后的产物。
class PreparedForgeInstaller {
  final String javaPath;
  final String jarPath;
  final String fileId;
  final bool neoForge;

  const PreparedForgeInstaller({
    required this.javaPath,
    required this.jarPath,
    required this.fileId,
    required this.neoForge,
  });
}

/// Forge / NeoForge 安装的「准备」阶段：探测 Java、下载 installer、预置
/// Mojang mappings，并提前把 install_profile 声明的支持库下载到 libraries。
///
/// 拆出来是为了让整合包安装能把这一步和原版 / Mod 下载并行；
/// 也避免官方 installer 运行时自己去 maven 拉库（无进度、慢源下等同卡死）。
Future<PreparedForgeInstaller> prepareForgeInstaller(
  String mcDir, {
  required String mcVersion,
  required String loaderVersion,
  required String javaPath,
  required bool neoForge,
  DownloadSource source = const DownloadSource(),
  void Function(DownloadTaskProgress)? onProgress,
  bool Function()? cancel,
  Future<void> Function()? gate,
  /// 同路径下载协调器：整合包并行安装时与 installVanilla 共用一个实例。
  DownloadCoordinator? coordinator,
}) async {
  final sep = Platform.pathSeparator;
  final cacheDir = '$mcDir${sep}launcher_cache';
  Directory(cacheDir).createSync(recursive: true);

  // 先确认有能跑 installer 的 Java 再下载：装包时 Java 往往还没在设置里
  // 指定（用户只是直接点了安装），下完 20 MB 安装器才发现没有 Java，
  // 屏幕上是「安装包 100% → 失败」，很容易误读成下载失败。
  final installerJava = await resolveInstallerJava(mcDir, mcVersion, javaPath);
  if (!installerJava.ok) {
    throw Exception(
      '安装${neoForge ? ' NeoForge' : ' Forge'} 需要 Java ${installerJava.need}，'
      '本机没探测到可用的运行时'
      '${installerJava.found.isEmpty ? '' : '（只找到 ${installerJava.found.join('、')}）'}。'
      '请到「游戏启动 → 设置 → Java」指定 java.exe 后重试。',
    );
  }

  final info = forgeInstallerInfo(
    mcVersion: mcVersion,
    loaderVersion: loaderVersion,
    neoForge: neoForge,
  );
  final jarPath = '$cacheDir$sep${info.jarName}';
  // 1.7.19 打过补丁的 jar 签名已经坏了，留在缓存里会被 fetchFile 直接复用，
  // 必须先删掉强制重下，否则本次修复等于没做。
  if (installerJarWasPatched(jarPath)) {
    try {
      File(jarPath).deleteSync();
    } catch (_) {
      // 删不掉时后面下载会覆盖或报错，由 fetchFile 给出明确原因。
    }
  }
  onProgress?.call(
    DownloadTaskProgress(
      '安装包',
      0,
      1,
      '下载 ${neoForge ? 'NeoForge' : 'Forge'} ${info.fileId}（镜像优先）',
    ),
  );
  await fetchFile(
    source,
    info.url,
    jarPath,
    cancel: cancel,
    gate: gate,
    coordinator: coordinator,
    onBytes: (done, total) {
      onProgress?.call(
        DownloadTaskProgress(
          '安装包',
          done,
          total > 0 ? total : 0,
          total > 0
              ? '${(done / 1024 / 1024).toStringAsFixed(1)} / '
                  '${(total / 1024 / 1024).toStringAsFixed(1)} MB'
              : '已下载 ${(done / 1024).round()} KB',
        ),
      );
    },
  );
  onProgress?.call(const DownloadTaskProgress('安装包', 1, 1, '安装包就绪'));

  // installer 下载 Mojang mappings 时不做长度校验（详见 prepareInstallerMojmaps
  // 的注释），先自己按 sha1 备好并让它跳过这一步，避免半截文件把整条
  // processor 链带崩。失败不阻断：退回 installer 自己的下载行为。
  await prepareInstallerMojmaps(
    jarPath,
    mcDir,
    mcVersion,
    source: source,
    cacheDir: cacheDir,
    cancel: cancel,
    gate: gate,
    coordinator: coordinator,
    onBytes: (done, total) {
      onProgress?.call(
        DownloadTaskProgress(
          '安装',
          done,
          total > 0 ? total : 0,
          total > 0
              ? '下载映射文件 ${(done / 1024 / 1024).toStringAsFixed(1)} / '
                  '${(total / 1024 / 1024).toStringAsFixed(1)} MB'
              : '下载映射文件 ${(done / 1024).round()} KB',
        ),
      );
    },
  );

  // 预下 Forge 支持库：installer 缺少这些库时会自己慢速拉取且无进度输出。
  await prefetchForgeProfileLibraries(
    jarPath,
    mcDir,
    source: source,
    onProgress: onProgress,
    cancel: cancel,
    gate: gate,
    coordinator: coordinator,
  );

  return PreparedForgeInstaller(
    javaPath: installerJava.path,
    jarPath: jarPath,
    fileId: info.fileId,
    neoForge: neoForge,
  );
}

/// 执行 Forge/NeoForge 官方 installer（要求原版版本已就位）。
Future<String> runForgeInstaller(
  String mcDir,
  PreparedForgeInstaller prep, {
  required String mcVersion,
  void Function(DownloadTaskProgress)? onProgress,
  bool Function()? cancel,
}) async {
  final sep = Platform.pathSeparator;
  final cacheDir = '$mcDir${sep}launcher_cache';
  final neoForge = prep.neoForge;

  // installer 硬性要求 launcher_profiles.json，缺了就退出码 1。
  // 我们自己的启动器目录没有这个文件，补一份最小兼容配置再运行。
  ensureLauncherProfile(mcDir, mcVersion);
  onProgress?.call(
    const DownloadTaskProgress('安装', 0, 1, '运行安装器（可能需要 1–3 分钟）'),
  );
  final r = await runInstallerProcess(
    prep.javaPath,
    [
      '-jar',
      prep.jarPath,
      '--installClient',
      mcDir,
      // Forge 安装器启动时会先访问 files.minecraftforge.net 拉 mirrors.json，
      // 国内网络常挂死（直到看门狗杀进程）。显式指定 BMCLAPI 镜像可跳过该请求。
      if (!neoForge) ...['--mirror', 'https://bmclapi2.bangbang93.com/maven'],
    ],
    workingDirectory: mcDir,
    cancel: cancel,
  );
  final log = r.log;
  // 完整日志落盘：失败时供用户/反馈排查，避免只留 8 行丢掉真正原因。
  try {
    File('$cacheDir$sep${prep.fileId}-installer.log').writeAsStringSync(log);
  } catch (_) {
    // 日志落盘失败不应影响安装主流程。
  }
  if (r.cancelled) throw const NetCancelled();
  if (r.idleTimedOut) {
    throw Exception(
      '${neoForge ? 'NeoForge' : 'Forge'} ${installerStalledMessage(installerIdleTimeout)}',
    );
  }
  if (r.exitCode != 0) {
    throw Exception(forgeInstallerFailure(log, r.exitCode));
  }
  onProgress?.call(const DownloadTaskProgress('安装', 1, 1, '安装器执行完成'));

  // 安装器生成的版本 id 通常是 <mc>-forge-<ver> / neoforge-<ver>
  final versionsDir = Directory('$mcDir${sep}versions');
  String? found;
  if (versionsDir.existsSync()) {
    for (final e in versionsDir.listSync()) {
      if (e is! Directory) continue;
      final name = e.path.split(sep).last.toLowerCase();
      if (neoForge && name.contains('neoforge') && name.contains(mcVersion)) {
        found = e.path.split(sep).last;
      } else if (!neoForge && name.contains('forge') && name.contains(mcVersion)) {
        found = e.path.split(sep).last;
      }
    }
  }
  if (found == null) {
    throw Exception('安装器执行成功，但没有找到新生成的版本目录');
  }
  return found;
}

/// 预下载 `install_profile.json` 里声明的 Forge 支持库到 `libraries/`。
///
/// 官方 installer 缺少这些库时会自己逐个去 maven 拉：无进度输出、单连接，
/// 慢源下整个 `--installClient` 看起来就是卡死。这里用我们自己的多源 /
/// 校验 / 重试提前备好，installer 只需跑 processors。
/// 读不到清单或结构不含 libraries 时静默跳过（交给 installer 自己处理）。
Future<void> prefetchForgeProfileLibraries(
  String jarPath,
  String mcDir, {
  required DownloadSource source,
  void Function(DownloadTaskProgress)? onProgress,
  bool Function()? cancel,
  Future<void> Function()? gate,
  /// 同路径下载协调器：与 installVanilla 并行时共用，库文件大面积重叠。
  DownloadCoordinator? coordinator,
}) async {
  final sep = Platform.pathSeparator;
  final entries = <({String rel, String url, String sha1, int size})>[];
  try {
    final archive = ZipDecoder().decodeBytes(File(jarPath).readAsBytesSync());
    final seen = <String>{};
    void collect(ArchiveFile? f) {
      if (f == null) return;
      final decoded = jsonDecode(utf8.decode(f.content));
      if (decoded is! Map) return;
      final libs = decoded['libraries'];
      if (libs is! List) return;
      for (final raw in libs) {
        if (raw is! Map) continue;
        // 老式 install_profile 可能带仅服务端 / 客户端不需要的库。
        if (raw['clientreq'] == false || raw['serverOnly'] == true) continue;
        final name = '${raw['name'] ?? ''}';
        final downloads = raw['downloads'];
        Map<String, dynamic>? art;
        if (downloads is Map && downloads['artifact'] is Map) {
          art = Map<String, dynamic>.from(downloads['artifact'] as Map);
        }
        var rel = '${art?['path'] ?? ''}'.trim();
        if (rel.isEmpty) rel = mavenRelativePath(name);
        if (rel.isEmpty || !isSafeRelativeZipPath(rel)) continue;
        var url = '${art?['url'] ?? ''}'.trim();
        if (url.isEmpty) {
          final group = name.split(':').first;
          url = '${_mavenRepoFor(group)}$rel';
        }
        final size = (art?['size'] as num?)?.toInt() ?? 0;
        final sha1 = '${art?['sha1'] ?? ''}'.trim();
        if (!seen.add(rel.toLowerCase())) continue;
        entries.add((rel: rel, url: url, sha1: sha1, size: size));
        // 版本清单里的库也可能带 classifiers（natives 等）。
        if (downloads is Map && downloads['classifiers'] is Map) {
          for (final cls in (downloads['classifiers'] as Map).values) {
            if (cls is! Map) continue;
            var crel = '${cls['path'] ?? ''}'.trim();
            var curl = '${cls['url'] ?? ''}'.trim();
            if (crel.isEmpty || !isSafeRelativeZipPath(crel)) continue;
            // 清单没给 classifier 地址时，只能从主 artifact 地址里替换
            // `-<rel 文件名>` 段推出。推不出来就直接跳过：宁可让 installer
            // 自己按坐标去拉（它认坐标，我们不认），也不能把主 artifact
            // 的内容写进 classifier 路径——那是必然的校验失败 + 覆盖安装。
            if (curl.isEmpty) {
              if (url.isEmpty || !url.contains(rel)) continue;
              curl = url.replaceFirst(rel, crel);
            }
            if (curl.isEmpty) continue;
            if (!seen.add(crel.toLowerCase())) continue;
            entries.add((
              rel: crel,
              url: curl,
              sha1: '${cls['sha1'] ?? ''}'.trim(),
              size: (cls['size'] as num?)?.toInt() ?? 0,
            ));
          }
        }
      }
    }

    ArchiveFile? prof;
    ArchiveFile? ver;
    for (final f in archive.files) {
      if (f.name == 'install_profile.json') prof = f;
      if (f.name == 'version.json') ver = f;
    }
    // install_profile 是 installer 跑 processors 需要的工具库；
    // version.json 是最终游戏 profile 依赖（asm/jline/night-config 等）——
    // 缺了这些 installer 会自己单线程去官方 maven 拉，慢源下能卡好几分钟。
    collect(prof);
    collect(ver);
  } catch (_) {
    return;
  }
  if (entries.isEmpty) return;

  final libRoot = '$mcDir${sep}libraries';
  var done = 0;
  final failed = <({String rel, String url, String sha1, int size})>[];
  Future<void> one(({String rel, String url, String sha1, int size}) e) async {
    if (cancel?.call() == true) throw const NetCancelled();
    final out = '$libRoot$sep${e.rel.replaceAll('/', sep)}';
    try {
      await fetchFile(
        source,
        e.url,
        out,
        expectSize: e.size,
        hash: e.sha1.isEmpty ? null : e.sha1,
        cancel: cancel,
        gate: gate,
        coordinator: coordinator,
      );
      done++;
      onProgress?.call(DownloadTaskProgress(
        'Forge 支持库',
        done,
        entries.length,
        'Forge 支持库 $done/${entries.length}',
      ));
    } catch (err) {
      if (err is NetCancelled) rethrow;
      failed.add(e);
    }
  }

  onProgress?.call(DownloadTaskProgress(
    'Forge 支持库',
    0,
    entries.length,
    '准备 Forge 支持库（${entries.length} 个）',
  ));
  await runPool(entries, one, concurrency: 8, cancel: cancel);
  if (cancel?.call() == true) throw const NetCancelled();
  if (failed.isNotEmpty) {
    onProgress?.call(DownloadTaskProgress(
      'Forge 支持库',
      done,
      entries.length,
      '${failed.length} 个支持库失败，重试一轮',
    ));
    final retry = List.of(failed);
    failed.clear();
    await runPool(retry, one, concurrency: 4, cancel: cancel);
    if (cancel?.call() == true) throw const NetCancelled();
  }
  if (failed.isNotEmpty) {
    // 预取失败**不阻断**安装：installer 自己会认坐标去 maven 补拉（只是慢、
    // 没有进度输出）。以前这里直接 throw，把「几个库没抢下来」升级成
    // 「整个整合包装不上」——预取本来就只是提速优化，不该有否决权。
    onProgress?.call(DownloadTaskProgress(
      'Forge 支持库',
      done,
      entries.length,
      '${failed.length} 个支持库未预取成功，交由安装器自行补齐',
    ));
    return;
  }
  if (done >= entries.length) {
    onProgress?.call(DownloadTaskProgress(
      'Forge 支持库',
      entries.length,
      entries.length,
      'Forge 支持库就绪（${entries.length} 个）',
    ));
  }
}

/// Forge / NeoForge 安装：准备（下载 installer / mappings / 支持库）+ 执行。
Future<String> installForgeLike(
  String mcDir, {
  required String mcVersion,
  required String loaderVersion,
  required String javaPath,
  required bool neoForge,
  DownloadSource source = const DownloadSource(),
  void Function(DownloadTaskProgress)? onProgress,
  bool Function()? cancel,
  Future<void> Function()? gate,
}) async {
  final prep = await prepareForgeInstaller(
    mcDir,
    mcVersion: mcVersion,
    loaderVersion: loaderVersion,
    javaPath: javaPath,
    neoForge: neoForge,
    source: source,
    onProgress: onProgress,
    cancel: cancel,
    gate: gate,
  );
  return runForgeInstaller(
    mcDir,
    prep,
    mcVersion: mcVersion,
    onProgress: onProgress,
    cancel: cancel,
  );
}

/// 启动体检认定的缺失文件类型。
enum LaunchFileKind { library, native, clientJar, assetIndex }

/// 一条待补全的启动文件。
class MissingLaunchFile {
  final LaunchFileKind kind;
  final String path; // 本地绝对路径
  String? url; // 首选下载地址；为空表示只能提示用户手动处理（联网兜底时可回填）
  final int size;
  final String? hash;
  final String label;

  MissingLaunchFile({
    required this.kind,
    required this.path,
    required this.url,
    this.size = 0,
    this.hash,
    required this.label,
  });
}

/// 按 Maven 坐标的 group 推断仓库根，和 [DownloadSource] 的镜像映射同域。
String _mavenRepoFor(String group) {
  if (group.startsWith('net.fabricmc')) return 'https://maven.fabricmc.net/';
  if (group.startsWith('org.quiltmc')) {
    return 'https://maven.quiltmc.org/repository/release/';
  }
  if (group.startsWith('net.neoforged')) {
    return 'https://maven.neoforged.net/releases/';
  }
  if (group.startsWith('net.minecraftforge')) {
    return 'https://maven.minecraftforge.net/';
  }
  return 'https://libraries.minecraft.net/';
}

/// 旧式 native 库相对 libraries/ 的路径（json 缺 classifiers.path 时按坐标拼）。
String? _nativeRelativePath(Library lib, String classifier) {
  if (lib.group.isEmpty || lib.artifactName.isEmpty || lib.version.isEmpty) {
    return null;
  }
  return '${lib.group.replaceAll('.', '/')}/${lib.artifactName}/${lib.version}/'
      '${lib.artifactName}-${lib.version}-$classifier.jar';
}

/// 与 buildLaunchPlan 完全对齐地收集磁盘上缺失的启动文件。
///
/// 覆盖四类：普通库 / native 库 / 客户端 jar / 资源索引。
/// 旧版只补普通库，导致「点下载补全后仍显示缺失文件」。
List<MissingLaunchFile> collectMissingLaunchFiles(
  String mcDir,
  String versionId, {
  // 与启动计划共用全集：补全宁可多下几个用不到的库，也不能漏掉
  // feature-gated 的库（否则体检说缺、补全清单却不补，用户反复点补全无效）。
  Map<String, bool> features = kLaunchFeaturesForRepair,
}) {
  final sep = Platform.pathSeparator;
  final versionsDir = '$mcDir${sep}versions';
  final libsDir = '$mcDir${sep}libraries';
  final assetsDir = '$mcDir${sep}assets';
  final meta = VersionMeta.load(versionsDir, versionId);
  final out = <MissingLaunchFile>[];
  final seen = <String>{};
  void add(MissingLaunchFile f) {
    if (seen.add(f.path.toLowerCase())) out.add(f);
  }

  for (final lib in meta.libraries) {
    if (!lib.allows(OsContext.windows, features)) continue;
    if (lib.isNativeArchive) {
      final cls = lib.nativeClassifier(OsContext.windows);
      if (cls == null) continue;
      final entry = lib.classifiers?[cls];
      final rel = entry is Map && entry['path'] is String && entry['path']!.isNotEmpty
          ? entry['path'] as String
          : _nativeRelativePath(lib, cls);
      if (rel == null || !isSafeRelativeZipPath(rel)) continue;
      final abs = '$libsDir$sep${rel.replaceAll('/', sep)}';
      if (File(abs).existsSync()) continue;
      final url = entry is Map && entry['url'] is String && entry['url']!.isNotEmpty
          ? entry['url'] as String
          : '${_mavenRepoFor(lib.group)}$rel';
      add(MissingLaunchFile(
        kind: LaunchFileKind.native,
        path: abs,
        url: url,
        size: entry is Map ? (entry['size'] as num?)?.toInt() ?? 0 : 0,
        hash: entry is Map ? entry['sha1'] as String? : null,
        label: rel.split('/').last,
      ));
      continue;
    }
    final rel = lib.relativePath;
    if (rel == null) continue;
    final abs = '$libsDir$sep${rel.replaceAll('/', sep)}';
    if (File(abs).existsSync()) continue;
    // 没有 downloads.url 时按 Maven 坐标拼仓库地址，不再静默跳过。
    final url = lib.downloadUrl ?? '${_mavenRepoFor(lib.group)}$rel';
    add(MissingLaunchFile(
      kind: LaunchFileKind.library,
      path: abs,
      url: url,
      size: (lib.artifact?['size'] as num?)?.toInt() ?? 0,
      hash: lib.artifact?['sha1'] as String?,
      label: rel.split('/').last,
    ));
  }

  // 客户端 jar：与 buildLaunchPlan 共用 resolveJarId，避免检查 A、补全 B。
  final jarId = resolveJarId(mcDir, meta);
  if (!isSafeRelativeZipPath(jarId)) return out;
  final clientJar = '$versionsDir$sep$jarId$sep$jarId.jar';
  if (!File(clientJar).existsSync()) {
    final d = meta.raw['downloads'];
    Map<String, dynamic>? client;
    if (d is Map && d['client'] is Map) {
      client = Map<String, dynamic>.from(d['client'] as Map);
    }
    add(MissingLaunchFile(
      kind: LaunchFileKind.clientJar,
      path: clientJar,
      url: client?['url'] as String?,
      size: (client?['size'] as num?)?.toInt() ?? 0,
      hash: client?['sha1'] as String?,
      label: '$jarId.jar',
    ));
  }

  // 资源索引：旧版完全没补，是「补全后仍缺」的另一大来源。
  final aiId = resolveAssetIndexId(meta);
  if (!isSafeRelativeZipPath(aiId)) return out;
  final aiPath = '$assetsDir${sep}indexes$sep$aiId.json';
  if (!File(aiPath).existsSync()) {
    final rawAi = meta.raw['assetIndex'];
    Map<String, dynamic>? ai;
    if (rawAi is Map) ai = Map<String, dynamic>.from(rawAi);
    add(MissingLaunchFile(
      kind: LaunchFileKind.assetIndex,
      path: aiPath,
      url: meta.assetIndexUrl ?? ai?['url'] as String?,
      size: (ai?['size'] as num?)?.toInt() ?? 0,
      hash: ai?['sha1'] as String?,
      label: '$aiId.json',
    ));
  }
  return out;
}

/// 残缺 version json 没给下载地址时，从官方版本清单按 MC 版本反查。
Future<Map<LaunchFileKind, String>> _lookupLaunchFileUrls(
  String mcDir,
  String versionId,
  DownloadSource source, {
  bool Function()? cancel,
}) async {
  final meta = VersionMeta.load('$mcDir${Platform.pathSeparator}versions', versionId);
  final raw = [meta.inheritsFrom, meta.clientVersion, meta.id]
      .whereType<String>()
      .where((s) => s.isNotEmpty);
  final mcVersion = raw.firstWhere(
    (s) => RegExp(r'^\d+\.\d+').hasMatch(s),
    orElse: () => '',
  );
  if (mcVersion.isEmpty) return const {};

  final manifest = await fetchVersionManifest(source, cancel: cancel);
  RemoteVersion? remote;
  for (final v in manifest) {
    if (v.id == mcVersion) {
      remote = v;
      break;
    }
  }
  if (remote == null) return const {};

  final json = await _getJsonWithFallback(source, remote.url, cancel: cancel);
  final out = <LaunchFileKind, String>{};
  final d = json['downloads'];
  if (d is Map && d['client'] is Map) {
    final u = d['client']['url'];
    if (u is String && u.isNotEmpty) out[LaunchFileKind.clientJar] = u;
  }
  final ai = json['assetIndex'];
  if (ai is Map) {
    final u = ai['url'];
    if (u is String && u.isNotEmpty) out[LaunchFileKind.assetIndex] = u;
  }
  return out;
}

/// 给没有下载地址的缺失文件，从官方版本清单按 MC 版本反查真实地址。
/// 残缺 version json（PCL 整合包常见）既没 downloads 也没 assetIndex 时靠它兜底。
/// 联网查不到时保留原状态，不影响其余文件补全；原地修改 [missing] 的 url。
Future<void> resolveMissingLaunchFileUrls(
  String mcDir,
  String versionId,
  DownloadSource source,
  List<MissingLaunchFile> missing, {
  bool Function()? cancel,
  void Function()? onLookup,
}) async {
  final noUrl = missing.where((f) => f.url == null || f.url!.isEmpty).toList();
  if (noUrl.isEmpty) return;
  onLookup?.call();
  try {
    final urls = await _lookupLaunchFileUrls(
      mcDir,
      versionId,
      source,
      cancel: cancel,
    );
    for (final f in noUrl) {
      final found = urls[f.kind];
      if (found != null) f.url = found;
    }
  } catch (_) {
    // 联网查不到时保留原错误提示，不影响其余文件补全。
  }
}

/// 补全已安装实例缺失的依赖（启动前体检用）。
/// 返回 (补全数, 失败列表)；失败列表含具体文件名，UI 可直接列出。
Future<(int, List<String>)> repairInstance(
  String mcDir,
  String versionId,
  DownloadSource source, {
  void Function(DownloadTaskProgress)? onProgress,
  bool Function()? cancel,
}) async {
  final missing = collectMissingLaunchFiles(mcDir, versionId);
  if (missing.isEmpty) {
    onProgress?.call(const DownloadTaskProgress('补全', 1, 1, '依赖已完整'));
    return (0, const <String>[]);
  }

  await resolveMissingLaunchFileUrls(
    mcDir,
    versionId,
    source,
    missing,
    cancel: cancel,
    onLookup: () => onProgress?.call(
      const DownloadTaskProgress('补全', 0, 1, '查询下载地址…'),
    ),
  );

  var done = 0;
  final errors = await runPool(
    missing,
    (f) async {
      if (cancel?.call() == true) throw const DownloadCancelledError();
      if (f.url == null || f.url!.isEmpty) {
        // 没有下载地址必须报错，不能静默跳过——否则 UI 还会提示仍缺文件。
        throw Exception('${f.label} 没有可下载地址，请在游戏中心重装该版本');
      }
      await fetchFile(
        source,
        f.url!,
        f.path,
        expectSize: f.size,
        hash: f.hash,
        cancel: cancel,
      );
      done++;
      onProgress?.call(
        DownloadTaskProgress(
          '补全',
          done,
          missing.length,
          '补全 $done/${missing.length}',
        ),
      );
    },
    concurrency: 6,
    cancel: cancel,
  );
  return (done, errors);
}
