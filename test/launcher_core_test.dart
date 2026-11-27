// 启动器核心的纯逻辑单测：不启动游戏、不联网。
import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/launcher/game_scanner.dart';
import 'package:mc_localizer_flutter/launcher/instance.dart';
import 'package:mc_localizer_flutter/launcher/java_runtime.dart';
import 'package:mc_localizer_flutter/launcher/launch_plan.dart';
import 'package:mc_localizer_flutter/launcher/launcher_store.dart';
import 'package:mc_localizer_flutter/launcher/version_meta.dart';
import 'package:test/test.dart';

void main() {
  group('离线账号', () {
    test('UUID 与 Java 的 nameUUIDFromBytes 一致', () {
      // MD5("OfflinePlayer:Steve") + version/variant 位
      expect(offlineUuid('Steve'), '5627dd98-e6be-3c21-b8a8-e92344183641');
      expect(offlineUuid('Notch'), 'b50ad385-829d-3141-a216-7e7d7539ba7f');
    });

    test('同一名字稳定、不同名字不同', () {
      expect(offlineUuid('张三'), offlineUuid('张三'));
      expect(offlineUuid('张三'), isNot(offlineUuid('李四')));
      expect(offlineUuid('a').length, 36);
    });
  });

  group('参数拆分', () {
    test('普通空格', () {
      expect(splitArgs('-XX:+UseG1GC -Xss1M'), ['-XX:+UseG1GC', '-Xss1M']);
    });
    test('双引号内空格不切分', () {
      expect(splitArgs('-Dfoo="a b" -Dbar=1'), ['-Dfoo=a b', '-Dbar=1']);
    });
    test('空串', () {
      expect(splitArgs('   '), isEmpty);
    });
  });

  group('规则匹配', () {
    test('无 rules 默认允许', () {
      expect(rulesAllow(null), isTrue);
      expect(rulesAllow(const []), isTrue);
    });

    test('os.name 不等于当前平台则不命中', () {
      final rules = [
        {
          'action': 'allow',
          'os': {'name': 'osx'},
        },
      ];
      expect(rulesAllow(rules, os: OsContext.windows), isFalse);
      expect(rulesAllow(rules, os: const OsContext(name: 'osx')), isTrue);
    });

    test('deny windows 放最后才生效（最后匹配优先）', () {
      // Mojang 语义：按顺序取最后一条命中规则；deny 在前时会被后面的 allow 覆盖。
      expect(
        rulesAllow([
          {
            'action': 'deny',
            'os': {'name': 'windows'},
          },
          {'action': 'allow'},
        ], os: OsContext.windows),
        isTrue,
      );
      expect(
        rulesAllow([
          {'action': 'allow'},
          {
            'action': 'deny',
            'os': {'name': 'windows'},
          },
        ], os: OsContext.windows),
        isFalse,
      );
    });

    test('feature 必须完全一致', () {
      final rules = [
        {
          'action': 'allow',
          'features': {'has_custom_resolution': true},
        },
      ];
      expect(rulesAllow(rules), isFalse);
      expect(
        rulesAllow(rules, features: {'has_custom_resolution': true}),
        isTrue,
      );
    });

    test('os.version 正则', () {
      final rules = [
        {
          'action': 'allow',
          'os': {'version': r'^10\.'},
        },
      ];
      expect(rulesAllow(rules, os: const OsContext(version: '10.0')), isTrue);
      expect(rulesAllow(rules, os: const OsContext(version: '6.1')), isFalse);
    });
  });

  group('版本继承合并', () {
    late Directory tmp;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('mc_ver_test');
    });
    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    Map<String, dynamic> parentJson() => {
      'id': '1.20.1',
      'mainClass': 'net.minecraft.client.main.Main',
      'assets': '5',
      'javaVersion': {'majorVersion': 17},
      'libraries': [
        {
          'name': 'a:b:1.0',
          'downloads': {
            'artifact': {'path': 'a/b/1.0/b-1.0.jar'},
          },
        },
        {
          'name': 'c:d:1.0',
          'downloads': {
            'artifact': {'path': 'c/d/1.0/d-1.0.jar'},
          },
        },
      ],
      'arguments': {
        'jvm': ['-Dparent=true'],
        'game': ['--username', r'${auth_player_name}'],
      },
    };

    Map<String, dynamic> childJson() => {
      'id': '1.20.1-forge-47.0.1',
      'inheritsFrom': '1.20.1',
      'mainClass': 'cpw.mods.bootstraplauncher.BootstrapLauncher',
      'libraries': [
        {
          'name': 'c:d:2.0',
          'downloads': {
            'artifact': {'path': 'c/d/2.0/d-2.0.jar'},
          },
        },
        {'name': 'e:f:1.0'},
      ],
      'arguments': {
        'jvm': ['-Dchild=true'],
        'game': ['--fml.mcVersion', '1.20.1'],
      },
    };

    test('子覆盖主类、库同键覆盖父、参数父在前', () {
      final p = VersionMeta.fromJson(parentJson());
      final c = VersionMeta.fromJson(childJson());
      final merged = c.mergeWithParent(p);
      expect(merged.mainClass, 'cpw.mods.bootstraplauncher.BootstrapLauncher');
      expect(merged.javaMajorVersion, 17);
      // c:d 被 2.0 覆盖，a:b 保留，e:f 追加 → 3 条
      expect(merged.libraries.length, 3);
      expect(
        merged.libraries.map((l) => l.name),
        containsAll(['a:b:1.0', 'c:d:2.0', 'e:f:1.0']),
      );
      expect(merged.libraries.map((l) => l.name), isNot(contains('c:d:1.0')));
      expect(merged.jvmArgs.map((a) => a.value).toList(), [
        '-Dparent=true',
        '-Dchild=true',
      ]);
      expect(merged.gameArgs.map((a) => a.value).toList(), [
        '--username',
        r'${auth_player_name}',
        '--fml.mcVersion',
        '1.20.1',
      ]);
    });

    test('从磁盘加载时自动递归合并', () {
      final versions = Directory('${tmp.path}${Platform.pathSeparator}versions')
        ..createSync(recursive: true);
      for (final (id, json) in [
        ('1.20.1', parentJson()),
        ('1.20.1-forge-47.0.1', childJson()),
      ]) {
        final d = Directory('${versions.path}${Platform.pathSeparator}$id')
          ..createSync();
        File('${d.path}${Platform.pathSeparator}$id.json')
            .writeAsStringSync(jsonEncode(json));
      }
      final warnings = <String>[];
      final meta = VersionMeta.load(
        versions.path,
        '1.20.1-forge-47.0.1',
        warnings: warnings,
      );
      expect(meta.mainClass, 'cpw.mods.bootstraplauncher.BootstrapLauncher');
      expect(meta.libraries.length, 3);
      expect(warnings, isEmpty);
    });

    test('父版本缺失时按扁平 json 处理并给警告', () {
      final versions = Directory('${tmp.path}${Platform.pathSeparator}versions')
        ..createSync(recursive: true);
      final d = Directory('${versions.path}${Platform.pathSeparator}orphan')
        ..createSync();
      File('${d.path}${Platform.pathSeparator}orphan.json').writeAsStringSync(
        jsonEncode({
          'id': 'orphan',
          'inheritsFrom': 'missing-parent',
          'mainClass': 'X',
          'libraries': [],
        }),
      );
      final warnings = <String>[];
      final meta = VersionMeta.load(
        versions.path,
        'orphan',
        warnings: warnings,
      );
      expect(meta.mainClass, 'X');
      expect(warnings.single, contains('missing-parent'));
    });

    test('version json 不存在时抛可读错误', () {
      expect(
        () => VersionMeta.load('${tmp.path}/nope', 'x'),
        throwsA(isA<VersionJsonMissing>()),
      );
    });
  });

  group('旧版 natives（≤1.12）', () {
    test('downloads.classifiers 与 maven 兜底都能生成解压项', () {
      final tmp = Directory.systemTemp.createTempSync('mc_native_test');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final sep = Platform.pathSeparator;
      const id = '1.12.2';
      final dir = Directory('${tmp.path}${sep}versions$sep$id')
        ..createSync(recursive: true);
      File('${dir.path}$sep$id.json').writeAsStringSync(
        jsonEncode({
          'id': id,
          'mainClass': 'net.minecraft.client.main.Main',
          'libraries': [
            {
              'name': 'org.lwjgl:lwjgl:3.2.2:natives-windows',
              'natives': {'windows': 'natives-windows'},
              'downloads': {
                'classifiers': {
                  'natives-windows': {
                    'path':
                        'org/lwjgl/lwjgl/3.2.2/'
                        'lwjgl-3.2.2-natives-windows.jar',
                  },
                },
              },
            },
            {
              'name': 'org.lwjgl:lwjgl-tinyfd:3.3.3:natives-windows',
              'natives': {'windows': 'natives-windows'},
              // 故意不给 classifiers，验证 maven 坐标兜底。
            },
          ],
        }),
      );

      final meta = VersionMeta.load('${tmp.path}${sep}versions', id);
      expect(meta.libraries.length, 2);
      expect(meta.libraries.first.classifiers, isNotNull);
      expect(
        meta.libraries.first.classifiers!['natives-windows'],
        contains('path'),
      );

      final plan = buildLaunchPlan(
        LaunchSettings(minecraftDir: tmp.path, versionId: id, javaPath: 'java'),
        checkFiles: false,
      );
      expect(plan.nativeExtractions.length, 2);
      expect(
        plan.nativeExtractions[0].jarPath,
        contains('lwjgl-3.2.2-natives-windows.jar'),
      );
      expect(
        plan.nativeExtractions[1].jarPath,
        contains('lwjgl-tinyfd-3.3.3-natives-windows.jar'),
      );
    });
  });

  group('Java 版本', () {
    test('解析 1.8.0_451 / 21.0.5 / 17', () {
      expect(javaMajorOf('1.8.0_451'), 8);
      expect(javaMajorOf('21.0.5'), 21);
      expect(javaMajorOf('17'), 17);
      expect(javaMajorOf(''), 0);
    });

    test('按 MC 版本推断推荐 Java', () {
      expect(recommendedJavaMajor('1.12.2'), 8);
      expect(recommendedJavaMajor('1.16.5'), 8);
      expect(recommendedJavaMajor('1.17.1'), 16);
      expect(recommendedJavaMajor('1.20.1'), 17);
      expect(recommendedJavaMajor('1.20.4'), 17);
      expect(recommendedJavaMajor('1.20.6'), 21);
      expect(recommendedJavaMajor('1.21.1'), 21);
    });

    test('优先精确大版本，其次更大版本中最小的', () {
      JavaInfo mk(String v, int m) => JavaInfo(
        path: 'java$m',
        version: v,
        major: m,
        arch: 'x86_64',
        vendor: '',
        home: '',
        source: 'test',
      );
      final all = [mk('17.0.9', 17), mk('21.0.5', 21), mk('8.0.451', 8)];
      expect(pickJava(all, 21)!.major, 21);
      expect(pickJava(all, 17)!.major, 17);
      expect(pickJava(all, 8)!.major, 8);
      // 需要 21 但只有 17 → null
      expect(pickJava([mk('17.0.9', 17)], 21), isNull);
      // 需要 17，有 17 和 21 → 精确 17
      expect(pickJava(all, 17)!.major, 17);
      // 需要 16，有 17/21 → 17
      expect(pickJava(all, 16)!.major, 17);
    });

    test('同 major 的小版本按数值排序，不按字典序', () {
      JavaInfo mk(String v) => JavaInfo(
        path: v,
        version: v,
        major: 21,
        arch: 'x86_64',
        vendor: '',
        home: '',
        source: 'test',
      );
      // 字典序 "21.0.5" > "21.0.10"，但数值上 21.0.10 才是新版。
      expect(pickJava([mk('21.0.5'), mk('21.0.10')], 21)!.version, '21.0.10');
      expect(pickJava([mk('21.0.10'), mk('21.0.5')], 21)!.version, '21.0.10');
    });
  });

  group('实例扫描', () {
    test('新式 Forge（中文包名 + fmlloader/bootstraplauncher，无 forge 坐标）识别为 Forge', () {
      final tmp = Directory.systemTemp.createTempSync('mc_forge_inst');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final mc = tmp.path;
      final sep = Platform.pathSeparator;
      const id = '等价无尽机械 - PeojectE Avaritia Create';
      final d = Directory('$mc${sep}versions$sep$id')..createSync(recursive: true);
      // 真实特征：id 无 forge 字样、无 net.minecraftforge:forge: 坐标，
      // 靠 mainClass + fmlloader/bootstraplauncher 坐标识别。
      File('${d.path}$sep$id.json').writeAsStringSync(
        jsonEncode({
          'id': id,
          'clientVersion': '1.18.2',
          'mainClass': 'cpw.mods.bootstraplauncher.BootstrapLauncher',
          'libraries': [
            {'name': 'net.minecraftforge:fmlloader:1.18.2-40.3.12'},
            {'name': 'cpw.mods:bootstraplauncher:1.0.0'},
            {'name': 'net.minecraftforge:JarJarSelector:0.3.19'},
          ],
        }),
      );
      File('${d.path}$sep$id.jar').writeAsBytesSync([0]);

      final inst = scanInstances(mc).single;
      expect(inst.loader, 'Forge');
      expect(inst.loaderVersion, '1.18.2-40.3.12');
      expect(inst.mcVersion, '1.18.2');
    });

    test('识别加载器、MC 版本与 mods 数量', () async {
      final tmp = Directory.systemTemp.createTempSync('mc_inst_test');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final mc = tmp.path;
      final sep = Platform.pathSeparator;
      // 实例 A：NeoForge，版本隔离 mods
      final aDir = Directory('$mc${sep}versions${sep}1.21.1-NeoForge_21.1.172')
        ..createSync(recursive: true);
      File('${aDir.path}${sep}1.21.1-NeoForge_21.1.172.json').writeAsStringSync(
        jsonEncode({
          'id': '1.21.1-NeoForge_21.1.172',
          'clientVersion': '1.21.1',
          'javaVersion': {'majorVersion': 21},
          'libraries': [
            {'name': 'net.neoforged:neoforge:21.1.172'},
          ],
        }),
      );
      File('${aDir.path}${sep}1.21.1-NeoForge_21.1.172.jar')
          .writeAsBytesSync([0]);
      Directory('${aDir.path}${sep}mods').createSync();
      File('${aDir.path}${sep}mods${sep}a.jar').writeAsBytesSync([0]);
      File('${aDir.path}${sep}mods${sep}b.jar.disabled').writeAsBytesSync([0]);
      File('${aDir.path}${sep}mods${sep}c.jar.disabled.2')
          .writeAsBytesSync([0]);

      // 实例 B：原版
      final bDir = Directory('$mc${sep}versions${sep}1.20.1')
        ..createSync(recursive: true);
      File('${bDir.path}${sep}1.20.1.json')
          .writeAsStringSync(jsonEncode({'id': '1.20.1', 'libraries': []}));

      final list = scanInstances(mc);
      expect(list.length, 2);
      final neo = list.firstWhere((e) => e.loader == 'NeoForge');
      expect(neo.mcVersion, '1.21.1');
      expect(neo.loaderVersion, '21.1.172');
      expect(neo.javaMajor, 21);
      expect(neo.modsEnabled, 1);
      expect(neo.modsDisabled, 2);
      expect(neo.isolatedMods, isTrue);
      final van = list.firstWhere((e) => e.id == '1.20.1');
      expect(van.loader, 'vanilla');
      expect(van.mcVersion, '1.20.1');
      expect(modsDirFor(mc, neo), '${aDir.path}${sep}mods');
      // 点选卡顿修复：体积统计已移除，sizeBytes 恒 0（不再递归遍历版本目录）。
      expect(neo.sizeBytes, 0);
      expect(van.sizeBytes, 0);

      // 实例盘点放进 isolate 后结果可发送、与同步调用一致。
      final isoList = await scanInstancesInIsolate(mc);
      expect(isoList.map((e) => e.id).toSet(),
          list.map((e) => e.id).toSet());
      expect(isoList.firstWhere((e) => e.loader == 'NeoForge').modsEnabled, 1);
      expect(modsDirFor(mc, van), '$mc${sep}mods');
    });
  });

  group('配置兼容', () {
    test('损坏的内存值被收敛到合法范围，避免 -Xmx0M', () {
      final tmp = Directory.systemTemp.createTempSync('mc_store_test');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      File('${tmp.path}${Platform.pathSeparator}launcher.json')
          .writeAsStringSync(jsonEncode({'maxMemoryMb': 0, 'minMemoryMb': -5}));
      final s = LauncherStore.load(tmp.path);
      expect(s.maxMemoryMb, 512);
      expect(s.minMemoryMb, 256);
    });

    test('游戏库写入 launcher.json 后可完整读回', () {
      final tmp = Directory.systemTemp.createTempSync('mc_store_lib');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final s = LauncherStore.load(tmp.path);
      s.gameLibrary.add(
        const GameScanEntry(
          key: 'd:/mc/.minecraft|1.20.1',
          root: 'D:/mc/.minecraft',
          id: '1.20.1',
          displayName: '原版 1.20.1',
          mcVersion: '1.20.1',
          loader: 'vanilla',
          modsCount: 3,
          launchable: true,
        ),
      );
      s.save();

      final back = LauncherStore.load(tmp.path);
      expect(back.gameLibrary.length, 1);
      expect(back.gameLibrary.first.key, 'd:/mc/.minecraft|1.20.1');
      expect(back.gameLibrary.first.modsCount, 3);
      expect(back.gameLibrary.first.launchable, isTrue);
    });

    test('reload() 从自身 launcher.json 重读，游戏库不丢失', () {
      final tmp = Directory.systemTemp.createTempSync('mc_store_reload');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final s = LauncherStore.load(tmp.path);
      s.gameLibrary.add(
        const GameScanEntry(
          key: 'd:/mc/.minecraft|1.20.1',
          root: 'D:/mc/.minecraft',
          id: '1.20.1',
          displayName: '原版 1.20.1',
          mcVersion: '1.20.1',
          loader: 'vanilla',
          modsCount: 3,
          launchable: true,
        ),
      );
      s.save();

      // 模拟另一个页面/实例写入了新条目后，旧副本 reload 必须读到全部条目。
      final other = LauncherStore.load(tmp.path);
      other.gameLibrary.add(
        const GameScanEntry(
          key: 'd:/mc/installed/pack|1.21.1',
          root: 'D:/mc/installed/pack',
          id: '1.21.1',
          displayName: '整合包',
          mcVersion: '1.21.1',
          loader: 'Fabric',
          modsCount: 0,
          launchable: true,
        ),
      );
      other.save();

      final reloaded = s.reload();
      expect(reloaded.path, s.path);
      expect(reloaded.gameLibrary, hasLength(2));
      expect(
        reloaded.gameLibrary.map((e) => e.key),
        containsAll(['d:/mc/.minecraft|1.20.1', 'd:/mc/installed/pack|1.21.1']),
      );
    });

    test('老 launcher.json 无 gameLibrary 字段时保持空列表', () {
      final tmp = Directory.systemTemp.createTempSync('mc_store_old');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      File('${tmp.path}${Platform.pathSeparator}launcher.json')
          .writeAsStringSync(jsonEncode({'maxMemoryMb': 4096}));
      final s = LauncherStore.load(tmp.path);
      expect(s.gameLibrary, isEmpty);
    });
  });
}
