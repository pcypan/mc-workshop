/// 自动更新执行器：下载安装包 → 校验官方 SHA256 → 启动安装程序。
///
/// 只做「下载并交给安装程序」这一步，不负责替换正在运行的自身文件——
/// Inno Setup 安装程序带 /CLOSEAPPLICATIONS 自行关闭旧实例，完成后用户重开即可。
///
/// 三个外部动作都可注入，便于单测覆盖失败分支而不真的联网或装软件。
library;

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

  const AutoUpdateResult(
    this.step,
    this.message, {
    this.installerPath,
  });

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

typedef HashVerifier = Future<Sha256CheckResult> Function(
  String path,
  String expected,
);

typedef InstallerLauncher = Future<void> Function(String path);

class AutoUpdater {
  /// Inno Setup 的静默参数：不弹安装向导、装完不重启、关闭正在运行的旧实例。
  static const String silentArgs = '/VERYSILENT /NORESTART /CLOSEAPPLICATIONS';

  final InstallerDownloader _download;
  final HashVerifier _verify;
  final InstallerLauncher _launch;

  const AutoUpdater({
    InstallerDownloader? download,
    HashVerifier? verify,
    InstallerLauncher? launch,
  })  : _download = download ?? _defaultDownload,
        _verify = verify ?? verifyInstallerSha256,
        _launch = launch ?? _launchInstaller;

  static Future<int> _defaultDownload(
    String url,
    String outPath, {
    void Function(int downloaded, int total)? progressCb,
    String? guardRoot,
  }) async {
    if (guardRoot != null) assertWithinDir(guardRoot, outPath);
    // 单源封装：低速/停滞时 NetFile 抛错，由 run() 的 URL 轮换接管下一个源。
    // 复用已下载内容的前提是 SHA256 校验通过，下载层只拒绝空文件。
    final netFile = NetFile(
      [url],
      outPath,
      checker: const FileChecker(minSize: 1),
    );
    await netFile.download(
      onProgress: (NetProgress p) {
        // NetFile 完成阶段会报 (1,1) 的阶段进度，不能覆盖字节进度。
        if (p.stage == '下载') progressCb?.call(p.done, p.total);
      },
    );
    return File(outPath).lengthSync();
  }

  /// 通过 ShellExecute 启动安装程序，使其能弹出 UAC 提升到管理员权限。
  /// 直接 Process.start(exe) 在 Windows 上遇到 manifest 请求提权时会报 740。
  static Future<void> _launchInstaller(String path) async {
    final quoted = path.replaceAll("'", "''");
    final script = "Start-Process -FilePath '$quoted' "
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
      return AutoUpdateResult(
        AutoUpdateStep.failed,
        '创建更新目录失败：$e',
      );
    }
    final path = '$saveDir${Platform.pathSeparator}'
        'MCWorkshop_Setup_v$version.exe';

    onProgress?.call(AutoUpdateStep.preparing, 0, 0);
    final errors = <String>[];
    var downloadedOk = false;
    for (final url in urls) {
      try {
        await _download(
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
      return AutoUpdateResult(
        AutoUpdateStep.failed,
        '安装包校验出错：$e',
      );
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
    try {
      final f = File(path);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {
      // 清理失败不影响主流程的错误提示。
    }
  }
}
