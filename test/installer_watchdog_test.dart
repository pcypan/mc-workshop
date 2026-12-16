import 'dart:io';

import 'package:mc_localizer_flutter/launcher/downloader.dart';
import 'package:test/test.dart';

/// Forge/NeoForge 安装器进程看门狗：长时间无输出要终止并给出可读原因，
/// 正常退出/取消路径不受影响。
void main() {
  final isWin = Platform.isWindows;
  final exe = isWin ? 'powershell' : 'sh';
  List<String> script(String body) =>
      isWin ? ['-NoProfile', '-Command', body] : ['-c', body];
  final cwd = Directory.systemTemp.createTempSync('watchdog_').path;

  setUpAll(() {
    if (!Directory(cwd).existsSync()) Directory(cwd).createSync(recursive: true);
  });

  test('无输出超过 idleTimeout 会被看门狗终止', () async {
    final sw = Stopwatch()..start();
    final r = await runInstallerProcess(
      exe,
      script(isWin
          ? 'Write-Output started; Start-Sleep -Seconds 30'
          : 'echo started; sleep 30'),
      workingDirectory: cwd,
      idleTimeout: const Duration(seconds: 3),
    );
    expect(r.idleTimedOut, isTrue);
    expect(r.exitCode, -1);
    expect(r.log, contains('started'));
    expect(sw.elapsed, lessThan(const Duration(seconds: 15)));
  }, timeout: const Timeout(Duration(seconds: 25)));

  test('正常结束不被误杀', () async {
    final r = await runInstallerProcess(
      exe,
      script('Write-Output ok'),
      workingDirectory: cwd,
      idleTimeout: const Duration(seconds: 10),
    );
    expect(r.idleTimedOut, isFalse);
    expect(r.cancelled, isFalse);
    expect(r.exitCode, 0);
    expect(r.log, contains('ok'));
  }, timeout: const Timeout(Duration(seconds: 20)));

  test('cancel 为 true 时终止安装器', () async {
    final sw = Stopwatch()..start();
    final r = await runInstallerProcess(
      exe,
      script(isWin
          ? 'Write-Output started; Start-Sleep -Seconds 30'
          : 'echo started; sleep 30'),
      workingDirectory: cwd,
      idleTimeout: const Duration(seconds: 20),
      cancel: () => sw.elapsed > const Duration(milliseconds: 1500),
    );
    expect(r.cancelled, isTrue);
    expect(r.idleTimedOut, isFalse);
    expect(r.exitCode, -1);
    expect(sw.elapsed, lessThan(const Duration(seconds: 15)));
  }, timeout: const Timeout(Duration(seconds: 25)));

  test('watchdog 文案说明已保留依赖、可直接重试', () {
    final msg = installerStalledMessage(const Duration(minutes: 3));
    expect(msg, contains('3 分钟'));
    expect(msg, contains('重试'));
  });

  test('连续多次取消/超时不会因重复收尾抛异常', () async {
    // 回归：stdout/stderr 流可能「先 onError 再 onDone」，旧实现直接
    // complete 会二次完成抛 StateError；此外 5 秒兜底定时器未撤销。
    // 这里连续跑三轮，任何未捕获异常都会让测试失败。
    for (var i = 0; i < 3; i++) {
      final sw = Stopwatch()..start();
      final r = await runInstallerProcess(
        exe,
        script(isWin
            ? 'Write-Output started; Start-Sleep -Seconds 30'
            : 'echo started; sleep 30'),
        workingDirectory: cwd,
        idleTimeout: const Duration(seconds: 20),
        cancel: () => sw.elapsed > const Duration(milliseconds: 800),
      );
      expect(r.cancelled, isTrue);
      expect(r.exitCode, -1);
    }
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('进程立即正常退出后不再等 5 秒兜底（定时器已撤销）', () async {
    final sw = Stopwatch()..start();
    final r = await runInstallerProcess(
      exe,
      script('Write-Output done'),
      workingDirectory: cwd,
      idleTimeout: const Duration(seconds: 10),
    );
    expect(r.exitCode, 0);
    // 正常退出路径不应被 5 秒兜底定时器拖住。
    expect(sw.elapsed, lessThan(const Duration(seconds: 4)));
  }, timeout: const Timeout(Duration(seconds: 20)));
}