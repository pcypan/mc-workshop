/// PCL 风格下载引擎：多源竞争回退 + NetFile 校验 + 大文件分块 + 断点续传。
///
/// 对应 PCL2 源码：
/// - ModDownload.vb / DlSource*Get()      → [DlSources]
/// - ModDownload.vb / DlSourceLoader()    → [NetFile.download] 里的源切换
/// - ModNet.vb / NetFile + FileChecker    → [NetFile] / [FileChecker]
/// - ModNet.vb / FilePieceLimit = 256 KB  → [NetFile.pieceLimit]
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../core/http_client.dart' show newHttpClient;
import '../core/localized_marker.dart' show looksHandled;
import 'channel_health.dart';

const _ua = {
  'User-Agent':
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
};

/// 响应体"停滞"超时：两次数据到达之间超过这个时长就认定这个源卡死。
///
/// `client.send(req).timeout(60s)` 只覆盖连接 + 响应头，不覆盖 body 流。
/// 服务器返回 200 后以 1B/s 滴数据或干脆挂住时，`await for` 会永远等下去，
/// 既不超时也不切源——用户看到的就是"网速卡在 1B/s、.part 一直 0 字节"。
/// `Stream.timeout` 按事件间隔计时，正好覆盖这种场景。
const Duration streamStallTimeout = Duration(seconds: 30);

/// 同一源断流后原地续传的重试次数。
///
/// 实测 Forge installer jar（6 MB）下到 5.5 MB 时遇到一次 30s 无数据，
/// 旧逻辑直接换源并清掉 .part，对着同一个官方地址从 0 重新下了三遍；
/// 断流多半是 TCP 假死而不是源挂了，带着已有 .part 用 Range 续传即可。
const int _kSameSourceResumeRetries = 2;

/// 断流类错误是否值得对同一个源续传重试。
/// 4xx/5xx 状态码与校验失败重试同源没有意义，直接换源。
bool _isResumableStreamError(Object e) {
  if (e is NetCancelled) return false;
  if (e is TimeoutException || e is SocketException || e is HttpException) {
    return true;
  }
  final s = e.toString();
  if (s.contains('HTTP ') || s.contains('校验失败')) return false;
  if (s.contains('大小不符')) return true;
  return s.contains('No stream event') ||
      s.contains('Connection closed') ||
      s.contains('Connection reset') ||
      s.contains('Broken pipe');
}

/// 是否存在可续传的半截文件（单线程 .part 或分块 .partN）。
bool _hasResumablePartial(String outPath) {
  final p = File('$outPath.part');
  if (p.existsSync() && p.lengthSync() > 0) return true;
  for (var i = 0; i < NetFile.pieces; i++) {
    final pf = File('$outPath.part$i');
    if (pf.existsSync() && pf.lengthSync() > 0) return true;
  }
  return false;
}

/// 低速切源：只有超过此大小的文件才检测（小文件慢启动属正常，切源反而更慢）。
const int slowSpeedMinFileBytes = 1024 * 1024; // 1 MiB

/// 低速切源的宽限期：这段时间内不判定，避开 TCP 慢启动 / 首包延迟。
const Duration slowSpeedGrace = Duration(seconds: 10);

/// 低速切源阈值：宽限期后平均速度低于它（字节/秒）就认定该源过慢，换下一个源。
///
/// 与 [streamStallTimeout] 互补：后者抓「完全不发数据」，本阈值抓
/// 「每秒滴 1 字节」这类间隔够短、不会触发停滞超时但实际下不动的源。
///
/// 实测 Forge 官方 maven 在部分网络下约 9–25 KiB/s 但一直在走；之前 20 KiB/s
/// 的阈值会在下载到一半时把正在推进的 Forge installer 判死并换源重来，
/// 最终「所有源均失败」。阈值下调到 2 KiB/s，只拦真正将近停滞的源，
/// 慢但持续有进展的连接交给 30s 无数据停滞超时兜底。
const int slowSpeedMinBps = 2 * 1024; // 2 KiB/s

/// 单个下载源的状态（PCL 的 NetSource.IsFailed）。
class NetSource {
  final String url;
  bool failed = false;
  Object? error;

  NetSource(this.url);
}

/// 文件校验规则（对应 PCL 的 FileChecker）。
///
/// [hash] 40 位按 SHA1、32 位按 MD5 处理（BMCLAPI 老资源是 MD5）。
/// [actualSize] <= 0 表示清单没给大小，只做存在性与最小尺寸检查。
/// 很多 API 在缺大小时直接返回 0，不能把 0 当成「精确大小为零」，否则文件必然校验失败。
class FileChecker {
  final int minSize;
  final int actualSize;
  final String? hash;
  final bool isJson;
  final bool canUseExists;

  const FileChecker({
    this.minSize = 0,
    this.actualSize = -1,
    this.hash,
    this.isJson = false,
    this.canUseExists = true,
  });

  /// 超过此大小的文件把整文件哈希丢进 Isolate：读 900 MB 再算 SHA1
  /// 在 UI isolate 上是几秒到几十秒的冻结，用户看到的就是「下载卡住、
  /// 窗口未响应」。小文件起 isolate 的开销反而更大，走同步。
  static const int isolateHashThreshold = 8 * 1024 * 1024;

