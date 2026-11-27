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

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;

import '../core/http_client.dart' show newHttpClient;

const _ua = {
  'User-Agent':
      'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
      '(KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36',
};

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

  /// 校验本地文件是否可直接复用。返回 null 表示通过，否则给出原因。
  String? verify(String path) {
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

  const NetProgress(this.stage, this.done, this.total, this.message);

  double get ratio => total <= 0 ? 0 : (done / total).clamp(0.0, 1.0);
}

/// 用户取消。
class NetCancelled implements Exception {
  const NetCancelled();
  @override
  String toString() => '已取消';
}

/// 一个待下载文件：多个源 + 目标路径 + 校验规则。
class NetFile {
  final List<String> sources;
  final String localPath;
  final FileChecker checker;

  /// 超过此大小才分块（PCL：256 KB）。
  static const int pieceLimit = 256 * 1024;

  /// 单文件并发块数。
  static const int pieces = 4;

  NetFile(
    List<String> urls,
    this.localPath, {
    FileChecker? checker,
    List<String> extraSources = const [],
  })  : sources = [...urls, ...extraSources],
        checker = checker ?? const FileChecker();

  @override
  String toString() => localPath.split(Platform.pathSeparator).last;

  /// 下载并校验。已存在且校验通过时直接返回 false（表示未产生网络下载）。
  ///
  /// [onProgress] 报字节级进度；[cancel] 返回 true 时抛 [NetCancelled]。
  Future<bool> download({
    void Function(NetProgress)? onProgress,
    bool Function()? cancel,
  }) async {
    void report(String stage, int done, int total, String msg) =>
        onProgress?.call(NetProgress(stage, done, total, msg));

    final why = checker.verify(localPath);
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

    Object? lastError;
    for (var i = 0; i < srcs.length; i++) {
      if (cancel?.call() == true) throw const NetCancelled();
      final src = srcs[i];
      if (src.failed) continue;
      report(
        '下载',
        0,
        1,
        '${i + 1}/${srcs.length} · ${src.url.split('/').last}',
      );
      try {
        await _downloadFrom(
          src.url,
          localPath,
          checker,
          // 只有第一次尝试能复用 .part：换源后内容可能不同，不能接着写。
          allowResume: i == 0,
          onProgress: (d, t) => report('下载', d, t, t > 0 ? '$d / $t' : '$d B'),
          cancel: cancel,
        );
        final bad = checker.verify(localPath);
        if (bad != null) throw Exception('校验失败：$bad');
        report('完成', 1, 1, '就绪：$localPath');
        return true;
      } catch (e) {
        if (e is NetCancelled) rethrow;
        src.failed = true;
        src.error = e;
        lastError = e;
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
    bool Function()? cancel,
    bool allowResume = true,
  }) async {
    final client = newHttpClient();
    try {
      // 先探头部：拿大小 + 是否支持 Range。
      final headReq = http.Request('HEAD', Uri.parse(url))..headers.addAll(_ua);
      final head = await client.send(headReq).timeout(const Duration(seconds: 25));
      final cl = head.headers['content-length'];
      final size = int.tryParse(cl ?? '') ?? -1;
      final rangeOk = head.headers['accept-ranges']?.toLowerCase() == 'bytes';
      await head.stream.drain<void>();
      final expect = checker.actualSize > 0 ? checker.actualSize : size;

      // 换源、或服务器不支持 Range 时，旧分片不能复用：不同源内容未必一致，
      // 而忽略 Range 的服务器会把整个文件追加到已有 .part 后面。
      if (!rangeOk || !allowResume) _clearPartials(outPath);
      final p = File('$outPath.part');
      final hasPartial = p.existsSync() && p.lengthSync() > 0;
      // 有 .part 续传数据时优先续传；只有全新下载才启用分块并发。
      if (!hasPartial && expect > 0 && expect >= pieceLimit && rangeOk) {
        await _pieceDownload(
          client,
          url,
          outPath,
          expect,
          onProgress: onProgress,
          cancel: cancel,
        );
      } else {
        await _singleDownload(
          client,
          url,
          outPath,
          expect,
          cancel: cancel,
          canResume: rangeOk,
          onProgress: onProgress,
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
    bool canResume = true,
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
    final resp = await client.send(req).timeout(const Duration(seconds: 60));
    if (resp.statusCode != 200 && resp.statusCode != 206) {
      await resp.stream.drain<void>();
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
    try {
      await for (final chunk in resp.stream) {
        if (cancel?.call() == true) throw const NetCancelled();
        sink.add(chunk);
        done += chunk.length;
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
    bool Function()? cancel,
  }) async {
    // 超过 256 KB 才分块；按 64 KB 粒度决定块数，最多 [pieces] 块。
    final n = size < pieceLimit
        ? 1
        : (size ~/ (64 * 1024)).clamp(1, pieces);
    final span = (size / n).ceil();
    final done = List<int>.filled(n, 0);
    final errors = <Object>[];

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
          return;
        } else {
          start = from + len;
          done[idx] = len;
        }
      }
      final req = http.Request('GET', Uri.parse(url))..headers.addAll(_ua);
      req.headers['Range'] = 'bytes=$start-$to';
      final resp = await client.send(req).timeout(const Duration(seconds: 60));
      if (resp.statusCode != 206) {
        await resp.stream.drain<void>();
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
        await for (final chunk in resp.stream) {
          if (cancel?.call() == true) throw const NetCancelled();
          sink.add(chunk);
          done[idx] += chunk.length;
          onProgress?.call(done.fold<int>(0, (a, b) => a + b), size);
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

    // 按序合并到 .part，再原子改名。
    final merged = File('$outPath.part');
    final sink = merged.openWrite();
    for (var i = 0; i < n; i++) {
      await sink.addStream(File('$outPath.part$i').openRead());
    }
    await sink.close();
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
    return [
      _rewrite(
        norm,
        const {
          'https://piston-data.mojang.com': '$_mirror/assets',
          'https://piston-meta.mojang.com': '$_mirror/assets',
          'https://resources.download.minecraft.net': '$_mirror/assets',
        },
      ),
      norm,
    ];
  }

  /// PCL：加载器库不再尝试 Mojang 官方源（本来就不在官方域上）。
  static List<String> library(String original) {
    final isLoader = original.contains('minecraftforge') ||
        original.contains('fabricmc') ||
        original.contains('neoforged');
    final maven = _rewrite(
      original,
      const {
        'https://piston-data.mojang.com': '$_mirror/maven',
        'https://piston-meta.mojang.com': '$_mirror/maven',
        'https://libraries.minecraft.net': '$_mirror/maven',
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
    return isLoader ? [maven, libraries] : [maven, libraries, original];
  }

  static List<String> mod(String original) {
    // PCL 的 DlSourceModGet 当前直接返回原址；保留镜像改写作为可选。
    return [original];
  }

  static String _rewrite(String url, Map<String, String> map) {
    for (final e in map.entries) {
      if (url.startsWith(e.key)) return url.replaceFirst(e.key, e.value);
    }
    return url;
  }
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
  }) async {
    var next = 0;
    final total = files.length;
    final bytes = List<int>.filled(total, 0);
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
          await f.download(
            onProgress: (p) {
              if (p.stage == '下载') {
                reportFile(i, p.done, p.total > 0 ? p.total : sizes[i]);
              }
            },
            cancel: () => _cancelled || (cancel?.call() ?? false),
          );
          // 成功或已有文件：按真实大小计入，忽略引擎内部的 1/1 占位进度。
          reportFile(i, sizes[i], sizes[i]);
          _doneFiles++;
        } catch (e) {
          if (e is NetCancelled) {
            _cancelled = true;
            return;
          }
          _failed++;
          _failedFiles.add(files[i].localPath);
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
