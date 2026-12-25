/// 自动更新执行器：下载安装包 → 校验官方 SHA256 → 启动安装程序。
///
/// 只做「下载并交给安装程序」这一步，不负责替换正在运行的自身文件——
/// Inno Setup 安装程序带 /CLOSEAPPLICATIONS 自行关闭旧实例，完成后用户重开即可。
///
/// 三个外部动作都可注入，便于单测覆盖失败分支而不真的联网或装软件。
library;

import 'dart:async';
import 'dart:io';

import 'download.dart' show assertWithinDir;
import '../launcher/net_engine.dart' show FileChecker, NetFile, NetProgress;
import 'update_checker.dart'
    show Sha256CheckResult, UpdateInfo, verifyInstallerSha256;

/// 自动更新所处阶段（进度回调与结果共用）。
enum AutoUpdateStep {
  preparing,
  downloading,
  verifying,
  launching,
  done,
  failed,
}

/// 一次自动更新的最终结果。
class AutoUpdateResult {
  final AutoUpdateStep step;
  final String message;
  final String? installerPath;

  const AutoUpdateResult(this.step, this.message, {this.installerPath});

  bool get ok => step == AutoUpdateStep.done;
}

typedef AutoUpdateProgress = void Function(
  AutoUpdateStep step,
  int downloaded,
  int total,
);

typedef InstallerDownloader = Future<int> Function(
  String url,
  String outPath, {
  void Function(int downloaded, int total)? progressCb,
  String? guardRoot,
});

/// 多源下载器：一次拿到全部候选源，由下载层自行排序、切源、跨源续传。
///
/// [allowCrossSourceResume] 为 true 表示切换源时允许接着上一个源的 .part 续传，
/// 只有调用方握有强哈希（安装包 SHA256）兜底时才该打开。
typedef MultiSourceDownloader = Future<int> Function(
  List<String> urls,
  String outPath, {
  void Function(int downloaded, int total)? progressCb,
  String? guardRoot,
  bool allowCrossSourceResume,
});

/// 源竞速探测：返回按「预计速度」排好序的候选源（慢的排后面，不可达的排最后）。
typedef SourceProbe = Future<List<String>> Function(List<String> urls);

typedef HashVerifier = Future<Sha256CheckResult> Function(
  String path,
  String expected,
);

typedef InstallerLauncher = Future<void> Function(String path);

class AutoUpdater {
  /// Inno Setup 的静默参数：不弹安装向导、装完不重启、关闭正在运行的旧实例。
  static const String silentArgs = '/VERYSILENT /NORESTART /CLOSEAPPLICATIONS';

  /// 源竞速探测：返回按「实测吞吐量」排好序的候选源（快的前面，不可达最后）。
  static const Duration probeTimeout = Duration(seconds: 5);

  /// 单个源最多采样这么久就停止读取，按实际收到的字节数算吞吐量。
  static const Duration probeSampleWindow = Duration(seconds: 2);

  /// 单个源最多读取这么多字节用于测速，避免探测本身消耗过多流量。
  static const int probeSampleBytes = 256 * 1024;

  /// 注入的单源下载器（测试/自定义用）。为 null 时走默认多源下载。
  final InstallerDownloader? _downloadOverride;
  final MultiSourceDownloader _downloadAll;
  final SourceProbe _probe;
  final HashVerifier _verify;
  final InstallerLauncher _launch;

  const AutoUpdater({
    InstallerDownloader? download,
    MultiSourceDownloader? downloadAll,
    SourceProbe? probe,
    HashVerifier? verify,
    InstallerLauncher? launch,
  }) : _downloadOverride = download,
       _downloadAll = downloadAll ?? _defaultMultiDownload,
       _probe = probe ?? probeSourceOrder,
       _verify = verify ?? verifyInstallerSha256,
       _launch = launch ?? _launchInstaller;

  /// 默认多源下载：关掉分块并发、打开跨源续传。
  ///
  /// 更新包是「单个大文件、走 GitHub 加速镜像」的场景，实测镜像上 4 路 Range
  /// 并发比单连接更慢甚至被拒（2026-12 实测：并发 4×2 MB 全部失败，单连接
  /// 1.5 MB/s 正常）。跨源续传之所以敢开，是因为下载完必过官方 SHA256 校验，
  /// 拼错只会校验失败重来，不会装到坏包。
  static Future<int> _defaultMultiDownload(
    List<String> urls,
    String outPath, {
    void Function(int downloaded, int total)? progressCb,
    String? guardRoot,
    bool allowCrossSourceResume = false,
  }) async {
    if (guardRoot != null) assertWithinDir(guardRoot, outPath);
    final netFile = NetFile(
      urls,
      outPath,
      checker: const FileChecker(minSize: 1),
      allowPieces: false,
      allowCrossSourceResume: allowCrossSourceResume,
    );
    await netFile.download(
      onProgress: (NetProgress p) {
        // NetFile 完成阶段会报 (1,1) 的阶段进度，不能覆盖字节进度。
        if (p.stage == '下载') progressCb?.call(p.done, p.total);
      },
    );
    return File(outPath).lengthSync();
  }