  /// 校验本地文件是否可直接复用。返回 null 表示通过，否则给出原因。
  ///
  /// [isLocalized] 命中时直接放行：汉化产物与清单的哈希/大小必然不同，
  /// 不能用原版规则判它。
  String? verify(String path, {bool Function(String path)? isLocalized}) {
    if (isLocalized?.call(path) == true) return null;
    final f = File(path);
    if (!f.existsSync()) return '不存在';
    final len = f.lengthSync();
    if (len < minSize) return '过小（$len < $minSize）';
    if (actualSize > 0 && len != actualSize) {
      return '大小不符（$len != $actualSize）';
    }
    if (isJson) {
      try {
        jsonDecode(f.readAsStringSync());
      } catch (_) {
        return 'JSON 损坏';
      }
    }
    final h = hash;
    if (h != null && h.isNotEmpty) {
      final got = _fileHashSync(f, h.length);
      if (got.toLowerCase() != h.toLowerCase()) return '哈希不符';
    }
    return null;
  }

  /// [verify] 的异步版：大文件哈希移出主线程，其余判定完全一致。
  Future<String?> verifyAsync(
    String path, {
    bool Function(String path)? isLocalized,
  }) async {
    if (isLocalized?.call(path) == true) return null;
    final f = File(path);
    if (!f.existsSync()) return '不存在';
    final len = f.lengthSync();
    if (len < minSize) return '过小（$len < $minSize）';
    if (actualSize > 0 && len != actualSize) {
      return '大小不符（$len != $actualSize）';
    }
    if (isJson) {
      try {
        jsonDecode(f.readAsStringSync());
      } catch (_) {
        return 'JSON 损坏';
      }
    }
    final h = hash;
    if (h == null || h.isEmpty) return null;
    final hexLen = h.length;
    final String got;
    if (len >= isolateHashThreshold) {
      got = await Isolate.run(() {
        final bytes = File(path).readAsBytesSync();
        return hexLen == 40
            ? sha1.convert(bytes).toString()
            : md5.convert(bytes).toString();
      });
    } else {
      got = _fileHashSync(f, hexLen);
    }
    if (got.toLowerCase() != h.toLowerCase()) return '哈希不符';
    return null;
  }

  static String _fileHashSync(File f, int hexLen) {
    final bytes = f.readAsBytesSync();
    return hexLen == 40 ? sha1.convert(bytes).toString() : md5.convert(bytes).toString();
  }
}

/// 下载进度。
class NetProgress {
  final String stage;
  final int done;
  final int total;
  final String message;
  /// 分块完成字节数（分块下载时可用；非分块为 null）。
  final List<int>? pieces;

  const NetProgress(
    this.stage,
    this.done,
    this.total,
    this.message, {
    this.pieces,
  });

  double get ratio => total <= 0 ? 0 : (done / total).clamp(0.0, 1.0);
}

/// 用户取消。
class NetCancelled implements Exception {
  const NetCancelled();
  @override
  String toString() => '已取消';
}

/// 单个源平均速度过低：[NetFile.download] 据此标记该源失败并自动切换。
class NetSourceTooSlow implements Exception {
  final String url;
  final int bytesPerSec;
  final int thresholdBps;

  const NetSourceTooSlow(this.url, this.bytesPerSec, this.thresholdBps);

  @override
  String toString() =>
      '源速度过慢：$bytesPerSec B/s < $thresholdBps B/s（$url）';
}

/// 低速检测：宽限期后按「本次从该源下载的字节 / 耗时」判平均速度。
///
/// 可注入 [clock] 便于单测；生产用真实 Stopwatch。检测只基于「网络读完一个
/// chunk 后、限速与暂停钩子之前」的时间点，用户主动限速不会被误判为源慢
/// （调用方在限速开启时直接禁用本检测）。
class SpeedGuard {
  SpeedGuard({
    required this.enabled,
    required this.fileBytes,
    required this.grace,
    required this.minBps,
    this.url = '',
    Stopwatch Function()? clock,
  }) : _clock = clock ?? (() => Stopwatch()..start());

  final bool enabled;
  final int fileBytes;
  final Duration grace;
  final int minBps;
  final String url;
  final Stopwatch Function() _clock;
  Stopwatch? _sw;
  int _bytes = 0;
  int? _pauseStartMicros;
  int _pausedTotalMicros = 0;

  /// 暂停等待期间不计入耗时（用户手动暂停不该被当成源慢）。
  void pause() {
    if (_sw != null) _pauseStartMicros ??= _sw!.elapsedMicroseconds;
  }

  /// 恢复计时。
  void resume() {
    final start = _pauseStartMicros;
    if (start != null && _sw != null) {
      _pausedTotalMicros += _sw!.elapsedMicroseconds - start;
      _pauseStartMicros = null;
    }
  }

  /// 喂入从当前源新下载的字节数；速度过低时抛 [NetSourceTooSlow]。
  void add(int bytes) {
    if (!enabled) return;
    _bytes += bytes;
    _sw ??= _clock();
    if (fileBytes < slowSpeedMinFileBytes) return;
    final elapsedMicros = _sw!.elapsedMicroseconds - _pausedTotalMicros;
    if (elapsedMicros < grace.inMicroseconds) return;
    final secs = elapsedMicros / 1000000.0;
    if (secs <= 0) return;
    final bps = (_bytes / secs).round();
    if (bps < minBps) throw NetSourceTooSlow(url, bps, minBps);
  }
}

/// 一个待下载文件：多个源 + 目标路径 + 校验规则。
class NetFile {
  final List<String> sources;
  final String localPath;
  final FileChecker checker;

  /// 「这个路径是否已被汉化 / 原版已被禁用」的判定钩子。
  ///
  /// 命中时下载前校验直接放行：汉化会改写 jar，大小和 SHA1 必然与原版
  /// 清单不符，按原版校验会把汉化删掉重下。下载完成后的校验**不**走这个
  /// 钩子（那是刚落地的新文件，必须严格校验）。
  final bool Function(String path) isLocalized;

  /// 超过此大小才分块（PCL：256 KB）。
  static const int pieceLimit = 256 * 1024;

  /// 单文件并发块数。
  static const int pieces = 4;

