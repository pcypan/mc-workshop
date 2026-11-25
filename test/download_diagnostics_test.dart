import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/download_diagnostics.dart';

void main() {
  group('下载失败原因归类', () {
    test('404 / 不存在 → notFound 且不建议重试', () {
      final f = classifyDownloadError(Exception('HTTP 404'));
      expect(f.kind, DownloadFailureKind.notFound);
      expect(f.reason, contains('404'));
      expect(f.worthRetry, isFalse);
      final f2 = classifyDownloadError(Exception('远端返回了空文件名'));
      expect(f2.kind, DownloadFailureKind.notFound);
    });

    test('校验失败 / 大小不符 → checksum 值得重试', () {
      for (final raw in [
        '校验失败：SHA1 不匹配',
        '大小不符（100 != 200）',
        '所有源均失败：xxx（校验失败：hash）',
        '合并后大小不符（1 != 2）',
      ]) {
        final f = classifyDownloadError(Exception(raw));
        expect(f.kind, DownloadFailureKind.checksum, reason: raw);
        expect(f.worthRetry, isTrue);
        expect(f.reason, contains('校验'));
      }
    });

    test('超时 → timeout', () {
      final f = classifyDownloadError(Exception('TimeoutException after 60s'));
      expect(f.kind, DownloadFailureKind.timeout);
      expect(f.worthRetry, isTrue);
    });

    test('限流 403/429 → quota', () {
      expect(classifyDownloadError(Exception('HTTP 429')).kind,
          DownloadFailureKind.quota);
      expect(classifyDownloadError(Exception('HTTP 403 forbidden')).kind,
          DownloadFailureKind.quota);
    });

    test('断网 / 连接拒绝 → network', () {
      expect(classifyDownloadError(Exception('SocketException: failed host lookup')).kind,
          DownloadFailureKind.network);
      expect(classifyDownloadError(Exception('Connection refused')).kind,
          DownloadFailureKind.network);
    });

    test('无可用源 → noSource', () {
      final f = classifyDownloadError(Exception('没有可用下载源：C:\\x.jar'));
      expect(f.kind, DownloadFailureKind.noSource);
      expect(f.worthRetry, isTrue);
    });

    test('取消 → cancelled 且不建议重试、raw 为空', () {
      final f = classifyDownloadError('NetCancelled');
      expect(f.kind, DownloadFailureKind.cancelled);
      expect(f.worthRetry, isFalse);
      expect(f.raw, '');
      expect(oneLineFailure(f), contains('取消'));
    });

    test('未知错误 → other 且保留原文', () {
      final f = classifyDownloadError(Exception('SomeWeirdError xyz'));
      expect(f.kind, DownloadFailureKind.other);
      expect(f.raw, contains('SomeWeirdError'));
      expect(f.worthRetry, isTrue);
    });

    test('每条都有中文原因和建议', () {
      for (final raw in [
        'HTTP 404',
        '校验失败：x',
        'timeout',
        'SocketException',
        'weird',
      ]) {
        final f = classifyDownloadError(Exception(raw));
        expect(f.reason, isNotEmpty);
        expect(f.suggestion, isNotEmpty);
      }
    });
  });
}
