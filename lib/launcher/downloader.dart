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

part 'downloader_vanilla.dart';
part 'downloader_fabric.dart';
part 'downloader_installer_process.dart';
part 'downloader_installer_prepare.dart';
part 'downloader_forge_run.dart';
part 'downloader_repair.dart';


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