  /// 批次级通道健康：某条通道连续失败后整批跳过，不再每个文件都等满超时。
  /// 为 null 时行为与旧版完全一致（逐文件独立重试）。
  final ChannelHealth? health;

  /// 是否允许分块并发下载。
  ///
  /// 默认 true（与历史行为一致）。安装包这类「单文件 + 加速镜像」场景应关掉：
  /// 实测 GitHub 加速镜像上 4 路 Range 并发反而比单连接慢，甚至被拒。
  final bool allowPieces;

  /// 换源后是否允许复用上一源留下的 .part 续传。
  ///
  /// 默认 false：不同源内容未必一致，拼错就是坏包。调用方若有强哈希兜底
  /// （如安装包的官方 SHA256，下完必校验）可置 true，切源不必从头再下。
  final bool allowCrossSourceResume;

  NetFile(
    List<String> urls,
    this.localPath, {
    FileChecker? checker,
    List<String> extraSources = const [],
    bool Function(String path)? isLocalized,
    this.health,
    this.allowPieces = true,
    this.allowCrossSourceResume = false,
  })  : sources = [...urls, ...extraSources],
        checker = checker ?? const FileChecker(),
        isLocalized = isLocalized ?? looksHandled;

  @override
  String toString() => localPath.split(Platform.pathSeparator).last;

  /// 下载并校验。已存在且校验通过时直接返回 false（表示未产生网络下载）。
  ///
  /// [onProgress] 报字节级进度；[onPieces] 报分块完成字节数（分块下载时
  /// 调用；非分块或续传时为空列表）；[cancel] 返回 true 时抛 [NetCancelled]。
  Future<bool> download({
    void Function(NetProgress)? onProgress,
    void Function(List<int> done)? onPieces,
    bool Function()? cancel,
    /// 每个数据块到达前的暂停门：await 它即可挂起下载，不中断连接。
    Future<void> Function()? gate,
    /// 限速钩子：写入每个 chunk 前按字节数 await，全局限速由共享令牌桶实现。
    Future<void> Function(int bytes)? throttle,
    /// 每个实际尝试的下载源发起请求前的钩子（小文件闸门）：
    /// 不只是看首个源，换源回退到官方 CDN 时也会再经过它。
    Future<void> Function(String url)? beforeSource,
    /// 响应体停滞超时：两次数据到达间隔超过它即认定这个源卡死并切换。
    /// 生产用默认值；测试可传短值快速覆盖卡源场景。
    Duration stallTimeout = streamStallTimeout,
    /// 低速切源：[grace] 后平均速度低于 [minBps] 即换源。默认开启；
    /// 全局限速时调用方应传 [enabled] = false 避免误判。
    Duration slowGrace = slowSpeedGrace,
    int slowMinBps = slowSpeedMinBps,
    bool slowGuardEnabled = true,
  }) async {
    // 最近一次分块明细：有分块下载时报告，供 NetProgress 携带给上层。
    List<int>? lastPieces;
    void report(String stage, int done, int total, String msg) =>
        onProgress?.call(
          NetProgress(stage, done, total, msg, pieces: lastPieces),
        );

    // 下载前先看本地是否已有可复用文件。汉化过的 jar 与清单哈希/大小
    // 必然不同，这里必须豁免，否则会把汉化删掉重下。
    final why = await checker.verifyAsync(localPath, isLocalized: isLocalized);
    if (why == null) {
      report('跳过', 1, 1, '已存在：$localPath');
      return false;
    }
    // 校验没过：旧文件必须从目标位置移走。Windows 下 .part → 目标的
    // rename 不会覆盖已存在文件，留着旧文件会导致重下后改名失败；
    // canUseExists=false 的索引类文件同样借此强制刷新。
    try {
      final f = File(localPath);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}

    final dir = Directory(File(localPath).parent.path);
    if (!dir.existsSync()) dir.createSync(recursive: true);

    final srcs = sources.isEmpty
        ? <NetSource>[]
        : sources.map(NetSource.new).toList();
    if (srcs.isEmpty) throw Exception('没有可用下载源：$localPath');

    // 文件总大小：优先清单里的精确值，否则稍后由 HEAD 得到；两者都未知
    // （<=0）时 SpeedGuard 不会生效，避免误判未知大小的流式响应。
    final declaredSize = checker.actualSize > 0 ? checker.actualSize : -1;
    Object? lastError;
    final health = this.health;
    for (var i = 0; i < srcs.length; i++) {
      if (cancel?.call() == true) throw const NetCancelled();
      final src = srcs[i];
      if (src.failed) continue;
      // 该通道在这一批里已经连续失败到被禁用：直接跳过，不再等超时。
      if (health?.isDisabled(src.url) == true) {
        src.failed = true;
        src.error = '本批次该通道已判定不可用';
        continue;
      }
      // 小文件闸门按「实际尝试的源」判断：首源是镜像时不排队，但镜像失败
      // 回退到官方 CDN 的这一次也必须过闸，否则并发回退仍会突发打满 429。
      if (beforeSource != null) {
        await beforeSource(src.url);
      }
      // 暂停门要在「发请求之前」先过一道：只在数据块前检查的话，点暂停仍会
      // 先发出 HEAD/GET 并读到第一个 chunk，慢源上体感是「暂停没反应」。
      if (gate != null) await gate();
      if (cancel?.call() == true) throw const NetCancelled();
      report(
        '下载',
        0,
        1,
        '${i + 1}/${srcs.length} · ${src.url.split('/').last}',
      );
      try {
        // 同一源断流时先原地续传，不急着换源：换源会清掉 .part，
        // 对同一个官方地址（如 Forge maven，BMCLAPI 没镜像）等于白下重来。
        for (var attempt = 0;; attempt++) {
          try {
            await _downloadFrom(
              src.url,
              localPath,
              checker,
              // 只有第一次尝试能复用 .part：换源后内容可能不同，不能接着写。
              // 同一源续传重试（attempt > 0）可以继续用。
              // allowCrossSourceResume 由调用方在有强哈希兜底时开启。
              allowResume:
                  allowCrossSourceResume || i == 0 || attempt > 0,
              onProgress: (d, t) =>
                  report('下载', d, t, t > 0 ? '$d / $t' : '$d B'),
              onPieces: (done) {
                lastPieces = List<int>.from(done);
                onPieces?.call(done);
              },
              cancel: cancel,
              gate: gate,
              throttle: throttle,
              stallTimeout: stallTimeout,
              declaredSize: declaredSize,
              slowGrace: slowGrace,
              slowMinBps: slowMinBps,
              slowGuardEnabled: slowGuardEnabled,
              onMerge: (i, n) => report('合并', 0, 1, '合并分片 $i/$n'),
            );
            // 刚下载的新文件必须严格校验：这里**不**传 isLocalized。
            // 同目录存在 _zh_cn.jar 时若也豁免，损坏的下载会被放行。
            final bad = await checker.verifyAsync(localPath);
            if (bad != null) throw Exception('校验失败：$bad');
            break;
          } catch (e) {
            if (e is NetCancelled) rethrow;
            if (attempt < _kSameSourceResumeRetries &&
                _isResumableStreamError(e) &&
                _hasResumablePartial(localPath)) {
              report(
                '下载',
                0,
                1,
                '连接中断，断点续传重试（第 ${attempt + 1}/$_kSameSourceResumeRetries 次）',
              );
              continue;
            }
            rethrow;
          }
        }
        health?.ok(src.url);
        report('完成', 1, 1, '就绪：$localPath');
        return true;
      } catch (e) {
        src.failed = true;
        src.error = e;
        lastError = e;
        health?.fail(src.url, e);
        // BMCLAPI 镜像 403：通常是该节点被限流/封禁，后面的 bmclapi 源也大概率
        // 同样失败，直接熔断跳过，避免每个镜像白等一遍超时。
        if (isBmclapi403(src.url, e)) {
          for (final rest in srcs.skip(i + 1)) {
            if (isBmclapiUrl(rest.url)) {
              rest.failed = true;
              rest.error = e;
            }
          }
          report('下载', 0, 1, 'BMCLAPI 镜像拒绝访问，已自动切换官方源');
        }
        // 换源重试：目标文件不保留；续传数据由下一次尝试决定是否复用。
        try {
          final f = File(localPath);
          if (f.existsSync()) f.deleteSync();
        } catch (_) {}
      }
    }
    throw Exception('所有源均失败：$localPath（$lastError）');
  }

