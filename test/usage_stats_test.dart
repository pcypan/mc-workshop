import 'dart:io';
import 'dart:math';

import 'package:mc_localizer_flutter/core/stats/usage_stats.dart';
import 'package:test/test.dart';

void main() {
  group('匿名设备 ID', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('usage_stats_test'));
    tearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    test('首次生成 UUID v4 格式并落盘', () {
      final id = getOrCreateDeviceId(tmp.path, random: Random(12345));
      expect(_uuidLike(id), isTrue, reason: '应为 UUID v4: $id');
      final saved =
          File('${tmp.path}${Platform.pathSeparator}$kDeviceIdFileName')
              .readAsStringSync();
      expect(saved, id);
    });

    test('已有 ID 直接复用，不重新生成', () {
      final first = getOrCreateDeviceId(tmp.path, random: Random(1));
      final second = getOrCreateDeviceId(tmp.path, random: Random(999));
      expect(second, first);
    });

    test('损坏的 ID 会被重建', () {
      File('${tmp.path}${Platform.pathSeparator}$kDeviceIdFileName')
          .writeAsStringSync('bad-id!!');
      final id = getOrCreateDeviceId(tmp.path, random: Random(7));
      expect(_uuidLike(id), isTrue);
    });

    test('目录不存在时自动创建', () {
      final nested =
          '${tmp.path}${Platform.pathSeparator}a${Platform.pathSeparator}b';
      final id = getOrCreateDeviceId(nested, random: Random(3));
      expect(_uuidLike(id), isTrue);
      expect(
        File('$nested${Platform.pathSeparator}$kDeviceIdFileName').existsSync(),
        isTrue,
      );
    });
  });

  group('联网上报/查询', () {
    test('reportDevice 请求正确的 URL 并解析 count', () async {
      Uri? captured;
      final n = await reportDevice(
        'abcdefgh-1234-4abc-8def-0123456789ab',
        fetch: (uri, _) async {
          captured = uri;
          return '{"count": 42, "new": true}';
        },
      );
      expect(n, 42);
      expect(captured!.path, '/hit');
      expect(captured!.queryContains('id=abcdefgh-1234'), isTrue);
      expect(captured!.queryContains(kUsageStatsShareCode), isTrue);
    });

    test('fetchUsageCount 解析 count', () async {
      Uri? captured;
      final n = await fetchUsageCount(
        fetch: (uri, _) async {
          captured = uri;
          return '{"count": 17}';
        },
      );
      expect(n, 17);
      expect(captured!.path, '/count');
    });

    test('非 JSON 返回抛异常', () async {
      expect(
        () => fetchUsageCount(fetch: (_, _) async => 'not json'),
        throwsA(isA<Exception>()),
      );
    });
  });
}

bool _uuidLike(String s) => RegExp(
      r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[0-9a-f]{4}-[0-9a-f]{12}$',
    ).hasMatch(s);

extension _UriX on Uri {
  bool queryContains(String frag) => query.contains(frag);
}
