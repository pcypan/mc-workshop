import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/game_root_discovery.dart';

void main() {
  group('rootsFromHistory', () {
    test('从 <root>|<version> 键还原并去重', () {
      final roots = GameRootDiscovery.rootsFromHistory([
        'd:/pcl2/蛊真人/.minecraft|1.20.1',
        'd:/pcl2/蛊真人/.minecraft|1.21.1',
        'e:/mc/.minecraft|26.3',
      ]);
      expect(roots, hasLength(2));
      expect(
        roots.map((r) => r.toLowerCase()),
        containsAll(['d:/pcl2/蛊真人/.minecraft', 'e:/mc/.minecraft']),
      );
    });

    test('忽略非 .minecraft 结尾、空键与无分隔符的键', () {
      final roots = GameRootDiscovery.rootsFromHistory([
        'd:/install/installed|1.20.1',
        '|1.20.1',
        'd:/x/.minecraft',
        '',
      ]);
      expect(roots, isEmpty);
    });

    test('输出顺序固定（按小写字母序），便于日志与缓存复现', () {
      final roots = GameRootDiscovery.rootsFromHistory([
        'e:/b/.minecraft|1.20.1',
        'c:/a/.minecraft|1.20.1',
      ]);
      expect(roots.first.toLowerCase(), 'c:/a/.minecraft');
      expect(roots.last.toLowerCase(), 'e:/b/.minecraft');
    });
  });

  group('discover 缓存', () {
    late Directory tmp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('grd_test_');
    });

    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    /// 造一个看起来像游戏根的目录：versions/ + libraries/。
    String fakeRoot(String name) {
      final p = '${tmp.path}${Platform.pathSeparator}$name';
      Directory('$p${Platform.pathSeparator}versions').createSync(recursive: true);
      Directory('$p${Platform.pathSeparator}libraries').createSync(recursive: true);
      return p;
    }

    test('缓存命中时直接返回，不触发扫盘', () async {
      final root = fakeRoot('mcg');
      final cache = File(
        '${tmp.path}${Platform.pathSeparator}'
        '${GameRootDiscovery.cacheFileName}',
      );
      cache.writeAsStringSync(
        jsonEncode({
          'at': DateTime.now().millisecondsSinceEpoch,
          'roots': [root],
        }),
      );
      final got = await GameRootDiscovery.discover(dataDir: tmp.path);
      expect(got, [root]);
    });
  });
}