  Future<void> _downloadFrom(
    String url,
    String outPath,
    FileChecker checker, {
    void Function(int done, int total)? onProgress,
    void Function(List<int> done)? onPieces,
    bool Function()? cancel,
    Future<void> Function()? gate,
    Future<void> Function(int bytes)? throttle,
    bool allowResume = true,
    Duration stallTimeout = streamStallTimeout,
    int declaredSize = -1,
    Duration slowGrace = slowSpeedGrace,
    int slowMinBps = slowSpeedMinBps,
    bool slowGuardEnabled = true,
    void Function(int index, int total)? onMerge,
  }) async {
    // 暂停门：HEAD 探测与后续请求都不能在暂停期间发出去。
    if (gate != null) await gate();
    if (cancel?.call() == true) throw const NetCancelled();
    final client = newHttpClient();
    try {
      // 先探头部：拿大小 + 是否支持 Range。
      // HEAD 只是优化（分块/续传）；部分源（实测 Forge 官方 maven 偶发）
      // HEAD 会挂住而 GET 能出数据，探不到时退回普通单线程 GET，不能直接判死。
      var size = -1;
      var rangeOk = false;
      try {
        final headReq = http.Request('HEAD', Uri.parse(url))..headers.addAll(_ua);
        final head =
            await client.send(headReq).timeout(const Duration(seconds: 10));
        final cl = head.headers['content-length'];
        size = int.tryParse(cl ?? '') ?? -1;
        rangeOk = head.headers['accept-ranges']?.toLowerCase() == 'bytes';
        await head.stream.drain<void>().timeout(const Duration(seconds: 5));
      } catch (_) {
        size = -1;
        rangeOk = false;
      }
      final expect = checker.actualSize > 0 ? checker.actualSize : size;
      // HEAD 给出的大小补进 declaredSize，供低速检测判断是否为大文件。
      final guardSize = declaredSize > 0 ? declaredSize : size;

      // 换源、或服务器不支持 Range 时，旧分片不能复用：不同源内容未必一致，
      // 而忽略 Range 的服务器会把整个文件追加到已有 .part 后面。
      if (!rangeOk || !allowResume) _clearPartials(outPath);
      final p = File('$outPath.part');
      final hasPartial = p.existsSync() && p.lengthSync() > 0;
      // 有 .part 续传数据时优先续传；只有全新下载才启用分块并发。
      if (!hasPartial && allowPieces && expect > 0 && expect >= pieceLimit && rangeOk) {
        await _pieceDownload(
          client,
          url,
          outPath,
          expect,
          onProgress: onProgress,
          onPieces: onPieces,
          cancel: cancel,
          gate: gate,
          throttle: throttle,
          stallTimeout: stallTimeout,
          declaredSize: guardSize,
          slowGrace: slowGrace,
          slowMinBps: slowMinBps,
          slowGuardEnabled: slowGuardEnabled,
          onMerge: onMerge,
        );
      } else {
        await _singleDownload(
          client,
          url,
          outPath,
          expect,
          cancel: cancel,
          gate: gate,
          throttle: throttle,
          canResume: rangeOk,
          onProgress: onProgress,
          stallTimeout: stallTimeout,
          declaredSize: guardSize,
          slowGrace: slowGrace,
          slowMinBps: slowMinBps,
          slowGuardEnabled: slowGuardEnabled,
        );
      }
    } finally {
      client.close();
    }
  }

