/// 实机验证：用真实网络安装一个 Modrinth 整合包，并在安装过程中
/// 两次通过统一会话暂停门暂停 / 继续，确认暂停期间下载不再推进且最终安装成功。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/download_manager.dart';
import 'package:mc_localizer_flutter/launcher/download_registry.dart';
import 'package:mc_localizer_flutter/launcher/downloader.dart';
import 'package:mc_localizer_flutter/launcher/selfcontained_modpack.dart';

int _sumBytes(DownloadSession s) {
  var total = 0;
  for (final i in s.items) {
    total += i.bytesDone;
  }
  return total;
}

void main() {
  test(
    '实机安装 Universalized Optimized 1.21.1（Quilt），过程中暂停/继续两次',
    () async {
      const root = r'D:\Probe_pause_real';
      const archive = '$root\\SimplyOptimized-1.21.1-Quilt.mrpack';
      const outDir = '$root\\installed';
      if (Directory(outDir).existsSync()) {
        Directory(outDir).deleteSync(recursive: true);
      }
      Directory(outDir).createSync(recursive: true);
      expect(File(archive).existsSync(), isTrue, reason: '测试压缩包不存在');

      final registry = DownloadRegistry.testing();
      final manager = DownloadManager(registry: registry);
      final tracker = manager.startStaged(
        '实机安装 · Universalized Optimized',
        stages: const ['游戏本体', '加载器', '整合包文件', '完成'],
      );

      final sw = Stopwatch()..start();
      final events = <String>[];
      var lastStage = '';
      var lastStageLogMs = -10000;
      final pausedObservations = <int>[];

      void log(String msg) {
        final t = (sw.elapsedMilliseconds / 1000).toStringAsFixed(1);
        // ignore: avoid_print
        print('[$t s] $msg');
      }

      late Future<SelfContainedResult> installFuture;
      var done = false;
      final driverDone = Completer<void>();

      Future<void> pauseDriver() async {
        try {
          var pauses = 0;
          var nextThreshold = 1024 * 1024; // 1 MB
          while (!done && pauses < 2) {
            await Future<void>.delayed(const Duration(milliseconds: 200));
            if (done) break;
            final total = _sumBytes(tracker.session);
            if (total < nextThreshold) continue;
            if (!manager.sessionPausable(tracker.session)) continue;

            log('触发暂停 #${pauses + 1}：当前会话进度 $total 字节');
            expect(manager.isSessionPaused(tracker.session), isFalse);
            manager.toggleSessionPause(tracker.session);
            expect(manager.isSessionPaused(tracker.session), isTrue,
                reason: '点击暂停后会话应进入暂停态');

            // 等当前在途小块落盘后采样，确认暂停期间不再推进。
            await Future<void>.delayed(const Duration(milliseconds: 800));
            final before = _sumBytes(tracker.session);
            await Future<void>.delayed(const Duration(milliseconds: 1500));
            final after = _sumBytes(tracker.session);
            final growth = after - before;
            pausedObservations.add(growth);
            log('暂停态静止检查：1.5s 内进度增长 $growth 字节');
            expect(growth, lessThan(512 * 1024),
                reason: '暂停期间不应继续大量下载（增长 $growth 字节）');
            expect(manager.isSessionPaused(tracker.session), isTrue);

            manager.toggleSessionPause(tracker.session);
            expect(manager.isSessionPaused(tracker.session), isFalse);
            log('已继续 #${pauses + 1}');
            pauses++;
            nextThreshold = _sumBytes(tracker.session) + 1024 * 1024;
          }
        } catch (e, st) {
          if (!driverDone.isCompleted) driverDone.completeError(e, st);
          return;
        }
        if (!driverDone.isCompleted) driverDone.complete();
      }

      installFuture = installSelfContainedModpack(
        archive,
        outDir,
        searchRoots: const [],
        source: const DownloadSource(useMirror: true),
        dataDir: '$root\\data',
        cancel: () => tracker.cancelled,
        gate: tracker.gate.gate,
        onStage: (stage, doneCount, total, msg) {
          tracker.report(
            DownloadTaskProgress(stage, doneCount, total, msg),
          );
          if (stage != lastStage &&
              sw.elapsedMilliseconds - lastStageLogMs > 5000) {
            lastStage = stage;
            lastStageLogMs = sw.elapsedMilliseconds;
            if (!events.contains(stage)) events.add(stage);
            log('阶段：$stage（$msg ${doneCount}/${total}）');
          }
        },
      );

      final driver = pauseDriver();
      try {
        final result = await installFuture;
        done = true;
        await driver;
        await driverDone.future;
        tracker.finish();
        log('安装完成：${result.name}，${result.fileCount} 个文件 → '
            '${result.targetDir}');

        expect(result.fileCount, greaterThan(0));
        final target = result.targetDir;
        expect(File('$target\\.mcworkshop-pack.json').existsSync(), isTrue);
        final mcVer = Directory('$target\\versions').listSync().whereType<Directory>();
        expect(
          mcVer.any((d) => File('${d.path}\\${_base(d.path)}.json').existsSync()),
          isTrue,
          reason: '安装完成后 versions 下应有版本 json',
        );
        final mods = Directory('$target\\mods')
            .listSync()
            .whereType<File>()
            .where((f) => f.path.toLowerCase().endsWith('.jar'))
            .toList();
        log('校验：mods 下共 ${mods.length} 个 jar，versions: '
            '${mcVer.map((d) => _base(d.path)).join(', ')}');
        expect(mods.length, 17, reason: '整合包清单共 17 个 Mod，应全部安装');
        expect(pausedObservations.length, 2, reason: '应完成两次暂停/继续验证');
        log('全部校验通过，暂停期间增长字节：$pausedObservations');
      } finally {
        done = true;
        if (!sw.isRunning) {
          // ignore
        }
        if (!driverDone.isCompleted) {
          // 安装异常时避免 driver 悬挂。
          await driver.catchError((_) {});
        }
        sw.stop();
      }
    },
    timeout: const Timeout(Duration(minutes: 20)),
  );
}

String _base(String path) => path.split(Platform.pathSeparator).last;