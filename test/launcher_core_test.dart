// 启动器核心的纯逻辑单测：不启动游戏、不联网。
import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/launcher/game_process.dart';
import 'package:mc_localizer_flutter/launcher/game_scanner.dart';
import 'package:mc_localizer_flutter/launcher/instance.dart';
import 'package:mc_localizer_flutter/launcher/java_runtime.dart';
import 'package:mc_localizer_flutter/launcher/launch_plan.dart';
import 'package:mc_localizer_flutter/launcher/launcher_store.dart';
import 'package:mc_localizer_flutter/launcher/downloader.dart';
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
      // c:d 2.0 追加保留，a:b 保留，e:f 追加 → 4 条；c:d:1.0 不能被 2.0 覆盖，
      // 否则 1.12.2 继承时 Windows 的 lwjgl 2.9.4 会被仅 osx 的 2.9.2 顶掉。
      expect(merged.libraries.length, 4);
      expect(
        merged.libraries.map((l) => l.name),
        containsAll(['a:b:1.0', 'c:d:1.0', 'c:d:2.0', 'e:f:1.0']),
      );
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
      expect(meta.libraries.length, 4);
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
      // 年份命名版本（26.x 起）要 Java 25，不能落到 21。
      expect(recommendedJavaMajor('26.1.1'), 25);
      expect(recommendedJavaMajor('26.3'), 25);
    });

    test('MC 26.x 的 log4j2 直出日志也能推进到运行阶段', () {
      // 26.3 实测日志：不再输出 Setting user: / Backend library: 这些老关键词。
      expect(
        isGameStartMilestone(
          '2026-12-03T01:20:31.310166300Z main INFO Starting game',
        ),
        isTrue,
      );
      expect(
        isGameStartMilestone('[12:00:00] [main/INFO]: Setting user: Steve'),
        isTrue,
      );
      expect(isGameStartMilestone('Loading Minecraft'), isTrue);
      expect(
        isGameStartMilestone(
          '2026-12-03T01:20:40Z Download-2 ERROR Failed to fetch',
        ),
        isFalse,
      );
      expect(isGameStartMilestone(''), isFalse);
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
    test(
      '新式 Forge（中文包名 + fmlloader/bootstraplauncher，无 forge 坐标）识别为 Forge',
      () {
        final tmp = Directory.systemTemp.createTempSync('mc_forge_inst');
        addTearDown(() {
          try {
            tmp.deleteSync(recursive: true);
          } catch (_) {}
        });
        final mc = tmp.path;
        final sep = Platform.pathSeparator;
        const id = '等价无尽机械 - PeojectE Avaritia Create';
        final d = Directory('$mc${sep}versions$sep$id')
          ..createSync(recursive: true);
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
      },
    );

    test('扩展加载器识别：Cleanroom / LiteLoader / Legacy Fabric / Ornithe / Babric / Rift / OptiFine', () {
      final tmp = Directory.systemTemp.createTempSync('mc_loaders_ext');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final mc = tmp.path;
      final sep = Platform.pathSeparator;
      void put(String id, Map<String, dynamic> json) {
        final d = Directory('$mc${sep}versions$sep$id')
          ..createSync(recursive: true);
        File('${d.path}$sep$id.json')
            .writeAsStringSync(jsonEncode({'id': id, ...json}));
        File('${d.path}$sep$id.jar').writeAsBytesSync([0]);
      }

      put('1.12.2-cleanroom', {
        'clientVersion': '1.12.2',
        'mainClass': 'com.cleanroommc.boot.Main',
        'libraries': [
          {'name': 'com.cleanroommc:cleanroom:0.2.4'},
        ],
      });
      put('1.12.2-LiteLoader', {
        'clientVersion': '1.12.2',
        'mainClass': 'com.mumfrey.liteloader.launch.LiteLoaderTweaker',
        'libraries': [
          {'name': 'com.mumfrey:liteloader:1.12.2'},
        ],
      });
      put('1.8.9-legacy-fabric', {
        'clientVersion': '1.8.9',
        'libraries': [
          {'name': 'net.legacyfabric:fabric-loader:0.14.22'},
        ],
      });
      put('b1.7.3-ornithe', {
        'clientVersion': 'b1.7.3',
        'libraries': [
          {'name': 'net.ornithemc:ornithe-loader:0.14.1'},
        ],
      });
      put('b1.7.3-babric', {
        'clientVersion': 'b1.7.3',
        'libraries': [
          {'name': 'net.fabricmc:fabric-loader:0.15.0'},
        ],
      });
      put('1.13.2-rift', {
        'clientVersion': '1.13.2',
        'mainClass': 'org.dimdev.riftloader.launch.RiftLoaderClient',
      });
      put('1.8.9-optifine-x', {
        'clientVersion': '1.8.9',
        'mainClass': 'optifine.OptiFineTweaker',
        'libraries': [
          {'name': 'optifine:OptiFine:1.8.9_HD_U_M5'},
        ],
      });
      // Forge 与 LiteLoader 共存：Forge 是主加载器，不能降级成 LiteLoader。
      put('1.12.2-forge-lit', {
        'clientVersion': '1.12.2',
        'libraries': [
          {'name': 'net.minecraftforge:forge:1.12.2-14.23.5.2860'},
          {'name': 'com.mumfrey:liteloader:1.12.2'},
        ],
      });

      final byId = {for (final i in scanInstances(mc)) i.id: i};
      expect(byId['1.12.2-cleanroom']!.loader, 'Cleanroom');
      expect(byId['1.12.2-cleanroom']!.loaderVersion, '0.2.4');
      expect(byId['1.12.2-LiteLoader']!.loader, 'LiteLoader');
      expect(byId['1.12.2-LiteLoader']!.loaderVersion, '1.12.2');
      expect(byId['1.8.9-legacy-fabric']!.loader, 'Legacy Fabric');
      expect(byId['1.8.9-legacy-fabric']!.loaderVersion, '0.14.22');
      expect(byId['b1.7.3-ornithe']!.loader, 'Ornithe');
      expect(byId['b1.7.3-ornithe']!.loaderVersion, '0.14.1');
      expect(byId['b1.7.3-babric']!.loader, 'Babric');
      expect(byId['1.13.2-rift']!.loader, 'Rift');
      expect(byId['1.8.9-optifine-x']!.loader, 'OptiFine');
      expect(byId['1.8.9-optifine-x']!.loaderVersion, '1.8.9_HD_U_M5');
      expect(byId['1.12.2-forge-lit']!.loader, 'Forge');
    });

    test('Fabric 子版本通过 inheritsFrom 继承原版的 MC 版本与关键文件', () {
      final tmp = Directory.systemTemp.createTempSync('mc_fabric_inherit');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final mc = tmp.path;
      final sep = Platform.pathSeparator;

      // 父版本：原版 26.1.1，带 clientVersion / jar / assets。
      final parentId = '26.1.1';
      final parentDir = Directory('$mc${sep}versions$sep$parentId')
        ..createSync(recursive: true);
      File('${parentDir.path}$sep$parentId.json').writeAsStringSync(
        jsonEncode({
          'id': parentId,
          // 真实原版 json 常无 clientVersion / jar，只有 assets。
          'assets': '30',
          // 1.20.5+ 起 Mojang 在 json 里声明所需 Java；26.1.1 要 Java 25。
          'javaVersion': {'majorVersion': 25},
          'libraries': [],
        }),
      );
      File('${parentDir.path}$sep$parentId.jar').writeAsBytesSync([0]);
      // libraries 目录存在即可（体检只做粗判，不会逐 jar 检查）。
      Directory('$mc${sep}libraries').createSync(recursive: true);
      final assetsDir = Directory('$mc${sep}assets${sep}indexes')
        ..createSync(recursive: true);
      File('${assetsDir.path}${sep}30.json').writeAsStringSync('{}');

      // Fabric 子版本：真实结构 —— inheritsFrom 指向父版本，
      // clientVersion / jar / assets 全部缺失，id 里 loader 版本在前、MC 版本在后。
      final childId = 'fabric-loader-0.20.1-26.1.1';
      final childDir = Directory('$mc${sep}versions$sep$childId')
        ..createSync(recursive: true);
      File('${childDir.path}$sep$childId.json').writeAsStringSync(
        jsonEncode({
          'id': childId,
          'inheritsFrom': parentId,
          'mainClass': 'net.fabricmc.loader.impl.launch.knot.KnotClient',
          'libraries': [
            {'name': 'net.fabricmc:fabric-loader:0.20.1'},
          ],
        }),
      );

      final inst = scanInstances(mc).firstWhere((e) => e.id == childId);
      expect(inst.loader, 'Fabric');
      // 关键：不能把 loader 版本 0.20.1 误当成 MC 版本。
      expect(inst.mcVersion, '26.1.1');
      expect(inst.hasClientJar, isTrue);
      expect(inst.hasAssetIndex, isTrue);
      expect(inst.launchable, isTrue);
      // 关键：Fabric 子版本自身没有 javaVersion，必须继承父版本声明的 Java 25。
      // 否则回退到按 MC 版本猜的 Java 21，26.1.1 的
      // --sun-misc-unsafe-memory-access=allow 会直接退出码 1 且无游戏日志。
      expect(inst.javaMajor, 25);
    });

    test('识别加载器、MC 版本与 mods 数量', () async {
      final tmp = Directory.systemTemp.createTempSync('mc_inst_test');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      // 标准根（.minecraft）才走 PCL 隔离规则；整合包包根不隔离。
      final mc = '${tmp.path}${Platform.pathSeparator}.minecraft';
      Directory(mc).createSync(recursive: true);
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
      expect(isoList.map((e) => e.id).toSet(), list.map((e) => e.id).toSet());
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

  group('单版本覆盖设置', () {
    test('本版本覆盖 JVM 头尾 / 内存 / 窗口 / 游戏参数，其余版本继承全局', () {
      final s = LauncherStore('launcher.json');
      s.maxMemoryMb = 4096;
      s.width = 1280;
      s.jvmArgsHead = '-DglobalHead=1';
      s.jvmArgsTail = '-Xss1M';
      s.gameArgs = '--global';

      final o = s.overrideFor('demo');
      o.maxMemoryMb = 8192;
      o.width = 1920;
      o.jvmArgsHead = '-DlocalHead=1';
      o.jvmArgsTail = '-XX:+UseG1GC';
      o.gameArgs = '--local';

      final local = s.toSettings('demo', 'java.exe');
      expect(local.maxMemoryMb, 8192);
      expect(local.width, 1920);
      expect(local.height, 720);
      expect(local.jvmArgsHead, ['-DlocalHead=1']);
      expect(local.jvmArgs, ['-XX:+UseG1GC']);
      expect(local.gameArgs, ['--local']);

      final other = s.toSettings('other', 'java.exe');
      expect(other.maxMemoryMb, 4096);
      expect(other.jvmArgsHead, ['-DglobalHead=1']);
      expect(other.jvmArgs, ['-Xss1M']);
      expect(other.gameArgs, ['--global']);
    });

    test('老配置 jvmArgs 自动迁移为 JVM 参数尾', () {
      final tmp = Directory.systemTemp.createTempSync('mc_store_jvm_old');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      File('${tmp.path}${Platform.pathSeparator}launcher.json')
          .writeAsStringSync(jsonEncode({'jvmArgs': '-Xss2M'}));
      final s = LauncherStore.load(tmp.path);
      expect(s.jvmArgsTail, '-Xss2M');
      expect(s.toSettings('any', 'java.exe').jvmArgs, ['-Xss2M']);
    });

    test('启动前命令支持全局与实例覆盖', () {
      final s = LauncherStore('launcher.json');
      s.preLaunchCommand = 'echo global';
      s.preLaunchWait = false;
      expect(s.preLaunchCommandFor('x'), 'echo global');
      expect(s.preLaunchWaitFor('x'), isFalse);

      s.overrideFor('x')
        ..preLaunchCommand = 'echo local'
        ..preLaunchWait = true;
      expect(s.preLaunchCommandFor('x'), 'echo local');
      expect(s.preLaunchWaitFor('x'), isTrue);
      expect(s.preLaunchCommandFor('y'), 'echo global');
    });
  });

  group('版本隔离（对齐 PCL 五档）', () {
    InstanceInfo makeInst({
      required String loader,
      required String type,
      bool isolatedMods = false,
    }) => InstanceInfo(
      id: 'demo',
      dir: 'D:/mc/.minecraft/versions/demo',
      jsonPath: 'D:/mc/.minecraft/versions/demo/demo.json',
      mcVersion: '1.20.1',
      loader: loader,
      loaderVersion: '',
      type: type,
      javaMajor: 0,
      hasClientJar: true,
      hasAssetIndex: true,
      missingLibraries: 0,
      totalLibraries: 0,
      modsEnabled: 0,
      modsDisabled: 0,
      sizeBytes: 0,
      lastModified: null,
      isolatedMods: isolatedMods,
    );

    test('默认档同 PCL：可安装 Mod 的版本隔离，原版不隔离', () {
      final modded = makeInst(loader: 'Forge', type: 'release');
      final vanilla = makeInst(loader: 'vanilla', type: 'release');
      // 不再看磁盘上有没有 mods：加载器版本一律隔离（PCL 默认档）。
      expect(shouldIsolateVersion(modded, kIsolationAuto), isTrue);
      expect(shouldIsolateVersion(vanilla, kIsolationAuto), isFalse);
      expect(
        modsDirFor('D:/mc/.minecraft', modded),
        'D:/mc/.minecraft${Platform.pathSeparator}versions'
        '${Platform.pathSeparator}demo${Platform.pathSeparator}mods',
      );
      expect(
        modsDirFor('D:/mc/.minecraft', vanilla),
        'D:/mc/.minecraft${Platform.pathSeparator}mods',
      );
    });

    test('自包含整合包包根不隔离：mods 与游戏目录都留在包根', () {
      final modded = makeInst(loader: 'Forge', type: 'release');
      const root = 'D:/MC 汉化启动器/installed/某整合包';
      expect(isStandardMinecraftRoot(root), isFalse);
      expect(isStandardMinecraftRoot('D:/PCL2/.minecraft'), isTrue);
      // 纯规则上仍判为可隔离，但包根是独立游戏根，不能真隔离。
      expect(shouldIsolateVersion(modded, kIsolationAuto), isTrue);
      expect(effectiveIsolation(root, modded, kIsolationAuto), isFalse);
      expect(modsDirFor(root, modded), '$root${Platform.pathSeparator}mods');
      expect(gameDirectoryFor(root, modded, kIsolationAuto), root);
      expect(
        modsDirFor(root, modded, isolation: kIsolationAll),
        '$root${Platform.pathSeparator}mods',
      );
    });

    test('自包含整合包安装与扫描统一落到包根 mods，不落到 .minecraft/versions/<内部id>', () {
      const packRoot =
          'D:/mc/.minecraft/versions/亡者之路 DeceasedCraft 5.11.22 联机包';
      const innerId = '1.20.1-forge-47.4.10';
      final inst = InstanceInfo(
        id: innerId,
        dir: '$packRoot/versions/$innerId',
        jsonPath: '$packRoot/versions/$innerId/$innerId.json',
        root: packRoot,
        mcVersion: '1.20.1',
        loader: 'Forge',
        loaderVersion: '47.4.10',
        type: 'release',
        javaMajor: 17,
        hasClientJar: true,
        hasAssetIndex: true,
        missingLibraries: 0,
        totalLibraries: 0,
        modsEnabled: 418,
        modsDisabled: 0,
        sizeBytes: 0,
        lastModified: null,
        isolatedMods: false,
      );
      final sep = Platform.pathSeparator;
      // 安装与列表扫描都走 instanceModsDir → 包根 mods。
      expect(instanceModsDir(inst), '$packRoot${sep}mods');
      // 旧口径误把全局 .minecraft 当首参会得到另一个目录，这正是外部 Mod
      // “装完不生效”的原因。
      expect(
        modsDirFor('D:/mc/.minecraft', inst),
        'D:/mc/.minecraft${sep}versions$sep$innerId${sep}mods',
      );
      expect(
        instanceModsDir(inst),
        isNot(modsDirFor('D:/mc/.minecraft', inst)),
      );
    });

    test('五档模式分别命中可装 Mod / 非正式版', () {
      final modded = makeInst(loader: 'Forge', type: 'release');
      final vanilla = makeInst(loader: 'vanilla', type: 'release');
      final snapshot = makeInst(loader: 'vanilla', type: 'snapshot');
      expect(shouldIsolateVersion(vanilla, kIsolationOff), isFalse);
      expect(shouldIsolateVersion(vanilla, kIsolationAll), isTrue);
      expect(shouldIsolateVersion(modded, kIsolationModded), isTrue);
      expect(shouldIsolateVersion(vanilla, kIsolationModded), isFalse);
      expect(shouldIsolateVersion(snapshot, kIsolationSnapshot), isTrue);
      expect(shouldIsolateVersion(modded, kIsolationSnapshot), isFalse);
      expect(shouldIsolateVersion(snapshot, kIsolationBoth), isTrue);
      expect(shouldIsolateVersion(modded, kIsolationBoth), isTrue);
      expect(shouldIsolateVersion(vanilla, kIsolationBoth), isFalse);
      expect(
        gameDirectoryFor('D:/mc/.minecraft', modded, kIsolationModded),
        'D:/mc/.minecraft/versions/demo',
      );
    });

    test('全局与单版本隔离模式可持久化并覆盖', () {
      final tmp = Directory.systemTemp.createTempSync('mc_store_isolation');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final s = LauncherStore(
        '${tmp.path}${Platform.pathSeparator}launcher.json',
      );
      s.versionIsolation = kIsolationModded;
      s.overrideFor('demo').versionIsolation = kIsolationAll;
      s.save();

      final loaded = LauncherStore.load(tmp.path);
      expect(loaded.versionIsolation, kIsolationModded);
      expect(loaded.isolationFor('demo'), kIsolationAll);
      expect(loaded.isolationFor('other'), kIsolationModded);
    });

    test('gameDirectory 进入启动计划的工作目录', () {
      final tmp = Directory.systemTemp.createTempSync('mc_game_dir_test');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final sep = Platform.pathSeparator;
      final id = 'demo';
      final dir = Directory('${tmp.path}${sep}versions$sep$id')
        ..createSync(recursive: true);
      File('${dir.path}$sep$id.json').writeAsStringSync(
        jsonEncode({'id': id, 'mainClass': 'net.minecraft.client.main.Main'}),
      );
      final plan = buildLaunchPlan(
        LaunchSettings(
          minecraftDir: tmp.path,
          versionId: id,
          javaPath: 'java',
          gameDirectory: dir.path,
        ),
        checkFiles: false,
      );
      expect(plan.workingDir, dir.path);
    });
  });

  group('资源索引后台更新', () {
    test('三态策略：关闭永不检查 / 总是每次检查 / 每天一次', () {
      final now = DateTime(2026, 11, 27, 22);
      expect(shouldCheckAssetIndex(kAssetIndexNever, null, now), isFalse);
      expect(
        shouldCheckAssetIndex(kAssetIndexAlways, assetIndexDayKey(now), now),
        isTrue,
      );
      expect(shouldCheckAssetIndex(kAssetIndexDaily, null, now), isTrue);
      expect(
        shouldCheckAssetIndex(kAssetIndexDaily, assetIndexDayKey(now), now),
        isFalse,
      );
      expect(
        shouldCheckAssetIndex(kAssetIndexDaily, '2026-11-26', now),
        isTrue,
      );
    });

    test('策略与检查日期随 launcher.json 往返保存', () {
      final tmp = Directory.systemTemp.createTempSync('mc_ai_store');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final s = LauncherStore.load(tmp.path);
      expect(s.assetIndexPolicy, kAssetIndexDaily);
      s.assetIndexPolicy = kAssetIndexNever;
      s.assetIndexCheckedAt['1.20.1'] = '2026-11-27';
      s.save();

      final back = LauncherStore.load(tmp.path);
      expect(back.assetIndexPolicy, kAssetIndexNever);
      expect(back.assetIndexCheckedAt['1.20.1'], '2026-11-27');
    });

    test('无下载地址的版本直接跳过后台更新，且不动本地文件', () async {
      final tmp = Directory.systemTemp.createTempSync('mc_ai_skip');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final sep = Platform.pathSeparator;
      final id = 'plain';
      final vdir = Directory('${tmp.path}${sep}versions$sep$id')
        ..createSync(recursive: true);
      File('${vdir.path}$sep$id.json').writeAsStringSync(
        jsonEncode({
          'id': id,
          'mainClass': 'net.minecraft.client.main.Main',
          'assets': '1.20',
        }),
      );

      final r = await refreshAssetIndexInBackground(tmp.path, id);
      expect(r.updated, isFalse);
      expect(r.detail, contains('没有资源索引下载地址'));
    });
  });
}