  /// 删除单线程续传文件与所有分块临时文件。
  static void _clearPartials(String outPath) {
    final candidates = <String>['$outPath.part'];
    for (var i = 0; i < pieces; i++) {
      candidates.add('$outPath.part$i');
    }
    for (final p in candidates) {
      try {
        final f = File(p);
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
    }
  }

  /// 单线程，支持从 .part 断点续传。
  Future<void> _singleDownload(
    http.Client client,
    String url,
    String outPath,
    int expect, {
    void Function(int done, int total)? onProgress,
    bool Function()? cancel,
    Future<void> Function()? gate,
    Future<void> Function(int bytes)? throttle,
    bool canResume = true,
    Duration stallTimeout = streamStallTimeout,
    int declaredSize = -1,
    Duration slowGrace = slowSpeedGrace,
    int slowMinBps = slowSpeedMinBps,
    bool slowGuardEnabled = true,
  }) async {
    final partPath = '$outPath.part';
    var start = 0;
    final pf = File(partPath);
    if (canResume && pf.existsSync()) {
      final len = pf.lengthSync();
      if (expect < 0 || len < expect) start = len;
    }
    final req = http.Request('GET', Uri.parse(url))..headers.addAll(_ua);
    if (start > 0) req.headers['Range'] = 'bytes=$start-';
    // 分块前的那道门只能拦住「读数据」，请求本身仍会发出去；这里补一道，
    // 让暂停态下连 GET 都不发，恢复后才真正开始下载。
    if (gate != null) await gate();
    if (cancel?.call() == true) throw const NetCancelled();
    final resp = await client.send(req).timeout(const Duration(seconds: 60));
    if (resp.statusCode != 200 && resp.statusCode != 206) {
      await resp.stream.drain<void>().timeout(stallTimeout);
      throw Exception('HTTP ${resp.statusCode}');
    }
    // 请求了 Range 但服务器返回 200：说明 Range 被忽略，必须从零覆盖，
    // 否则整文件会被追加到已有 .part 后面，得到损坏内容。
    if (start > 0 && resp.statusCode != 206) start = 0;
    final total = expect > 0
        ? expect
        : (int.tryParse(resp.headers['content-length'] ?? '') ?? 0) + start;
    final sink = pf.openWrite(
      mode: start > 0 ? FileMode.writeOnlyAppend : FileMode.write,
    );
    var done = start;
    final guard = SpeedGuard(
      enabled: slowGuardEnabled && throttle == null,
      fileBytes: declaredSize > 0 ? declaredSize : total,
      grace: slowGrace,
      minBps: slowMinBps,
      url: url,
    );
    try {
      await for (final chunk in resp.stream.timeout(stallTimeout)) {
        if (cancel?.call() == true) throw const NetCancelled();
        if (gate != null) {
          guard.pause();
          await gate();
          guard.resume();
        }
        if (throttle != null) await throttle(chunk.length);
        if (cancel?.call() == true) throw const NetCancelled();
        sink.add(chunk);
        done += chunk.length;
        // 限速开启时 guard 已禁用；这里只统计真实从源读到的字节。
        guard.add(chunk.length);
        onProgress?.call(done, total);
      }
    } finally {
      await sink.close();
    }
    if (expect > 0 && done != expect) {
      throw Exception('大小不符（$done != $expect）');
    }
    // Windows 下 rename 不会覆盖目标文件，改名前先移除旧文件。
    final dest = File(outPath);
    if (dest.existsSync()) dest.deleteSync();
    await pf.rename(outPath);
  }

  /// 分块并发下载：每块单独 .partN，支持续传，最后按序合并。
  Future<void> _pieceDownload(
    http.Client client,
    String url,
    String outPath,
    int size, {
    void Function(int done, int total)? onProgress,
    void Function(List<int> done)? onPieces,
    bool Function()? cancel,
    Future<void> Function()? gate,
    Future<void> Function(int bytes)? throttle,
    Duration stallTimeout = streamStallTimeout,
    int declaredSize = -1,
    Duration slowGrace = slowSpeedGrace,
    int slowMinBps = slowSpeedMinBps,
    bool slowGuardEnabled = true,
    /// 分片合并进度：大文件合并要串行写几十秒，不报进度就会被当成卡死。
    void Function(int index, int total)? onMerge,
  }) async {
    // 超过 256 KB 才分块；按 64 KB 粒度决定块数，最多 [pieces] 块。
    final n = size < pieceLimit
        ? 1
        : (size ~/ (64 * 1024)).clamp(1, pieces);
    final span = (size / n).ceil();
    final done = List<int>.filled(n, 0);
    final errors = <Object>[];
    // 分块共用一个 guard：按「所有块累计字节 / 整体耗时」判速，
    // 避免单块速度天然只有整体 1/n 而被误判为慢源。
    final guard = SpeedGuard(
      enabled: slowGuardEnabled && throttle == null,
      fileBytes: declaredSize > 0 ? declaredSize : size,
      grace: slowGrace,
      minBps: slowMinBps,
      url: url,
    );

    Future<void> lane(int idx) async {
      final from = idx * span;
      final to = (idx + 1) * span - 1 < size ? (idx + 1) * span - 1 : size - 1;
      if (from > to) return;
      final partPath = '$outPath.part$idx';
      final pf = File(partPath);
      var start = from;
      if (pf.existsSync()) {
        final len = pf.lengthSync();
        if (len > to - from + 1) {
          pf.deleteSync();
        } else if (len == to - from + 1) {
          done[idx] = len;
          onProgress?.call(done.fold<int>(0, (a, b) => a + b), size);
          onPieces?.call(List<int>.from(done));
          return;
        } else {
          start = from + len;
          done[idx] = len;
        }
      }
      final req = http.Request('GET', Uri.parse(url))..headers.addAll(_ua);
      req.headers['Range'] = 'bytes=$start-$to';
      // 同单线程：暂停态下不要发出分块 GET，否则 4 条车道会同时悬在网络上。
      if (gate != null) await gate();
      if (cancel?.call() == true) throw const NetCancelled();
      final resp = await client.send(req).timeout(const Duration(seconds: 60));
      if (resp.statusCode != 206) {
        await resp.stream.drain<void>().timeout(stallTimeout);
        throw Exception(
          resp.statusCode == 200
              ? '分块 $idx：服务器未响应 Range（HTTP 200）'
              : '分块 $idx HTTP ${resp.statusCode}',
        );
      }
      final sink = pf.openWrite(
        mode: pf.existsSync() ? FileMode.writeOnlyAppend : FileMode.write,
      );
      try {
        await for (final chunk in resp.stream.timeout(stallTimeout)) {
          if (cancel?.call() == true) throw const NetCancelled();
          if (gate != null) {
            guard.pause();
            await gate();
            guard.resume();
          }
          if (throttle != null) await throttle(chunk.length);
          if (cancel?.call() == true) throw const NetCancelled();
          sink.add(chunk);
          done[idx] += chunk.length;
          guard.add(chunk.length);
          onProgress?.call(done.fold<int>(0, (a, b) => a + b), size);
          onPieces?.call(List<int>.from(done));
        }
      } finally {
        await sink.close();
      }
      if (done[idx] != to - from + 1) {
        throw Exception('分块 $idx 大小不符');
      }
    }

    final lanes = <Future<void>>[];
    for (var i = 0; i < n; i++) {
      lanes.add(lane(i).catchError((Object e) {
        if (e is NetCancelled) return;
        errors.add(e);
      }));
    }
    await Future.wait(lanes);
    if (errors.isNotEmpty) throw errors.first;
    if (cancel?.call() == true) throw const NetCancelled();

    // 各 lane 完成时点不同，最后一块收尾后补一次全量分块上报，
    // 避免上层拿到的 pieces 停留在「还差一个块」的快照。
    onPieces?.call(List<int>.from(done));
    onProgress?.call(size, size);

    // 按序合并到 .part，再原子改名。
    final merged = File('$outPath.part');
    final sink = merged.openWrite();
    for (var i = 0; i < n; i++) {
      onMerge?.call(i, n);
      await sink.addStream(File('$outPath.part$i').openRead());
    }
    await sink.close();
    onMerge?.call(n, n);
    if (merged.lengthSync() != size) {
      throw Exception('合并后大小不符（${merged.lengthSync()} != $size）');
    }
    final dest = File(outPath);
    if (dest.existsSync()) dest.deleteSync();
    await merged.rename(outPath);
    for (var i = 0; i < n; i++) {
      try {
        File('$outPath.part$i').deleteSync();
      } catch (_) {}
    }
  }
}

/// 是否为 BMCLAPI 镜像 URL（含 bangbang93 / bmclapi 域名）。
bool isBmclapiUrl(String url) {
  final u = url.toLowerCase();
  return u.contains('bmclapi') || u.contains('bangbang93.com');
}

/// 是否是一次 BMCLAPI 403 失败：源是 bmclapi 且错误里含 403。
bool isBmclapi403(String url, Object error) =>
    isBmclapiUrl(url) && error.toString().contains('403');

/// PCL 的 DlSource* 系列：把一个官方 URL 展开成候选源数组。
///
/// 顺序与 PCL 一致：镜像在前、官方在后，由 [NetFile] 逐一尝试。
class DlSources {
  const DlSources._();