  /// 并发测一把每个源的吞吐量（字节/秒），按快慢排序。
  ///
  /// 不能只测首字节耗时：实测 gh-proxy 首字节 1s、后续仅 ~19 KB/s，
  /// ghfast 首字节 3s、后续 ~345 KB/s；按首包延迟会把慢 18 倍的源排前面，
  /// 且 19 KB/s 高于低速切源阈值（2 KiB/s）不会自动换源，30 MB 更新包要下
  /// 二十多分钟。这里改为每个源读最多 256 KiB / 2 秒，按实际字节/耗时排序。
  /// 探测失败或超时的源仍留在列表末尾，最终下载失败由 NetFile 重试兜底。
  static Future<List<String>> probeSourceOrder(List<String> urls) async {
    if (urls.length < 2) return urls;
    final speeds = await Future.wait(urls.map(_probeOne));
    final order = List<int>.generate(urls.length, (i) => i);
    order.sort((a, b) {
      final ca = speeds[a];
      final cb = speeds[b];
      if (ca == null && cb == null) return a.compareTo(b);
      if (ca == null) return 1;
      if (cb == null) return -1;
      return cb.compareTo(ca);
    });
    return [for (final i in order) urls[i]];
  }

  /// 单源探测：读一小段响应体算实际吞吐量（字节/秒），失败返回 null。
  static Future<int?> _probeOne(String url) async {
    final client = HttpClient()..connectionTimeout = probeTimeout;
    try {
      final req = await client.getUrl(Uri.parse(url));
      req.headers.set(
        HttpHeaders.rangeHeader,
        'bytes=0-${probeSampleBytes - 1}',
      );
      final resp = await req.close().timeout(probeTimeout);
      if (resp.statusCode >= 400) {
        // 失败响应：单次订阅把响应体丢掉即可（不能再二次订阅同一个流）。
        await resp.drain<void>().timeout(probeTimeout).catchError((_) {});
        return null;
      }
      var received = 0;
      final done = Completer<void>();
      void finish() {
        if (!done.isCompleted) done.complete();
      }

      final sw = Stopwatch()..start();
      final timer = Timer(probeSampleWindow, finish);
      final sub = resp.listen(
        (chunk) {
          received += chunk.length;
          if (received >= probeSampleBytes) finish();
        },
        onDone: finish,
        // 中途断流：已收到的字节照常参与测速，避免把只吐一点就断的源
        // 误当成 0 字节不可达；下载阶段仍会按失败重试。
        onError: (_) => finish(),
        cancelOnError: true,
      );
      await done.future;
      sw.stop();
      timer.cancel();
      // 取消订阅后底层连接由 finally 的 client.close(force: true) 强制断开。
      await sub.cancel().catchError((_) {});
      if (received <= 0) return null;
      final micros = sw.elapsedMicroseconds;
      if (micros <= 0) return received * 1000000;
      return (received * 1000000 / micros).round();
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  /// 通过 ShellExecute 启动安装程序，使其能弹出 UAC 提升到管理员权限。
  /// 直接 Process.start(exe) 在 Windows 上遇到 manifest 请求提权时会报 740。
  static Future<void> _launchInstaller(String path) async {
    final quoted = path.replaceAll("'", "''");
    final script =
        "Start-Process -FilePath '$quoted' "
        "-ArgumentList '$silentArgs' -Verb RunAs";
    await Process.start('powershell', [
      '-NoProfile',
      '-NonInteractive',
      '-Command',
      script,
    ]);
    // 不等待安装完成：Start-Process 已在另一个进程里运行，这里只确认启动成功。
  }

  /// 把远端版本号收敛成安全的文件名片段，防止路径穿越。
  static String safeVersion(String version) {
    final v = version.replaceAll(RegExp(r'[^0-9.]'), '');
    return v.isEmpty ? 'latest' : v;
  }

  Future<AutoUpdateResult> run({
    required UpdateInfo info,
    required String saveDir,
    AutoUpdateProgress? onProgress,
  }) async {
    final urls = info.installerDownloadUrls;
    if (urls.isEmpty) {
      return const AutoUpdateResult(
        AutoUpdateStep.failed,
        'version.json 未提供安装包直链，无法自动下载。请打开下载页手动安装。',
      );
    }

    final version = safeVersion(info.version);
    final dir = Directory(saveDir);
    try {
      if (!dir.existsSync()) dir.createSync(recursive: true);
    } catch (e) {
      return AutoUpdateResult(AutoUpdateStep.failed, '创建更新目录失败：$e');
    }
    final path =
        '$saveDir${Platform.pathSeparator}'
        'MCWorkshop_Setup_v$version.exe';

    onProgress?.call(AutoUpdateStep.preparing, 0, 0);
    final errors = <String>[];
    var downloadedOk = false;
    final override = _downloadOverride;
    if (override != null) {
      // 注入的下载器：逐个源尝试（测试与自定义下载器沿用这一行为）。
      for (final url in urls) {
        try {
          await override(
            url,
            path,
            progressCb: (n, total) =>
                onProgress?.call(AutoUpdateStep.downloading, n, total),
            guardRoot: saveDir,
          );
          downloadedOk = true;
          break;
        } catch (e) {
          errors.add('$url → $e');
          _discard(path);
          // 回退源时把进度归零，避免 UI 显示上一段残留的百分比。
          onProgress?.call(AutoUpdateStep.preparing, 0, 0);
        }
      }
    } else {
      // 默认路径：先竞速排序（快的源先用），再交给多源下载器一次下完。
      // 切源时保留 .part 续传，慢网下不会每次都从 0 重来。
      var ordered = urls;
      if (urls.length > 1) {
        try {
          final probed = await _probe(urls);
          // 只接受「同一批源的重排」，防止注入的探测器凭空塞进未知地址。
          if (probed.length == urls.length && probed.every(urls.contains)) {
            ordered = probed;
          }
        } catch (_) {
          // 探测只是加速手段，失败就按清单顺序继续。
        }
      }
      try {
        await _downloadAll(
          ordered,
          path,
          progressCb: (n, total) =>
              onProgress?.call(AutoUpdateStep.downloading, n, total),
          guardRoot: saveDir,
          // 有官方 SHA256 兜底才敢跨源续传：拼错会校验失败，不会装坏包。
          allowCrossSourceResume: info.sha256.trim().isNotEmpty,
        );
        downloadedOk = true;
      } catch (e) {
        errors.add(
          '已尝试 ${ordered.length} 个源'
          '（${ordered.map(_shortSource).join('、')}）→ $e',
        );
        _discard(path);
        onProgress?.call(AutoUpdateStep.preparing, 0, 0);
      }
    }
    if (!downloadedOk) {
      return AutoUpdateResult(
        AutoUpdateStep.failed,
        "下载新版本失败：${errors.join('；')}\n请打开下载页手动安装。",
        installerPath: path,
      );
    }

    onProgress?.call(AutoUpdateStep.verifying, 0, 0);
    try {
      final check = await _verify(path, info.sha256);
      if (check == Sha256CheckResult.mismatch) {
        // 哈希不符就不交给安装程序，避免装到被替换/损坏的文件。
        _discard(path);
        return AutoUpdateResult(
          AutoUpdateStep.failed,
          '安装包校验失败，与官方 SHA256 不符，已删除该文件。'
          '请打开下载页重新获取。',
        );
      }
    } catch (e) {
      _discard(path);
      return AutoUpdateResult(AutoUpdateStep.failed, '安装包校验出错：$e');
    }

    onProgress?.call(AutoUpdateStep.launching, 0, 0);
    try {
      await _launch(path);
    } catch (e) {
      return AutoUpdateResult(
        AutoUpdateStep.failed,
        '已下载安装包但启动安装程序失败：$e\n'
        '可手动运行：$path',
        installerPath: path,
      );
    }

    return AutoUpdateResult(
      AutoUpdateStep.done,
      'v${info.version} 已下载并启动安装程序。'
      '如弹出系统授权请允许；安装完成后重新打开软件即可。',
      installerPath: path,
    );
  }

  static void _discard(String path) {
    // 目标文件之外，还要清掉 NetFile 的续传临时文件：
    // 单线程是 `$path.part`，分块是 `$path.part$i`。
    // 旧实现只删目标文件，失败/取消后 `.part` 会一直占着磁盘空间，
    // 下次重试还会拿旧 `.part` 接着续（源已换、内容可能不同）。
    final candidates = <String>[path, '$path.part'];
    for (var i = 0; i < 64; i++) {
      candidates.add('$path.part$i');
    }
    for (final p in candidates) {
      try {
        final f = File(p);
        if (f.existsSync()) f.deleteSync();
      } catch (_) {
        // 清理失败不影响主流程的错误提示。
      }
    }
  }

  /// 错误信息里只显示源的域名：完整 URL 太长，全都糊在提示里反而看不清。
  static String _shortSource(String u) {
    final uri = Uri.tryParse(u);
    return uri == null || uri.host.isEmpty ? u : uri.host;
  }
}
