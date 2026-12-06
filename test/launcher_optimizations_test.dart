/// 启动器优化项的单测：启动器标识、崩溃证据、natives 回收、内存推荐、
/// 联机模组清单比对（含「汉化 vs 未汉化」的核心结论）。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/crash_analyzer.dart';
import 'package:mc_localizer_flutter/launcher/game_dir_audit.dart';
import 'package:mc_localizer_flutter/launcher/game_process.dart';
import 'package:mc_localizer_flutter/launcher/launch_plan.dart';
import 'package:mc_localizer_flutter/launcher/memory_recommend.dart';
import 'package:mc_localizer_flutter/launcher/multiplayer.dart';

void main() {
  group('启动器标识', () {
    late Directory root;

    setUp(() {
      root = Directory.systemTemp.createTempSync('mc_launcher_id_');
    });
    tearDown(() {
      try {
        root.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('launcher_version 用传入的真实版本，不再是写死的 1.0.0', () {
      final mc = Directory('${root.path}${Platform.pathSeparator}.minecraft')
        ..createSync(recursive: true);
      final vdir = Directory(
        '${mc.path}${Platform.pathSeparator}versions'
        '${Platform.pathSeparator}1.20.1',
      )..createSync(recursive: true);
      File('${vdir.path}${Platform.pathSeparator}1.20.1.json')
          .writeAsStringSync('{"id":"1.20.1","type":"release"}');

      final plan = buildLaunchPlan(
        LaunchSettings(
          minecraftDir: mc.path,
          versionId: '1.20.1',
          javaPath: 'java.exe',
          launcherVersion: '1.7.6',
        ),
        checkFiles: false,
      );
      final joined = plan.jvmArgs.join(' ');
      expect(joined, contains('-Dminecraft.launcher.version=1.7.6'));
      expect(joined, contains('-Dminecraft.launcher.brand=$kLauncherBrand'));
      expect(joined, isNot(contains('1.0.0')));
    });

    test('未传版本时退回兜底值，不会出现空串', () {
      final mc = Directory('${root.path}${Platform.pathSeparator}.minecraft')
        ..createSync(recursive: true);
      final vdir = Directory(
        '${mc.path}${Platform.pathSeparator}versions'
        '${Platform.pathSeparator}1.20.1',
      )..createSync(recursive: true);
      File('${vdir.path}${Platform.pathSeparator}1.20.1.json')
          .writeAsStringSync('{"id":"1.20.1","type":"release"}');

      final plan = buildLaunchPlan(
        LaunchSettings(
          minecraftDir: mc.path,
          versionId: '1.20.1',
          javaPath: 'java.exe',
        ),
        checkFiles: false,
      );
      expect(
        plan.jvmArgs.join(' '),
        contains('-Dminecraft.launcher.version=$kLauncherVersionFallback'),
      );
    });
  });

  group('natives 回收', () {
    late Directory root;
    setUp(() {
      root = Directory.systemTemp.createTempSync('mc_natives_');
    });
    tearDown(() {
      try {
        root.deleteSync(recursive: true);
      } catch (_) {}
    });

    Directory mk(String name) =>
        Directory('${root.path}${Platform.pathSeparator}$name')
          ..createSync(recursive: true);

    test('保留当前会话，删掉其它过期目录', () {
      mk('natives');
      mk('natives_old');
      mk('natives_cur');
      // minAge 为 0：刚创建的目录也算「已过期」，确定性地覆盖删除路径。
      final removed = pruneStaleNatives(
        root.path,
        keepTag: 'cur',
        minAge: Duration.zero,
      );
      expect(removed.toSet(), {'natives', 'natives_old'});
      expect(
        Directory('${root.path}${Platform.pathSeparator}natives_cur')
            .existsSync(),
        isTrue,
      );
    });

    test('默认 3 天内写过的目录不删（另一个会话可能正在用）', () {
      mk('natives_other');
      expect(pruneStaleNatives(root.path, keepTag: ''), isEmpty);
    });
  });

  group('崩溃证据', () {
    late Directory root;
    setUp(() {
      root = Directory.systemTemp.createTempSync('mc_crash_ev_');
    });
    tearDown(() {
      try {
        root.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('收集 hs_err 与 crash-reports，交给分析器能命中显卡驱动规则', () {
      File('${root.path}${Platform.pathSeparator}hs_err_pid4242.log')
          .writeAsStringSync(
            '# A fatal error has been detected by the Java Runtime Environment:'
            '\n#\n#  EXCEPTION_ACCESS_VIOLATION (0xc0000005)'
            '\n# Problematic frame:'
            '\n# C  [nvoglv64.dll+0x9d1234]'
            '\n',
          );
      final crashes = Directory(
        '${root.path}${Platform.pathSeparator}crash-reports',
      )..createSync();
      File('${crashes.path}${Platform.pathSeparator}crash-2026-12-03.txt')
          .writeAsStringSync(
            '---- Minecraft Crash Report ----\nDescription: Rendering\n',
          );

      final evidence = readCrashEvidence(root.path);
      expect(evidence, contains('JVM 致命错误日志'));
      expect(evidence, contains('nvoglv64.dll'));
      expect(evidence, contains('游戏崩溃报告'));

      final diag = analyzeCrash(logTail: evidence, exitCode: 1);
      expect(diag.crashed, isTrue);
      expect(diag.causes.map((c) => c.title).join(), contains('显卡驱动'));
    });

    test('没有任何现场文件时返回空串', () {
      expect(readCrashEvidence(root.path), isEmpty);
    });
  });

  group('游戏目录体检', () {
    late Directory root;
    setUp(() {
      root = Directory.systemTemp.createTempSync('mc_audit_');
    });
    tearDown(() {
      try {
        root.deleteSync(recursive: true);
      } catch (_) {}
    });

    String p(List<String> parts) =>
        [root.path, ...parts].join(Platform.pathSeparator);

    test('统计各子目录体积并按大小排序', () {
      File(p(['versions', 'v1', 'v1.jar']))
        ..createSync(recursive: true)
        ..writeAsBytesSync(List.filled(100, 1));
      File(p(['logs', 'latest.log']))
        ..createSync(recursive: true)
        ..writeAsBytesSync(List.filled(20, 1));

      final a = auditGameDir(root.path);
      expect(a.totalFiles, 2);
      expect(a.totalBytes, 120);
      expect(a.usages.first.label, '游戏版本');
    });

    test('列出过期 natives 与历史崩溃报告，崩溃报告保留最新一份', () {
      Directory(p(['versions', 'v1', 'natives_old']))
          .createSync(recursive: true);
      File(p(['versions', 'v1', 'natives_old', 'a.dll']))
          .writeAsBytesSync(List.filled(10, 1));
      for (final n in ['crash-1.txt', 'crash-2.txt']) {
        File(p(['crash-reports', n]))
          ..createSync(recursive: true)
          ..writeAsStringSync('x');
      }
      // now 往后推 5 天：刚建的 natives 目录也算「超过 3 天」。
      final items = findCleanupTargets(
        root.path,
        now: DateTime.now().add(const Duration(days: 5)),
      );
      expect(items.any((i) => i.label.contains('natives_old')), isTrue);
      expect(items.where((i) => i.label.startsWith('crash-reports')).length, 1);
    });

    test('清理后文件消失且返回真实释放量', () {
      final f = File(p(['logs', 'old.log.gz']))
        ..createSync(recursive: true)
        ..writeAsBytesSync(List.filled(50, 1));
      final items = findCleanupTargets(root.path);
      expect(items.length, 1);
      expect(cleanItems(items), 50);
      expect(f.existsSync(), isFalse);
    });

    test('formatBytes 分档', () {
      expect(formatBytes(512), '512 B');
      expect(formatBytes(2048), '2 KB');
      expect(formatBytes(3 * 1024 * 1024), '3.0 MB');
    });
  });

  group('内存推荐', () {
    test('按模组数分档且对齐 512', () {
      expect(recommendMemoryMb(modCount: 0), 2048);
      expect(recommendMemoryMb(modCount: 5), 3072);
      expect(recommendMemoryMb(modCount: 60), 4096);
      expect(recommendMemoryMb(modCount: 200), 8192);
      expect(recommendMemoryMb(modCount: 500), 12288);
      for (final n in [0, 1, 30, 120, 260, 900]) {
        expect(recommendMemoryMb(modCount: n) % 512, 0);
      }
    });

    test('物理内存收上限：给系统留余量', () {
      // 8GB 机器上要 12GB → 收到 ~5.6GB（70% 与 留 2GB 取小）
      final capped = clampToPhysical(12288, 8192);
      expect(capped, lessThanOrEqualTo(6144));
      expect(capped % 512, 0);
      // 未知物理内存时原样返回
      expect(clampToPhysical(4096, 0), 4096);
    });
  });

  group('联机模组清单', () {
    late Directory a;
    late Directory b;

    setUp(() {
      a = Directory.systemTemp.createTempSync('mc_mods_a_');
      b = Directory.systemTemp.createTempSync('mc_mods_b_');
    });
    tearDown(() {
      for (final d in [a, b]) {
        try {
          d.deleteSync(recursive: true);
        } catch (_) {}
      }
    });

    /// 汉化的核心结论：改的是 jar 内部文本，文件名不变 → 指纹必须一致。
    test('同名不同大小（汉化改包）指纹仍然相同', () {
      File('${a.path}${Platform.pathSeparator}create-1.20.1.jar')
          .writeAsBytesSync(List.filled(100, 1));
      File('${b.path}${Platform.pathSeparator}create-1.20.1.jar')
          .writeAsBytesSync(List.filled(900, 2));

      final fa = buildFingerprint(null, a.path);
      final fb = buildFingerprint(null, b.path);
      expect(fa.modCount, 1);
      expect(fa.hash, fb.hash);
    });

    test('少一个模组则指纹不同', () {
      File('${a.path}${Platform.pathSeparator}x.jar').writeAsBytesSync([1]);
      File('${a.path}${Platform.pathSeparator}y.jar').writeAsBytesSync([1]);
      File('${b.path}${Platform.pathSeparator}x.jar').writeAsBytesSync([1]);
      expect(
        buildFingerprint(null, a.path).hash,
        isNot(buildFingerprint(null, b.path).hash),
      );
    });

    test('shareText 带启动器标识', () {
      final fp = buildFingerprint(
        null,
        a.path,
        launcherName: 'MC汉化启动器',
        launcherVersion: '1.7.6',
      );
      expect(fp.shareText, contains('MC汉化启动器 v1.7.6'));
    });

    test('清单解析容忍列表前缀、路径与序号', () {
      final names = parseModList(
        'MC 1.20.1 | forge 47.2.0 | 3 个模组\n'
        '- a.jar\n'
        '* b.jar\n'
        '1. c.jar\n'
        'D:\\mc\\mods\\d.jar\n'
        'README.txt\n',
      );
      expect(names, ['a.jar', 'b.jar', 'c.jar', 'd.jar']);
    });

    test('diff 列出双方各缺哪些', () {
      final local = buildModListText(
        MpFingerprint(
          mcVersion: '1.20.1',
          loader: 'forge',
          modCount: 2,
          hash: 'abc',
          modNames: const ['a.jar', 'b.jar'],
        ),
      );
      final diff = diffModLists(local, '- b.jar\n- c.jar\n');
      expect(diff.same, isFalse);
      expect(diff.common, 1);
      expect(diff.onlyLocal, ['a.jar']);
      expect(diff.onlyRemote, ['c.jar']);
    });

    test('两边一致时 same 为 true', () {
      final text = '- a.jar\n- b.jar\n';
      expect(diffModLists(text, text).same, isTrue);
    });
  });
}