  static const _mirror = 'https://bmclapi2.bangbang93.com';

  static List<String> launcherOrMeta(String original) => [
        _rewrite(
          original,
          const {
            'https://piston-data.mojang.com': _mirror,
            'https://piston-meta.mojang.com': _mirror,
            'https://launcher.mojang.com': _mirror,
            'https://launchermeta.mojang.com': _mirror,
          },
        ),
        original,
      ];

  static List<String> resource(String original) {
    final norm = original.replaceFirst(
      'http://resources.download.minecraft.net',
      'https://resources.download.minecraft.net',
    );
    // 资源对象是成千上万个几 KB 的小文件，瓶颈在单请求延迟而不是带宽。
    // 实测（同一网络）BMCLAPI 单资源平均 ~3.2s，Mojang 官方 ~0.7s：
    // 镜像在前会让 3600 个资源拖成几小时，所以官方在前、镜像兜底。
    return [
      norm,
      _rewrite(
        norm,
        const {
          'https://piston-data.mojang.com': '$_mirror/assets',
          'https://piston-meta.mojang.com': '$_mirror/assets',
          'https://resources.download.minecraft.net': '$_mirror/assets',
        },
      ),
    ];
  }

  /// 加载器库同样保留原址兜底。
  ///
  /// 原址是 Forge/Fabric 自己的 maven（不是 Mojang 官方域），本身有效；
  /// BMCLAPI 整站不可达时若没有这一层，加载器库会全部失败、加载器装不上。
  static List<String> library(String original) {
    // 加载器 maven（Forge/NeoForge/Fabric/Quilt）同样有 BMCLAPI 镜像；
    // 实测官方 maven.minecraftforge.net 在部分网络下直接不可达，而
    // bmclapi2 的 /maven 能正常提供同一路径（PCL 也走这里）。
    final maven = _rewrite(
      original,
      const {
        'https://piston-data.mojang.com': '$_mirror/maven',
        'https://piston-meta.mojang.com': '$_mirror/maven',
        'https://libraries.minecraft.net': '$_mirror/maven',
        'https://maven.minecraftforge.net': '$_mirror/maven',
        'https://files.minecraftforge.net/maven': '$_mirror/maven',
        'https://maven.neoforged.net/releases': '$_mirror/maven',
        'https://maven.fabricmc.net': '$_mirror/maven',
        'https://maven.quiltmc.org/repository/release': '$_mirror/maven',
      },
    );
    final libraries = _rewrite(
      original,
      const {
        'https://piston-data.mojang.com': '$_mirror/libraries',
        'https://piston-meta.mojang.com': '$_mirror/libraries',
        'https://libraries.minecraft.net': '$_mirror/libraries',
      },
    );
    // 原址对所有库都保留：普通库是 Mojang 官方 CDN，加载器库是各自的 maven。
    final out = <String>[];
    for (final u in [maven, libraries, original]) {
      if (!out.contains(u)) out.add(u);
    }
    return out;
  }

