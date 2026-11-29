/// 下载管理页的纯逻辑单测：进度、速度、剩余、暂停/取消、单条重试。
library;

import 'package:mc_localizer_flutter/launcher/download_manager.dart';
import 'package:mc_localizer_flutter/launcher/download_registry.dart';
import 'package:test/test.dart';

void main() {
  group('下载会话统计', () {
    test('按文件与字节计算进度、剩余与速度', () {
      final registry = DownloadRegistry.testing();
      final a = DownloadItem(id: 'a', label: 'a.jar', expectedBytes: 100);
      final b = DownloadItem(id: 'b', label: 'b.jar', expectedBytes: 100);
      final s = registry.start('补全测试', items: [a, b]);

      expect(s.remainingFiles, 2);
      expect(s.ratio, 0.0);

      final t0 = DateTime(2026, 11, 27, 22, 0, 0);
      registry.progress(s, a, 10, 100, now: t0);
      registry.progress(s, a, 40, 100,
          now: t0.add(const Duration(milliseconds: 500)));
      expect(s.bytesDone, 40);
      expect(s.bytesTotal, 100);
      expect(s.ratio, 0.4);
      expect(s.speedBps, greaterThan(0));

      registry.markDone(s, a);
      registry.progress(s, b, 100, 100);
      registry.markDone(s, b);
      expect(s.doneFiles, 2);
      expect(s.remainingFiles, 0);
      expect(s.status, DownloadSessionStatus.done);
    });

    test('无字节数据时按文件数计算，速度为 0 时 ETA 为 null', () {
      final registry = DownloadRegistry.testing();
      final a = DownloadItem(id: 'a', label: 'a');
      final b = DownloadItem(id: 'b', label: 'b');
      final s = registry.start('未知大小', items: [a, b]);
      expect(s.ratio, 0.0);
      expect(s.etaSeconds, isNull);
      registry.markDone(s, a);
      expect(s.ratio, 0.5);
    });

    test('取消会话：未完成的项标记为 cancelled', () {
      final registry = DownloadRegistry.testing();
      final a = DownloadItem(id: 'a', label: 'a');
      final b = DownloadItem(id: 'b', label: 'b');
      final s = registry.start('取消测试', items: [a, b]);
      registry.markDone(s, a);
      registry.cancelSession(s);
      expect(s.status, DownloadSessionStatus.cancelled);
      expect(a.status, DownloadItemStatus.done);
      expect(b.status, DownloadItemStatus.cancelled);
    });

    test('失败项可通过注入的 retry 回调重开', () async {
      final registry = DownloadRegistry.testing();
      var retried = 0;
      final a = DownloadItem(id: 'a', label: 'a');
      late final DownloadSession s;
      s = registry.start(
        '重试测试',
        items: [a],
        retryItem: (id) async {
          retried++;
          registry.markDone(s, a);
        },
      );
      registry.markFailed(s, a, '网络失败');
      expect(s.status, DownloadSessionStatus.failed);
      await registry.retryItem(s, a);
      expect(retried, 1);
      expect(s.status, DownloadSessionStatus.done);
    });
  });

  group('暂停门', () {
    test('pause 阻塞 gate，resume 放行，cancel 解除等待', () async {
      final g = DownloadGate();
      var passed = false;
      g.pause();
      final future = g.gate().then((_) => passed = true);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(passed, isFalse);
      g.resume();
      await future;
      expect(passed, isTrue);

      g.pause();
      final f2 = g.gate();
      g.cancel();
      await f2;
      expect(g.isCancelled, isTrue);
    });
  });

  group('下载项标签', () {
    test('lastPathPart 兼容 Windows 与 POSIX 路径', () {
      expect(lastPathPart('C:\\mc\\libraries\\foo.jar'), 'foo.jar');
      expect(lastPathPart('/home/mc/libraries/foo.jar'), 'foo.jar');
      expect(lastPathPart(''), '');
    });
  });
}
