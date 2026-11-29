// Java 优先级排序 + 版本范围配置（PCL 2.13 对齐）。
import 'dart:io';

import 'package:mc_localizer_flutter/launcher/java_runtime.dart';
import 'package:mc_localizer_flutter/launcher/launcher_store.dart';
import 'package:test/test.dart';

JavaInfo j(String path, int major, {String version = '', String arch = 'x86_64'}) =>
    JavaInfo(
      path: path,
      version: version.isEmpty ? '$major.0.1' : version,
      major: major,
      arch: arch,
      vendor: '',
      home: path,
      source: 'test',
    );

void main() {
  group('Java 版本范围解析', () {
    test('单值 / 区间 / 比较符 / Maven 区间', () {
      expect(parseJavaVersionRange('21').matches(21), isTrue);
      expect(parseJavaVersionRange('21').matches(17), isFalse);

      final r = parseJavaVersionRange('17-21');
      expect(r.matches(17), isTrue);
      expect(r.matches(21), isTrue);
      expect(r.matches(8), isFalse);
      expect(r.matches(25), isFalse);

      expect(parseJavaVersionRange('>=17').matches(21), isTrue);
      expect(parseJavaVersionRange('>=17').matches(11), isFalse);
      expect(parseJavaVersionRange('<=17').matches(11), isTrue);
      expect(parseJavaVersionRange('<=17').matches(21), isFalse);

      final m = parseJavaVersionRange('[17,21]');
      expect(m.matches(17), isTrue);
      expect(m.matches(21), isTrue);
      expect(m.matches(16), isFalse);
    });

    test('空串 / 非法输入 = 不限', () {
      expect(parseJavaVersionRange('').isEmpty, isTrue);
      expect(parseJavaVersionRange('abc').isEmpty, isTrue);
    });
  });

  group('pickJava 优先级与范围', () {
    final all = [
      j('C:/java8/bin/java.exe', 8),
      j('C:/java17/bin/java.exe', 17),
      j('C:/java21/bin/java.exe', 21),
    ];

    test('无优先级时精确 major 优先', () {
      expect(pickJava(all, 17)!.major, 17);
    });

    test('优先级列表覆盖默认选择：即使有精确项也按用户顺序', () {
      final picked = pickJava(
        all,
        17,
        priorityPaths: ['C:/java21/bin/java.exe', 'C:/java8/bin/java.exe'],
      );
      // java8 不满足 17，跳过；java21 满足，选中。
      expect(picked!.major, 21);
    });

    test('优先级中不兼容的路径被跳过', () {
      final picked = pickJava(
        all,
        21,
        priorityPaths: ['C:/java8/bin/java.exe'],
      );
      expect(picked!.major, 21); // 回退到默认策略
    });

    test('版本范围收窄候选', () {
      final picked = pickJava(
        all,
        8,
        range: parseJavaVersionRange('17-21'),
      );
      // required=8 但范围限定 17-21，范围内最小可用 17。
      expect(picked!.major, 17);
    });

    test('范围内无候选时回退原池，不让游戏无法启动', () {
      final picked = pickJava(
        all,
        8,
        range: parseJavaVersionRange('25'),
      );
      expect(picked!.major, 8); // 回退到满足 required 的
    });

    test('优先级 + 范围同时生效', () {
      final picked = pickJava(
        all,
        17,
        priorityPaths: ['C:/java21/bin/java.exe'],
        range: parseJavaVersionRange('>=17'),
      );
      expect(picked!.major, 21);
    });
  });

  group('配置持久化', () {
    test('Java 优先级与单版本范围随 launcher.json 往返', () {
      final tmp = Directory.systemTemp.createTempSync('java_range_store');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final s = LauncherStore.load(tmp.path);
      s.javaPriority = ['C:/java21/bin/java.exe', 'C:/java17/bin/java.exe'];
      s.overrideFor('v1').javaVersionRange = '17-21';
      s.save();

      final back = LauncherStore.load(tmp.path);
      expect(back.javaPriority, [
        'C:/java21/bin/java.exe',
        'C:/java17/bin/java.exe',
      ]);
      expect(back.peekOverride('v1')!.javaVersionRange, '17-21');
    });
  });
}