  /// Mod 下载源：CurseForge CDN 走国内镜像 mod.mcimirror.top，原址兜底。
  ///
  /// Modrinth CDN（cdn.modrinth.com）暂无可靠的国内 mod 镜像，
  /// 保留原址直连——避免瞎编域名导致下载失败。PCL 的 DlSourceModGet
  /// 同样只对 forgecdn 做镜像改写。
  static const _modMirrorHost = 'mod.mcimirror.top';

  static List<String> mod(String original) {
    final uri = Uri.tryParse(original);
    final host = uri?.host.toLowerCase() ?? '';
    if (host != 'forgecdn.net' && !host.endsWith('.forgecdn.net')) {
      return [original];
    }
    // 任一 forgecdn 子域（edge/media/mediafilez/...）都按同一路径规则换镜像。
    final mirrored = uri!
        .replace(scheme: 'https', host: _modMirrorHost)
        .toString();
    return mirrored == original ? [original] : [mirrored, original];
  }

  /// 所有单文件/MC 资源下载的统一入口：按 URL 的域名自动套用对应源规则。
  ///
  /// 规则与 PCL 对齐，各处下载（资源下载中心、整合包安装、补下、Mod 更新）
  /// 一律先经过这里，不再各自手写 DlSources.mod/resource/library：
  /// - CurseForge CDN（*.forgecdn.net）→ mod.mcimirror.top 优先，原址兜底
  /// - Mojang 资源对象 → 官方优先，BMCLAPI /assets 兜底
  /// - Mojang/加载器库 maven → BMCLAPI /maven 优先，原址兜底
  /// - Mojang meta/launcher → BMCLAPI 优先，原址兜底
  /// - 其它（Modrinth CDN、常见外链等）→ 原址直连
  static List<String> forFile(String original) {
    final url = original.trim();
    if (url.isEmpty) return const [];
    final uri = Uri.tryParse(url);
    final host = (uri?.host ?? '').toLowerCase();
    final path = uri?.path ?? '';
    if (host == 'forgecdn.net' || host.endsWith('.forgecdn.net')) {
      return mod(url);
    }
    if (host == 'resources.download.minecraft.net') {
      return resource(url);
    }
    // Mojang 版本对象里的资源文件（piston-data /assets/）走资源镜像规则；
    // 其余 piston-data / piston-meta 是元数据与对象，根路径镜像即可，
    // 不能归到 maven（会先请求一条带 /maven 的错路径浪费一次往返）。
    if (host == 'piston-data.mojang.com' && path.contains('/assets/')) {
      return resource(url);
    }
    // 部分 version json 把 libraries 挂在 piston-data / piston-meta 上
    // （如 net.minecraft:client 的映射）。这类路径必须按库规则走，
    // 归到 launcherOrMeta 只会把 /maven 前缀镜像错位。
    const libPrefixes = ['/libraries/', '/maven/', '/maven2/'];
    if ((host == 'piston-data.mojang.com' ||
            host == 'piston-meta.mojang.com') &&
        libPrefixes.any(path.startsWith)) {
      return library(url);
    }
    if (host == 'libraries.minecraft.net' ||
        host == 'maven.minecraftforge.net' ||
        host == 'files.minecraftforge.net' ||
        host == 'maven.neoforged.net' ||
        host == 'maven.fabricmc.net' ||
        host == 'maven.quiltmc.org') {
      return library(url);
    }
    if (host == 'piston-meta.mojang.com' ||
        host == 'piston-data.mojang.com' ||
        host == 'launcher.mojang.com' ||
        host == 'launchermeta.mojang.com' ||
        host.endsWith('.mojang.com')) {
      return launcherOrMeta(url);
    }
    return [url];
  }

  static String _rewrite(String url, Map<String, String> map) {
    for (final e in map.entries) {
      if (url.startsWith(e.key)) return url.replaceFirst(e.key, e.value);
    }
    return url;
  }
}

/// 该下载地址是否直连 CurseForge 的官方 CDN（会按 IP 限流的那一类）。
/// 镜像（`mod.mcimirror.top`）和 Modrinth CDN 不算。
///
/// 按 URL 的 host 后缀判断，不用 `contains`：避免路径/参数里出现
/// `curseforge.com` 字样时被误判成官方源而白吃闸门。
bool _isCurseForgeHost(String url) {
  final host = Uri.tryParse(url)?.host.toLowerCase() ?? '';
  if (host.isEmpty) return false;
  return host == 'curseforge.com' ||
      host.endsWith('.curseforge.com') ||
      host == 'forgecdn.net' ||
      host.endsWith('.forgecdn.net');
}

/// 批量下载任务（对应 PCL 的 LoaderDownload）：统一并发、聚合进度、取消。
class NetTask {
  final List<NetFile> files;
  int _doneFiles = 0;
  int _failed = 0;
  bool _cancelled = false;
  final List<String> _failedFiles = <String>[];

