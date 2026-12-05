import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/downloader.dart';
import 'package:mc_localizer_flutter/launcher/java_runtime.dart';

/// 构造一个假的本机运行时（不落盘，只用于选择逻辑）。
JavaInfo _j(int major) => JavaInfo(
  path: 'C:/fake/java$major/bin/java.exe',
  version: '$major.0.5',
  major: major,
  arch: 'x86_64',
  vendor: 'Test',
  home: 'C:/fake/java$major',
  source: '测试',
);

Future<List<JavaInfo>> _found(List<JavaInfo> list) async => list;

void main() {
  group('resolveInstallerJava', () {
    test('用户指定的 java 存在时直接用，不再探测', () async {
      final dir = Directory.systemTemp.createTempSync('java_pick');
      addTearDown(() => dir.deleteSync(recursive: true));
      final exe = File('${dir.path}${Platform.pathSeparator}java.exe')
        ..writeAsBytesSync(const [0]);

      var probed = false;
      final r = await resolveInstallerJava(
        '',
        '1.20.1',
        exe.path,
        probe: () async {
          probed = true;
          return const <JavaInfo>[];
        },
      );

      expect(r.ok, isTrue);
      expect(r.path, exe.path);
      expect(r.need, 17);
      expect(probed, isFalse, reason: '已有可用路径时不应再扫盘');
    });

    test('javaPath 为空（用户没在设置里指定）时自动探测本机 Java', () async {
      // 这正是「游戏能启动、装包却报缺 Java」的现场：store.javaPath 为空，
      // 但本机装了 Java 17。
      final r = await resolveInstallerJava(
        'D:/MC',
        '1.20.1',
        '',
        probe: () => _found([_j(17), _j(8)]),
      );

      expect(r.ok, isTrue);
      expect(r.path, _j(17).path);
      expect(r.need, 17);
    });

    test('指定的路径已被删除（换机/删了 JDK）时回退探测', () async {
      final r = await resolveInstallerJava(
        '',
        '1.20.1',
        'C:/gone/bin/java.exe',
        probe: () => _found([_j(17)]),
      );

      expect(r.ok, isTrue);
      expect(r.path, _j(17).path);
    });

    test('没有精确版本时，新版本 MC 允许用更高的 JDK', () async {
      final r = await resolveInstallerJava(
        '',
        '1.20.1',
        '',
        probe: () => _found([_j(21), _j(8)]),
      );

      expect(r.ok, isTrue);
      expect(r.path, _j(21).path);
    });

    test('没有精确版本时取最小的更高版本', () async {
      final r = await resolveInstallerJava(
        '',
        '1.20.1',
        '',
        probe: () => _found([_j(24), _j(21), _j(8)]),
      );

      expect(r.need, 17);
      expect(r.path, _j(21).path, reason: '21 能跑 17 的 installer，24 没必要');
    });

    test('精确版本存在时优先精确匹配', () async {
      final r = await resolveInstallerJava(
        '',
        '1.20.5',
        '',
        probe: () => _found([_j(24), _j(21)]),
      );

      expect(r.need, 21);
      expect(r.path, _j(21).path);
    });

    test('老版本 MC 只有 Java 8 时正常选中', () async {
      final r = await resolveInstallerJava(
        '',
        '1.16.5',
        '',
        probe: () => _found([_j(17), _j(8)]),
      );

      expect(r.need, 8);
      expect(r.path, _j(8).path);
    });

    test('老版本 MC 没有 Java 8 时退而取最小的大版本', () async {
      final r = await resolveInstallerJava(
        '',
        '1.16.5',
        '',
        probe: () => _found([_j(21), _j(17)]),
      );

      expect(r.ok, isTrue);
      expect(r.path, _j(17).path);
    });

    test('只有比需求更老的 JDK 时明确失败，并带上需要的版本', () async {
      final r = await resolveInstallerJava(
        '',
        '1.20.1',
        '',
        probe: () => _found([_j(8)]),
      );

      expect(r.ok, isFalse);
      expect(r.need, 17);
      expect(r.found, contains('Java 8.0.5'));
    });

    test('本机没有任何 Java 时失败且 found 为空', () async {
      final r = await resolveInstallerJava(
        '',
        '1.20.1',
        '',
        probe: () => _found(const []),
      );

      expect(r.ok, isFalse);
      expect(r.found, isEmpty);
    });

    test('探测本身抛异常时不崩，按「没有」处理', () async {
      final r = await resolveInstallerJava(
        '',
        '1.20.1',
        '',
        probe: () async => throw StateError('scan failed'),
      );

      expect(r.ok, isFalse);
      expect(r.need, 17);
    });
  });
}
