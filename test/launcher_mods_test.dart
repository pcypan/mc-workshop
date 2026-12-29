// 崩溃归因与 mods 管理的纯逻辑单测（不启动游戏、不联网）。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/launcher/crash_analyzer.dart';
import 'package:mc_localizer_flutter/launcher/mod_manager.dart';
import 'package:test/test.dart';

void main() {
  group('崩溃归因', () {
    test('正常退出不报崩溃', () {
      final d = analyzeCrash(
        logTail: '[12:00:00] [Render thread/INFO]: Stopping!',
        exitCode: 0,
      );
      expect(d.crashed, isFalse);
      expect(d.causes, isEmpty);
    });

    test('用户主动停止不算崩溃', () {
      final d = analyzeCrash(
        logTail: 'anything',
        exitCode: -1,
        userStopped: true,
      );
      expect(d.crashed, isFalse);
      expect(d.headline, contains('用户'));
    });

    test('OutOfMemoryError → 内存不足', () {
      final d = analyzeCrash(
        logTail: 'java.lang.OutOfMemoryError: Java heap space\n\tat net.minecraft...',
        exitCode: 1,
      );
      expect(d.crashed, isTrue);
      expect(d.causes.map((c) => c.title).join(), contains('内存不足'));
      expect(d.causes.first.suggestion, contains('内存'));
    });

    test('UnsupportedClassVersionError → Java 版本过低', () {
      final d = analyzeCrash(
        logTail:
            'java.lang.UnsupportedClassVersionError: '
            'net/minecraft/client/main/Main has been compiled by a more recent '
            'version of the Java Runtime (class file version 65.0)',
        exitCode: 1,
      );
      expect(d.causes.map((c) => c.title).join(), contains('Java 版本'));
    });

    test('多个特征同时命中时都列出来', () {
      final d = analyzeCrash(
        logTail:
            'java.lang.OutOfMemoryError\n'
            'Missing or unsupported mandatory dependencies\n'
            'Mod ID: create, Requested by: sliceanddice',
        exitCode: 1,
      );
      expect(d.causes.length, greaterThanOrEqualTo(2));
      final titles = d.causes.map((c) => c.title).join('|');
      expect(titles, contains('内存'));
      expect(titles, contains('前置'));
    });

    test('没有匹配特征时给退出码并保留摘录', () {
      final d = analyzeCrash(
        logTail: 'Something unusual happened\nline2',
        exitCode: 7,
      );
      expect(d.crashed, isTrue);
      expect(d.causes, isEmpty);
      expect(d.headline, contains('7'));
      expect(d.excerpt, contains('Something unusual'));
    });

    test('崩溃报告文件优先于日志尾部', () {
      final tmp = File(
        '${Directory.systemTemp.path}${Platform.pathSeparator}crash_test.txt',
      );
      tmp.writeAsStringSync(
        '---- Minecraft Crash Report ----\n'
        'Description: Rendering overlay\n'
        'java.lang.NoSuchMethodError: foo\n',
      );
      addTearDown(() {
        try {
          tmp.deleteSync();
        } catch (_) {}
      });
      final d = analyzeCrash(reportPath: tmp.path, logTail: '', exitCode: 1);
      expect(d.excerpt, contains('Minecraft Crash Report'));
      expect(d.causes.map((c) => c.title).join(), contains('不匹配'));
      expect(d.keyLines.any((l) => l.contains('Description:')), isTrue);
    });
  });

  group('ModEntry.copyWith（局部更新，不跳页头）', () {
    ModEntry sample() => ModEntry(
      fileName: 'foo.jar.disabled',
      path: r'D:\mods\foo.jar.disabled',
      enabled: false,
      sizeBytes: 1234,
      modId: 'foo',
      modName: 'Foo Mod',
      modVersion: '1.0',
      loaderKind: 'Fabric',
      hasZhCn: true,
      zhName: '腐模组',
    );

    test('只改启用状态与改名，其余字段保留', () {
      final m = sample().copyWith(
        fileName: 'foo.jar',
        path: r'D:\mods\foo.jar',
        enabled: true,
      );
      expect(m.enabled, isTrue);
      expect(m.fileName, 'foo.jar');
      expect(m.path, r'D:\mods\foo.jar');
      expect(m.modId, 'foo');
      expect(m.zhName, '腐模组');
      expect(m.hasZhCn, isTrue);
    });

    test('原对象不被修改', () {
      final orig = sample();
      orig.copyWith(enabled: true);
      expect(orig.enabled, isFalse);
      expect(orig.fileName, 'foo.jar.disabled');
    });
  });

  group('mods 管理', () {
    late Directory tmp;
    late String modsDir;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('mc_mods_test');
      modsDir = '${tmp.path}${Platform.pathSeparator}mods';
      Directory(modsDir).createSync();
    });
    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    String makeJar(
      String fileName, {
      String? fabricJson,
      Map<String, String> extra = const {},
      Map<String, List<int>> extraBytes = const {},
    }) {
      final archive = Archive();
      void add(String name, String content) {
        final bytes = utf8.encode(content);
        archive.addFile(ArchiveFile(name, bytes.length, bytes));
      }

      if (fabricJson != null) add('fabric.mod.json', fabricJson);
      extra.forEach(add);
      extraBytes.forEach((name, bytes) {
        archive.addFile(ArchiveFile(name, bytes.length, bytes));
      });
      final data = ZipEncoder().encode(archive);
      final f = File('$modsDir${Platform.pathSeparator}$fileName');
      f.writeAsBytesSync(data);
      return f.path;
    }

    test('解析 Fabric 元数据与中文语言文件', () {
      makeJar(
        'example-mod-1.2.3.jar',
        fabricJson: jsonEncode({
          'id': 'examplemod',
          'name': 'Example Mod',
          'version': '1.2.3',
        }),
        extra: {'assets/examplemod/lang/zh_cn.json': '{"item.example":"示例物品"}'},
      );
      final list = listMods(modsDir);
      expect(list.length, 1);
      final m = list.single;
      expect(m.enabled, isTrue);
      expect(m.modId, 'examplemod');
      expect(m.modName, 'Example Mod');
      expect(m.modVersion, '1.2.3');
      expect(m.loaderKind, 'Fabric');
      expect(m.hasZhCn, isTrue);
    });

    test('英文 zh_cn 空壳不算已汉化', () {
      makeJar(
        'shell.jar',
        fabricJson: jsonEncode({'id': 'shell', 'name': 'Shell'}),
        extra: {'assets/shell/lang/zh_cn.json': '{"a":"Apple"}'},
      );
      expect(listMods(modsDir).single.hasZhCn, isFalse);
    });

    test('NeoForge 的 neoforge.mods.toml 优先于 mods.toml', () {
      makeJar(
        'neomod.jar',
        extra: {
          'META-INF/neoforge.mods.toml':
              'modLoader="javafml"\n[[mods]]\nmodId="neomod"\n'
              'displayName="Neo Mod"\nversion="2.0.0"\n',
        },
      );
      final m = listMods(modsDir).single;
      expect(m.loaderKind, 'NeoForge');
      expect(m.modId, 'neomod');
      expect(m.modName, 'Neo Mod');
      expect(m.modVersion, '2.0.0');
    });

    test('Fabric icon 声明与多尺寸映射能解析出原图', () {
      final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
        '+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      );
      makeJar(
        'fabric-icon.jar',
        fabricJson: jsonEncode({
          'id': 'iconmod',
          'name': 'Icon Mod',
          'icon': {'64': 'small.png', '128': 'assets/iconmod/big.png'},
        }),
        extraBytes: {
          'small.png': [0x89, 0x50, 0x4E, 0x47, 1, 2, 3, 4],
          'assets/iconmod/big.png': png,
        },
      );
      final m = listMods(modsDir).single;
      expect(m.iconBytes, isNotNull);
      expect(m.iconBytes, equals(png));
    });

    test('Forge logoFile 与 mcmod.info 的 logoFile 优先于兜底搜索', () {
      final logo = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
        '+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      );
      makeJar(
        'forge-logo.jar',
        extra: {
          'META-INF/mods.toml':
              'modLoader="javafml"\n[[mods]]\nmodId="forgemod"\n'
              'displayName="Forge Mod"\nversion="1.0"\n'
              'logoFile="Pictures/Logo.png"\n',
        },
        extraBytes: {'Pictures/Logo.png': logo},
      );
      makeJar(
        'legacy-logo.jar',
        extra: {
          'mcmod.info': jsonEncode([
            {
              'modid': 'legacy',
              'name': 'Legacy Mod',
              'version': '1.0',
              'logoFile': 'legacy.png',
            },
          ]),
        },
        extraBytes: {
          'assets/legacy/icon.png': [0x89, 0x50, 0x4E, 0x47, 9, 9, 9, 9],
          'legacy.png': logo,
        },
      );
      final mods = listMods(modsDir);
      expect(
        mods.firstWhere((m) => m.modId == 'forgemod').iconBytes,
        equals(logo),
      );
      expect(
        mods.firstWhere((m) => m.modId == 'legacy').iconBytes,
        equals(logo),
      );
    });

    test('未声明图标时按 modid 查找常见路径，缺失则保持空', () {
      final icon = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk'
        '+A8AAQUBAScY42YAAAAASUVORK5CYII=',
      );
      makeJar(
        'fallback-icon.jar',
        fabricJson: jsonEncode({'id': 'fallback', 'name': 'Fallback'}),
        extraBytes: {'assets/fallback/icon.png': icon},
      );
      makeJar(
        'no-icon.jar',
        fabricJson: jsonEncode({'id': 'noicon', 'name': 'No Icon'}),
      );
      final mods = listMods(modsDir);
      expect(
        mods.firstWhere((m) => m.modId == 'fallback').iconBytes,
        equals(icon),
      );
      expect(mods.firstWhere((m) => m.modId == 'noicon').iconBytes, isNull);
    });

    test('禁用/启用往返命名', () {
      makeJar('a.jar', fabricJson: jsonEncode({'id': 'a'}));
      var m = listMods(modsDir).single;
      expect(m.enabled, isTrue);

      final disabled = setModEnabled(m, false);
      expect(disabled.endsWith('a.jar.disabled'), isTrue);
      m = listMods(modsDir).single;
      expect(m.enabled, isFalse);
      expect(m.fileName, 'a.jar.disabled');

      final enabled = setModEnabled(m, true);
      expect(enabled.endsWith('a.jar'), isTrue);
      expect(File(enabled).existsSync(), isTrue);
      expect(listMods(modsDir).single.enabled, isTrue);
    });

    test('同名备份已存在时顺延 .2，绝不覆盖', () {
      makeJar('dup2.jar', fabricJson: jsonEncode({'id': 'dup2'}));
      setModEnabled(listMods(modsDir).single, false); // → dup2.jar.disabled
      final firstBackup = File(
        '$modsDir${Platform.pathSeparator}dup2.jar.disabled',
      );
      final backupLen = firstBackup.lengthSync();

      makeJar('dup2.jar', fabricJson: jsonEncode({'id': 'dup2'}));
      final again = listMods(modsDir)
          .firstWhere((x) => x.fileName == 'dup2.jar' && x.enabled);
      final dst = setModEnabled(again, false);
      expect(dst.endsWith('dup2.jar.disabled.2'), isTrue);
      // 旧备份内容没被动过
      expect(firstBackup.lengthSync(), backupLen);
      expect(listMods(modsDir).where((m) => !m.enabled).length, 2);
    });

    test('启用时同名 jar 已存在则拒绝并抛错', () {
      makeJar('dup.jar', fabricJson: jsonEncode({'id': 'dup'}));
      final m = listMods(modsDir).single;
      setModEnabled(m, false);
      // 人为再造一个同名启用文件
      File('$modsDir${Platform.pathSeparator}dup.jar').writeAsBytesSync([0]);
      final disabled = listMods(modsDir).firstWhere((x) => !x.enabled);
      expect(() => setModEnabled(disabled, true), throwsA(isA<Exception>()));
    });

    test('编号禁用备份的显示名去掉所有后缀', () {
      const e = ModEntry(
        fileName: 'foo.jar.disabled.2',
        path: 'x',
        enabled: false,
        sizeBytes: 0,
        modId: '',
        modName: '',
        modVersion: '',
        loaderKind: 'Forge',
        hasZhCn: false,
      );
      expect(e.displayName, 'foo.jar');
    });

    test('移除是移到 .trash 而不是物理删除', () {
      makeJar('trashme.jar', fabricJson: jsonEncode({'id': 'trash'}));
      final m = listMods(modsDir).single;
      final dst = trashMod(m);
      expect(dst, contains('.trash'));
      expect(File(dst).existsSync(), isTrue);
      expect(File(m.path).existsSync(), isFalse);
      expect(listMods(modsDir), isEmpty);
    });

    test(
      'loadModsInIsolate 跨 isolate 返回 ModEntry（不捕获 WidgetsFlutterBinding）',
      () async {
        makeJar(
          'iso-mod.jar',
          fabricJson: jsonEncode({
            'id': 'isomod',
            'name': 'Iso Mod',
            'version': '2.0',
          }),
        );
        // 之前 Isolate.run 闭包定义在 State 的 async 方法内，会连带捕获
        // WidgetsFlutterBinding 导致 "object is unsendable"；顶层闭包只捕获
        // String dir，这里验证能正常跨 isolate 返回可发送的 ModEntry 列表。
        final mods = await loadModsInIsolate(modsDir);
        expect(mods, hasLength(1));
        expect(mods.single.modId, 'isomod');
        expect(mods.single.modName, 'Iso Mod');
        expect(mods.single.fileName, 'iso-mod.jar');
      },
    );

    test('loadModsInIsolate 空目录返回空列表', () async {
      final empty = '$modsDir${Platform.pathSeparator}empty';
      Directory(empty).createSync();
      expect(await loadModsInIsolate(empty), isEmpty);
    });

    test('loadModsInIsolate 能跨 isolate 扫描大批模组（真实整合包规模）', () async {
      // 模拟 120 个模组，验证大列表仍可安全序列化通过 isolate 边界。
      for (var i = 0; i < 120; i++) {
        makeJar(
          'bulk_$i.jar',
          fabricJson: jsonEncode({
            'id': 'bulk_$i',
            'name': 'Bulk Mod $i',
            'version': '1.0',
          }),
        );
      }
      final mods = await loadModsInIsolate(modsDir);
      expect(mods, hasLength(120));
      expect(mods.map((m) => m.modId), contains('bulk_119'));
    }, timeout: const Timeout(Duration(seconds: 60)));

    test('loadModsInIsolate 混入坏 jar 与噪声文件不崩溃', () async {
      makeJar(
        'good.jar',
        fabricJson: jsonEncode({
          'id': 'good',
          'name': 'Good Mod',
          'version': '1',
        }),
      );
      // 损坏的 jar：内容完全不是 zip
      File('$modsDir${Platform.pathSeparator}broken.jar')
          .writeAsBytesSync([0xFF, 0xFE, 0x00, 0x01]);
      // 非 jar 噪声文件
      File('$modsDir${Platform.pathSeparator}notes.txt')
          .writeAsStringSync('not a mod');

      // 关键：坏 jar 不抛异常，整个扫描仍能跨 isolate 完成。
      final mods = await loadModsInIsolate(modsDir);
      // 好 jar 一定被正确识别；坏 jar 会成为元数据空的条目（既有行为），
      // 但绝不能让 .txt 噪声混入，也不能因为坏 jar 中断整个列表。
      expect(
        mods.any((m) => m.modId == 'good'),
        isTrue,
        reason: '好 jar 应被正确解析',
      );
      expect(
        mods.any((m) => m.fileName == 'notes.txt'),
        isFalse,
        reason: '非 jar 噪声不应进入模组列表',
      );
    }, timeout: const Timeout(Duration(seconds: 60)));
  });
}