  NetTask(this.files);

  int get failed => _failed;
  bool get isCancelled => _cancelled;

  /// 下载失败的文件路径清单，供 UI 明确告诉用户缺了什么（PCL 同款策略：
  /// 失败不静默吞掉，列出具体文件才能重试）。
  List<String> get failedFiles => List.unmodifiable(_failedFiles);

  /// [concurrency] 同时下载的文件数（PCL 用线程上限控制）。
  Future<void> run({
    int concurrency = 6,
    void Function(NetProgress)? onProgress,
    bool Function()? cancel,
    /// 逐文件进度（下载管理页按文件登记用）；[index] 对应 [files] 下标。
    void Function(int index, NetProgress p)? onFileProgress,
    /// 逐文件分块明细（[index] 对应 [files] 下标；[done] 为各块完成字节数，
    /// 非分块下载时为空列表）。分块可视化用。
    void Function(int index, List<int> done)? onFilePieces,
    /// 单文件完成；[skipped] 为 true 表示本地文件已存在且校验通过。
    void Function(int index, bool skipped)? onFileDone,
    /// 单文件失败（取消除外，取消由外层 cancel 判断）。
    void Function(int index, Object error)? onFileFailed,
    /// 按文件下标取暂停门；不传则不支持单文件暂停。
    Future<void> Function(int index)? gate,
    /// 全局限速钩子，透传给每个 [NetFile.download]。
    Future<void> Function(int bytes)? throttle,
  }) async {
    var next = 0;
    final total = files.length;
    final bytes = List<int>.filled(total, 0);
    // 小文件闸门：CurseForge 官方 CDN 按 IP 限流，几百个小文件同时打过去会 429。
    // 小于 1 MB 的请求串行化到约 4 次/秒（250 ms 间隔），大文件不排队。
    // 只对官方 CDN 直连生效：走镜像（mod.mcimirror.top）或 Modrinth CDN 时
    // 不排队——以前所有小文件都过闸门，几百个小 Mod 光排队就一分多钟。
    const int smallFileBytes = 1024 * 1024;
    const Duration smallFileGap = Duration(milliseconds: 250);
    Future<void> smallTail = Future<void>.value();
    Future<void> smallFileGate() {
      final prev = smallTail;
      smallTail = prev.then((_) => Future<void>.delayed(smallFileGap));
      return prev;
    }
    // 优先用清单里的精确大小；未知时读已有文件大小作为进度基准，
    // 避免「跳过/完成」上报的 1 字节把聚合进度条拉回起点。
    final sizes = List<int>.generate(total, (i) {
      final c = files[i].checker;
      if (c.actualSize > 0) return c.actualSize;
      final f = File(files[i].localPath);
      return f.existsSync() ? f.lengthSync() : 1;
    });

    void reportFile(int i, int done, int size) {
      bytes[i] = done;
      sizes[i] = size > 0 ? size : 1;
      final sum = bytes.fold<int>(0, (a, b) => a + b);
      final all = sizes.fold<int>(0, (a, b) => a + b);
      onProgress?.call(
        NetProgress('批量下载', sum, all, '${_doneFiles + _failed}/$total 个文件'),
      );
    }

    Future<void> lane() async {
      while (true) {
        if (_cancelled || cancel?.call() == true) {
          _cancelled = true;
          return;
        }
        final i = next++;
        if (i >= total) return;
        try {
          final f = files[i];
          // 小文件先过闸门，避免瞬时并发把 CF 官方 CDN 的 IP 限流打满。
          // 闸门按实际尝试的源判断（放在 NetFile.download 的换源循环里）：
          // 首选镜像不排队，镜像失败回退到官方 CDN 时仍然排队。
          final sizeHint =
              f.checker.actualSize > 0 ? f.checker.actualSize : sizes[i];
          final skipped = !(await f.download(
            onProgress: (p) {
              if (p.stage == '下载') {
                reportFile(i, p.done, p.total > 0 ? p.total : sizes[i]);
              }
              onFileProgress?.call(i, p);
            },
            onPieces: (done) => onFilePieces?.call(i, done),
            cancel: () => _cancelled || (cancel?.call() ?? false),
            gate: gate == null ? null : () => gate(i),
            throttle: throttle,
            beforeSource: (url) async {
              if (sizeHint < smallFileBytes && _isCurseForgeHost(url)) {
                await smallFileGate();
              }
            },
          ));
          // 成功或已有文件：按真实大小计入，忽略引擎内部的 1/1 占位进度。
          reportFile(i, sizes[i], sizes[i]);
          onFileDone?.call(i, skipped);
          _doneFiles++;
        } catch (e) {
          if (e is NetCancelled) {
            _cancelled = true;
            return;
          }
          _failed++;
          _failedFiles.add(files[i].localPath);
          onFileFailed?.call(i, e);
        }
      }
    }

    final lanes = <Future<void>>[];
    for (var i = 0; i < concurrency && i < total; i++) {
      lanes.add(lane());
    }
    await Future.wait(lanes);
    onProgress?.call(
      NetProgress(
        '批量下载',
        total,
        total,
        '完成 $_doneFiles/$total${_failed > 0 ? '，$_failed 个失败' : ''}'
        '${_cancelled ? '，已取消' : ''}',
      ),
    );
  }
}
