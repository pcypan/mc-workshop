import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/crash_analyzer.dart';
import 'package:mc_localizer_flutter/launcher/jpms_scanner.dart';

import 'support/temp_cleanup.dart';

/// 造一个最小可读的 jar：任意条目 + 可选 manifest。
void _writeJar(
  String path,
  List<String> entries, {
  String? moduleName,
}) {
  final archive = Archive();
  if (moduleName != null) {
    final manifest = 'Manifest-Version: 1.0\r\n'
        'Automatic-Module-Name: $moduleName\r\n\r\n';
    final bytes = manifest.codeUnits;
    archive.addFile(ArchiveFile('META-INF/MANIFEST.MF', bytes.length, bytes));
  }
  for (final e in entries) {
    archive.addFile(ArchiveFile(e, 3, [1, 2, 3]));
  }
  final data = ZipEncoder().encode(archive);
  final f = File(path);
  f.parent.createSync(recursive: true);
  f.writeAsBytesSync(data);
}

void main() {
  group('parseJpmsConflict', () {
    test('截图里的写法：版本 jar 与 minecraft 抢同一个包', () {
      const log = 'java.lang.module.ResolutionException: Modules _1_20_1 and '
          'minecraft export package com.mojang.blaze3d.platform to module jankson';
      final c = parseJpmsConflict(log);
      expect(c, isNotNull);
      expect(c!.moduleA, '_1_20_1');
      expect(c.moduleB, 'minecraft');
      expect(c.packageName, 'com.mojang.blaze3d.platform');
      expect(c.reader, 'jankson');
      expect(c.kind, JpmsConflictKind.duplicateClientJar);
      // 结论里必须点名是「两份客户端」，不能再说去 mods 里翻。
      expect(c.headline, contains('两份客户端 jar'));
      expect(c.advice, contains('两份客户端 jar 重复'));
      expect(c.advice, isNot(contains('mods 里找最近汉化')));
    });

    test('contains / exports 写法也能解析', () {
      const log = 'Module minecraft contains package net.minecraft.client, '
          'module sodium_extra exports package net.minecraft.client to minecraft';
      final c = parseJpmsConflict(log);
      expect(c, isNotNull);
      expect(c!.packageName, 'net.minecraft.client');
      expect(c.moduleA, 'minecraft');
      expect(c.moduleB, 'sodium_extra');
      expect(c.kind, JpmsConflictKind.foreignMinecraftModule);
    });

    test('两个第三方模块互撞：不是客户端重复', () {
      const log = 'Module jankson and gson_plus export package '
          'blue.endless.jankson to module minecraft';
      final c = parseJpmsConflict(log);
      expect(c, isNotNull);
      expect(c!.kind, JpmsConflictKind.thirdParty);
      expect(c.reader, 'minecraft');
      expect(c.headline, contains('第三方模块'));
    });

    test('两个版本号模块也算客户端重复', () {
      const log = 'Module _1_20_1 and _1_19_2 export package '
          'com.mojang.blaze3d.platform';
      final c = parseJpmsConflict(log);
      expect(c!.kind, JpmsConflictKind.duplicateClientJar);
      expect(c.reader, isEmpty);
    });

    test('没有成对写法时返回 null，不瞎猜', () {
      expect(parseJpmsConflict('游戏正常启动'), isNull);
      expect(
        parseJpmsConflict('Module foo contains package a.b'),
        isNull,
      );
    });

    test('识别版本 jar 自动模块名', () {
      expect(isVersionJarModuleName('_1_20_1'), isTrue);
      expect(isVersionJarModuleName('1_20_1'), isTrue);
      expect(isVersionJarModuleName('1.20.1'), isTrue);
      expect(isVersionJarModuleName('minecraft'), isFalse);
      expect(isVersionJarModuleName('jankson'), isFalse);
      expect(isVersionJarModuleName('sodium'), isFalse);
      // 单个数字不算，避免把 `1` 之类当版本
      expect(isVersionJarModuleName('_1'), isFalse);
    });
  });

  group('analyzeCrash 的 JPMS 归因', () {
    test('命中冲突时用解析结果替换泛泛建议', () {
      final d = analyzeCrash(
        logTail: 'java.lang.module.ResolutionException: Modules _1_20_1 and '
            'minecraft export package com.mojang.blaze3d.platform to module jankson\n'
            '\tat java.base/jdk.internal.module.ModuleBootstrap.boot',
        exitCode: 1,
      );
      expect(d.crashed, isTrue);
      final jpms = d.causes.firstWhere((c) => c.title.contains('JPMS'));
      expect(jpms.detail, contains('两份客户端 jar 同时提供'));
      expect(jpms.detail, contains('_1_20_1 ↔ minecraft'));
      expect(jpms.suggestion, contains('两份客户端 jar 重复'));
      // 旧文案是「在 mods 里找最近汉化过的」，这类冲突根本不在 mods。
      expect(jpms.suggestion, isNot(contains('在 mods 里找最近汉化')));
      expect(d.jpmsConflict?.kind, JpmsConflictKind.duplicateClientJar);
    });

    test('第三方互撞时建议看重复的库', () {
      final d = analyzeCrash(
        logTail: 'java.lang.module.ResolutionException: Modules jankson and '
            'jackson_extra export package blue.endless.jankson to module minecraft',
        exitCode: 1,
      );
      final jpms = d.causes.firstWhere((c) => c.title.contains('JPMS'));
      expect(jpms.suggestion, contains('第三方模块'));
      expect(d.jpmsConflict?.kind, JpmsConflictKind.thirdParty);
    });

    test('解析不到模块对时保留原建议，不误判', () {
      final d = analyzeCrash(
        logTail: 'java.lang.module.ResolutionException: 某个未知错误',
        exitCode: 1,
      );
      final jpms = d.causes.firstWhere((c) => c.title.contains('JPMS'));
      expect(jpms.suggestion, contains('模块解析阶段'));
      expect(d.jpmsConflict, isNull);
    });

    test('定位按钮文案随冲突类型变化', () {
      final dup = analyzeCrash(
        logTail: 'java.lang.module.ResolutionException: Modules _1_20_1 and minecraft '
            'export package a.b to module x',
        exitCode: 1,
      );
      expect(
        dup.actions
            .firstWhere((a) => a.kind == CrashActionKind.locateMod)
            .label,
        '定位重复的客户端 jar',
      );
      final third = analyzeCrash(
        logTail: 'java.lang.module.ResolutionException: Modules jankson and gson '
            'export package blue.endless to module q',
        exitCode: 1,
      );
      expect(
        third.actions
            .firstWhere((a) => a.kind == CrashActionKind.locateMod)
            .label,
        '定位冲突的模块 jar',
      );
    });
  });

  group('scanJpmsProviders', () {
    late Directory root;

    setUp(() {
      root = Directory.systemTemp.createTempSync('jpms_provider_');
    });

    tearDown(() {
      deleteTempDirQuietly(root);
    });

    test('实例目录、原版目录、libraries 各一份时全部列出并标注来源', () {
      final id = '月亮工厂MCF';
      _writeJar('${root.path}/versions/$id/$id.jar',
          ['net/minecraft/client/main/Main.class']);
      _writeJar('${root.path}/versions/1.20.1/1.20.1.jar',
          ['net/minecraft/client/Minecraft.class']);
      _writeJar(
        '${root.path}/libraries/net/minecraft/client/1.20.1/client-extra.jar',
        ['net/minecraft/client/Player.class'],
      );
      // 无关库不应出现
      _writeJar('${root.path}/libraries/net/minecraft/client/1.20.1/other.jar',
          ['com/example/Foo.class']);

      final out = scanJpmsProviders(
        instanceDir: '${root.path}/versions/$id',
        root: root.path,
        mcVersion: '1.20.1',
      );
      expect(out.length, 3);
      expect(out.where((p) => p.origin == 'versions').length, 2);
      expect(out.where((p) => p.origin == 'libraries').length, 1);
      expect(out.first.origin, 'versions');
      for (final p in out) {
        expect(p.minecraftClassCount, greaterThan(0));
        expect(p.summary, contains('net/minecraft 类'));
      }
    });

    test('manifest 自称 minecraft 的 jar 能被认出来（即使没有游戏类）', () {
      final id = 'test';
      _writeJar(
        '${root.path}/versions/$id/$id.jar',
        ['net/minecraft/client/main/Main.class'],
      );
      _writeJar(
        '${root.path}/mods/fake.jar',
        ['com/example/Foo.class'],
        moduleName: 'minecraft',
      );

      final out = scanJpmsProviders(
        instanceDir: '${root.path}/versions/$id',
        root: root.path,
        mcVersion: '1.20.1',
        modsDir: '${root.path}/mods',
        moduleHints: const ['minecraft', '_1_20_1'],
      );
      final fake = out.firstWhere((p) => p.fileName == 'fake.jar');
      expect(fake.declaredModule, 'minecraft');
      expect(fake.matchesModule(const ['minecraft']), isTrue);
      expect(fake.originLabel, 'mods');
    });

    test('只有 module-info 的普通库也会列出，但不算客户端提供者', () {
      final id = 'test';
      _writeJar(
        '${root.path}/versions/$id/$id.jar',
        ['net/minecraft/client/main/Main.class'],
      );
      _writeJar('${root.path}/mods/modular.jar', ['module-info.class']);

      final out = scanJpmsProviders(
        instanceDir: '${root.path}/versions/$id',
        root: root.path,
        mcVersion: '1.20.1',
        modsDir: '${root.path}/mods',
      );
      final modular = out.firstWhere((p) => p.fileName == 'modular.jar');
      expect(modular.hasModuleInfo, isTrue);
      expect(modular.minecraftClassCount, 0);
    });

    test('目录不存在时返回空，不抛异常', () {
      final out = scanJpmsProviders(
        instanceDir: '${root.path}/versions/none',
        root: root.path,
        mcVersion: '1.20.1',
      );
      expect(out, isEmpty);
    });
  });

  group('modulePathJarsFromJvmArgs', () {
    test('只取 -p / --module-path 上的 jar，classpath 不参与', () {
      final args = [
        '-Xmx4G',
        '-p',
        'C:\\a\\1.20.1.jar;C:\\b\\client-extra.jar',
        '-cp',
        'C:\\c\\lib.jar',
        '--module-path=C:\\d\\x.jar',
      ];
      final out = modulePathJarsFromJvmArgs(args);
      expect(out, [
        'C:\\a\\1.20.1.jar',
        'C:\\b\\client-extra.jar',
        'C:\\d\\x.jar',
      ]);
      // classpath 里的 jar 属于 unnamed module，不该被当成冲突来源
      expect(out.any((p) => p.contains('lib.jar')), isFalse);
    });

    test('没有 -p 时返回空（classpath 启动不可能有 JPMS 冲突）', () {
      expect(modulePathJarsFromJvmArgs(['-cp', 'a.jar;b.jar']), isEmpty);
    });

    test('重复挂载只保留一次', () {
      final out = modulePathJarsFromJvmArgs(['-p', 'a.jar;a.jar']);
      expect(out, ['a.jar']);
    });
  });

  group('scanJpmsProvidersFromArgs', () {
    late Directory tmp;

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('jpms_args_');
    });

    tearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    test('只认本次 -p 上的 jar，目录里别版本的残留不算', () {
      final a = '${tmp.path}/versions/x/x.jar';
      final b = '${tmp.path}/libraries/client-extra.jar';
      final leftover = '${tmp.path}/libraries/client-1.16.5-srg.jar';
      _writeJar(a, ['net/minecraft/client/main/Main.class']);
      _writeJar(b, ['net/minecraft/client/Minecraft.class']);
      _writeJar(leftover, ['net/minecraft/client/Player.class']);

      final out = scanJpmsProvidersFromArgs(
        ['-p', '$a;$b', '-cp', leftover],
        moduleHints: const ['_1_20_1', 'minecraft'],
      );
      expect(out.length, 2);
      expect(out.every((p) => p.origin == 'modulePath'), isTrue);
      expect(out.every((p) => p.originLabel == '启动参数 -p'), isTrue);
      expect(out.any((p) => p.fileName.contains('1.16.5')), isFalse);
    });

    test('文件不存在时跳过，不影响其它条目', () {
      final a = '${tmp.path}/ok.jar';
      _writeJar(a, ['net/minecraft/client/main/Main.class']);
      final out = scanJpmsProvidersFromArgs(['-p', '$a;${tmp.path}/missing.jar']);
      expect(out.length, 1);
      expect(out.first.fileName, 'ok.jar');
    });
  });
}
