/// 游戏实例 → 整合包导出回归测试（纯 Dart，用临时目录）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/game_instance_pack.dart';
import 'package:mc_localizer_flutter/core/game_instance_pack.dart'
    show kInstancePackAutoDirs;
import 'package:mc_localizer_flutter/core/modpack.dart'
    show mrpackIndex;
import 'package:mc_localizer_flutter/core/modpack_share.dart'
    show ShareManifest, shareManifestName;
import 'package:mc_localizer_flutter/launcher/instance.dart'
    show resourceDirForId, resourceDirForPacking;

void main() {
  late Directory tmp;
  late String modsDir;
  late String outPath;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('instance_pack_test');
    modsDir = '${tmp.path}${Platform.pathSeparator}mods';
    Directory(modsDir).createSync(recursive: true);
    File('$modsDir${Platform.pathSeparator}jei.jar')
        .writeAsBytesSync(List<int>.filled(100, 1));
    outPath = '${tmp.path}${Platform.pathSeparator}out.mrpack';
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<InstancePackResult> pack({
    String configDir = '',
    String resourcePacksDir = '',
    String shaderPacksDir = '',
    String savesDir = '',
    InstancePackOptions options = const InstancePackOptions(),
  }) =>
      exportGameInstancePack(
        modsDir: modsDir,
        outputPath: outPath,
        name: '测试实例',
        packVersion: '1.0.0',
        mcVersion: '1.20.1',
        loader: 'neoforge',
        configDir: configDir,
        resourcePacksDir: resourcePacksDir,
        shaderPacksDir: shaderPacksDir,
        savesDir: savesDir,
        options: options,
      );

  Map<String, dynamic> readIndex() {
    final archive = ZipDecoder().decodeBytes(File(outPath).readAsBytesSync());
    final entry = archive.files.firstWhere((f) => f.name == mrpackIndex);
    return jsonDecode(utf8.decode(entry.content as List<int>))
        as Map<String, dynamic>;
  }

  Set<String> zipNames() => ZipDecoder()
      .decodeBytes(File(outPath).readAsBytesSync())
      .files
      .map((f) => f.name)
      .toSet();

  test('空 mods 目录 / 不存在目录报错', () async {
    final missing = await exportGameInstancePack(
      modsDir: '${tmp.path}${Platform.pathSeparator}nope',
      outputPath: outPath,
      name: 'x',
      packVersion: '1',
      mcVersion: '1.20.1',
      loader: 'forge',
    );
    expect(missing.ok, isFalse);
    expect(missing.message, contains('找不到 mods'));

    final empty = Directory('${tmp.path}${Platform.pathSeparator}empty')
      ..createSync();
    final e = await exportGameInstancePack(
      modsDir: empty.path,
      outputPath: outPath,
      name: 'x',
      packVersion: '1',
      mcVersion: '1.20.1',
      loader: 'forge',
    );
    expect(e.ok, isFalse);
    expect(e.message, contains('没有可导出的'));
  });

  test('生成标准 mrpack：索引 / 私有清单 / overrides mods', () async {
    final r = await pack();
    expect(r.ok, isTrue, reason: r.message);
    expect(r.modCount, 1);
    expect(File(outPath).existsSync(), isTrue);

    final names = zipNames();
    expect(names, contains(mrpackIndex));
    expect(names, contains(shareManifestName));
    expect(names, contains('overrides/mods/jei.jar'));

    final idx = readIndex();
    expect(idx['formatVersion'], 1);
    expect(idx['game'], 'minecraft');
    expect(idx['name'], '测试实例');
    expect(idx['versionId'], '1.0.0');
    expect((idx['files'] as List).isEmpty, isTrue);
    final deps = idx['dependencies'] as Map<String, dynamic>;
    // 必须写真实 MC 版本：写成 '*' 会让安装器无法定位版本（本工具会直接抛错）。
    expect(deps['minecraft'], '1.20.1');
    // 未提供 loaderVersion 时不写 loader 键，避免写一个查不到的版本号。
    expect(deps.containsKey('neoforge'), isFalse);
    expect(deps.containsKey('forge'), isFalse);
  });

  test('dependencies 写入真实 MC 版本与加载器版本', () async {
    final r = await exportGameInstancePack(
      modsDir: modsDir,
      outputPath: outPath,
      name: 'x',
      packVersion: '1',
      mcVersion: '1.21.1',
      loader: 'NeoForge',
      loaderVersion: '21.1.19',
    );
    expect(r.ok, isTrue, reason: r.message);
    final deps = readIndex()['dependencies'] as Map<String, dynamic>;
    expect(deps['minecraft'], '1.21.1');
    expect(deps['neoforge'], '21.1.19');
  });

  test('loader 映射：forge / fabric / quilt / vanilla', () async {
    for (final entry in {
      'forge': 'forge',
      'fabric': 'fabric-loader',
      'quilt': 'quilt-loader',
      'vanilla': null,
    }.entries) {
      final r = await exportGameInstancePack(
        modsDir: modsDir,
        outputPath: outPath,
        name: 'x',
        packVersion: '1',
        mcVersion: '1.20.1',
        loader: entry.key,
      );
      expect(r.ok, isTrue, reason: r.message);
      final deps = readIndex()['dependencies'] as Map<String, dynamic>;
      expect(deps['minecraft'], '1.20.1');
      if (entry.value == null) {
        expect(deps.length, 1); // 只有 minecraft
      } else {
        // 没传 loaderVersion 时不写该键（写 '*' 反而会让安装器找不到版本）。
        expect(deps.containsKey(entry.value), isFalse);
      }
    }
  });

  test('可选目录按开关包含，默认不带存档', () async {
    final cfg = '${tmp.path}${Platform.pathSeparator}config'
        '${Platform.pathSeparator}options.txt';
    File(cfg).createSync(recursive: true);
    File(cfg).writeAsStringSync('fov:70');
    final rp = '${tmp.path}${Platform.pathSeparator}resourcepacks'
        '${Platform.pathSeparator}pack.zip';
    File(rp).createSync(recursive: true);
    final sp = '${tmp.path}${Platform.pathSeparator}shaderpacks'
        '${Platform.pathSeparator}s.zip';
    File(sp).createSync(recursive: true);
    final saves = '${tmp.path}${Platform.pathSeparator}saves'
        '${Platform.pathSeparator}world'
        '${Platform.pathSeparator}level.dat';
    File(saves).createSync(recursive: true);
    final args = (
      configDir: '${tmp.path}${Platform.pathSeparator}config',
      resourcePacksDir: '${tmp.path}${Platform.pathSeparator}resourcepacks',
      shaderPacksDir: '${tmp.path}${Platform.pathSeparator}shaderpacks',
      savesDir: '${tmp.path}${Platform.pathSeparator}saves',
    );

    // 默认：只带 mods + config（options 默认 includeConfig=true）。
    final def = await pack(
      configDir: args.configDir,
      resourcePacksDir: args.resourcePacksDir,
      shaderPacksDir: args.shaderPacksDir,
      savesDir: args.savesDir,
    );
    expect(def.ok, isTrue);
    var names = zipNames();
    expect(names, contains('overrides/config/options.txt'));
    expect(names, isNot(contains('overrides/saves/world/level.dat')));

    // 全开：带资源包 / 光影 / 存档。
    final all = await pack(
      configDir: args.configDir,
      resourcePacksDir: args.resourcePacksDir,
      shaderPacksDir: args.shaderPacksDir,
      savesDir: args.savesDir,
      options: const InstancePackOptions(
        includeResourcePacks: true,
        includeShaderPacks: true,
        includeSaves: true,
      ),
    );
    expect(all.ok, isTrue);
    names = zipNames();
    expect(names, contains('overrides/resourcepacks/pack.zip'));
    expect(names, contains('overrides/shaderpacks/s.zip'));
    expect(names, contains('overrides/saves/world/level.dat'));
  });

  test('子目录 mod 保留相对路径；禁用 mod 一并打包', () async {
    final sub = Directory('$modsDir${Platform.pathSeparator}sub')..createSync();
    File('${sub.path}${Platform.pathSeparator}foo.jar')
        .writeAsBytesSync(List<int>.filled(10, 3));
    File('$modsDir${Platform.pathSeparator}disabled.jar.disabled')
        .writeAsBytesSync(List<int>.filled(10, 4));
    // 点文件不应进包
    File('$modsDir${Platform.pathSeparator}.DS_Store')
        .writeAsBytesSync(List<int>.filled(1, 0));

    final r = await pack();
    expect(r.ok, isTrue);
    expect(r.modCount, 3);
    final names = zipNames();
    expect(names, contains('overrides/mods/sub/foo.jar'));
    expect(names, contains('overrides/mods/disabled.jar.disabled'));
    expect(names, isNot(contains('overrides/mods/.DS_Store')));

    final archive = ZipDecoder().decodeBytes(File(outPath).readAsBytesSync());
    final m = archive.files.firstWhere((f) => f.name == shareManifestName);
    final manifest = ShareManifest.fromJson(
      jsonDecode(utf8.decode(m.content as List<int>)) as Map<String, dynamic>,
    );
    expect(manifest.files.map((f) => f.path), contains('sub/foo.jar'));
    expect(manifest.mcVersion, '1.20.1');
  });

  test('进度回调被触发且包含阶段', () async {
    final phases = <String>[];
    final r = await exportGameInstancePack(
      modsDir: modsDir,
      outputPath: outPath,
      name: 'x',
      packVersion: '1',
      mcVersion: '1.20.1',
      loader: 'fabric',
      progressCb: (done, total, phase) => phases.add(phase),
    );
    expect(r.ok, isTrue);
    expect(phases, isNotEmpty);
    expect(phases.any((p) => p.contains('Mod')), isTrue);
    expect(phases.last, contains('写入'));
  });

  group('打包目录解析口径（解压即玩整合包回归）', () {
    late Directory mc;
    late String versionId;
    final sep = Platform.pathSeparator;

    setUp(() {
      mc = Directory.systemTemp.createTempSync('pack_dir_test');
      versionId = '1.21.1-NeoForge_2.1.1.19';
      Directory('${mc.path}${sep}versions$sep$versionId')
          .createSync(recursive: true);
    });

    tearDown(() {
      try {
        mc.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('版本目录存在但 mods 子目录不存在 → 回退游戏根目录', () {
      final global = '${mc.path}${sep}mods';
      Directory(global).createSync();
      expect(resourceDirForPacking(mc.path, versionId, 'mods'), global);
      // 下载口径会在这种场景下误指向空的版本目录，差异必须保留。
      expect(resourceDirForId(mc.path, versionId, 'mods'), isNot(global));
    });

    test('版本 mods 子目录真实存在 → 用版本隔离目录', () {
      final versionMods =
          '${mc.path}${sep}versions$sep$versionId${sep}mods';
      Directory(versionMods).createSync();
      expect(resourceDirForPacking(mc.path, versionId, 'mods'), versionMods);
    });

    test('解压即玩结构：mods 在包根，按回退口径能成功打包', () async {
      final global = '${mc.path}${sep}mods';
      Directory(global).createSync();
      File('$global${sep}JEI.jar').writeAsBytesSync(List<int>.filled(64, 7));
      final out = '${mc.path}${sep}out.mrpack';
      final r = await exportGameInstancePack(
        modsDir: resourceDirForPacking(mc.path, versionId, 'mods'),
        outputPath: out,
        name: '蛊真人',
        packVersion: '1.0.0',
        mcVersion: '1.21.1',
        loader: 'neoforge',
      );
      expect(r.ok, isTrue);
      final z = ZipDecoder().decodeBytes(File(out).readAsBytesSync());
      expect(
        z.files.any((f) => f.name.contains('overrides/mods/JEI.jar')),
        isTrue,
      );
    });
  });

  group('完整包（解压即玩）', () {
    late Directory mc;
    final sep = Platform.pathSeparator;

    setUp(() {
      mc = Directory.systemTemp.createTempSync('full_pack_test');
      void w(String rel, String content) {
        final f = File('${mc.path}${sep}${rel.replaceAll('/', sep)}');
        f.parent.createSync(recursive: true);
        f.writeAsStringSync(content);
      }

      w('mods/a.jar', 'jar');
      w('config/x.toml', 'cfg');
      w('libraries/lib.jar', 'lib');
      w('versions/1.21.1/1.21.1.json', '{}');
      w('assets/indexes/1.21.1.json', '{}');
      // 以下都应被排除
      w('logs/latest.log', 'log');
      w('crash-reports/crash.txt', 'crash');
      w('screenshots/s.png', 'png');
      w('launcher_accounts.json', '{"accessToken":"secret"}');
      w('servers.dat', 'servers');
      w('mods.zip', 'dup');
      w('saves/world/level.dat', 'save');
    });

    tearDown(() {
      try {
        mc.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('含游戏本体，排除日志 / 账号 / 截图 / 重复备份', () async {
      final out = '${mc.path}${sep}full.zip';
      final r = await exportFullInstancePack(
        instanceRoot: mc.path,
        outputPath: out,
        name: '测试',
        readmeText: '说明',
      );
      expect(r.ok, isTrue, reason: r.message);
      final names = ZipDecoder()
          .decodeBytes(File(out).readAsBytesSync())
          .files
          .map((e) => e.name)
          .toSet();
      expect(names, contains('mods/a.jar'));
      expect(names, contains('config/x.toml'));
      expect(names, contains('libraries/lib.jar'));
      expect(names, contains('versions/1.21.1/1.21.1.json'));
      expect(names, contains('assets/indexes/1.21.1.json'));
      expect(names, contains('README_解压说明.txt'));
      expect(names.any((n) => n.startsWith('logs/')), isFalse);
      expect(names.any((n) => n.startsWith('crash-reports/')), isFalse);
      expect(names.any((n) => n.startsWith('screenshots/')), isFalse);
      expect(names, isNot(contains('launcher_accounts.json')));
      expect(names, isNot(contains('servers.dat')));
      expect(names, isNot(contains('mods.zip')));
      // 默认不含存档
      expect(names.any((n) => n.startsWith('saves/')), isFalse);
    });

    test('嵌套目录下的日志 / 截图 / 崩溃报告同样排除', () async {
      // 真 bug 回归：旧版排除规则只在 depth==0 生效，
      // versions/<id>/logs、screenshots/2026 这类嵌套隐私目录会漏进包。
      final nestedRoot = '${mc.path}${sep}versions${sep}1.21.1';
      void wn(String rel, String content) {
        final f = File('$nestedRoot${sep}${rel.replaceAll('/', sep)}');
        f.parent.createSync(recursive: true);
        f.writeAsStringSync(content);
      }

      wn('logs/debug.log', 'nested log');
      wn('crash-reports/crash-2026.txt', 'nested crash');
      wn('screenshots/2026/shot.png', 'nested shot');
      wn('client.jar', 'client');

      final out = '${mc.path}${sep}full_nested.zip';
      final r = await exportFullInstancePack(
        instanceRoot: mc.path,
        outputPath: out,
        name: 'x',
      );
      expect(r.ok, isTrue, reason: r.message);
      final names = ZipDecoder()
          .decodeBytes(File(out).readAsBytesSync())
          .files
          .map((e) => e.name)
          .toSet();
      expect(names, contains('versions/1.21.1/client.jar'));
      expect(names.any((n) => n.contains('/logs/')), isFalse);
      expect(names.any((n) => n.contains('/crash-reports/')), isFalse);
      expect(names.any((n) => n.contains('/screenshots/')), isFalse);
    });

    test('勾选存档时包含 saves', () async {
      final out = '${mc.path}${sep}full2.zip';
      final r = await exportFullInstancePack(
        instanceRoot: mc.path,
        outputPath: out,
        name: 'x',
        includeSaves: true,
      );
      expect(r.ok, isTrue, reason: r.message);
      final names = ZipDecoder()
          .decodeBytes(File(out).readAsBytesSync())
          .files
          .map((e) => e.name)
          .toSet();
      expect(names.any((n) => n.startsWith('saves/')), isTrue);
    });

    test('实例目录不存在时报错', () async {
      final r = await exportFullInstancePack(
        instanceRoot: '${mc.path}${sep}not_exist',
        outputPath: '${mc.path}${sep}x.zip',
        name: 'x',
      );
      expect(r.ok, isFalse);
    });
  });

  group('整合包数据目录随包携带（回归）', () {
    late String kubeDir;
    late String defCfgDir;

    setUp(() {
      // 传入的是「实例内的子目录根」，其下的相对路径原样进包。
      kubeDir = '${tmp.path}${Platform.pathSeparator}kubejs';
      final scripts =
          '$kubeDir${Platform.pathSeparator}server_scripts';
      File('$scripts${Platform.pathSeparator}story.js')
          .createSync(recursive: true);
      File('$scripts${Platform.pathSeparator}story.js')
          .writeAsStringSync('// 整合包脚本');
      defCfgDir = '${tmp.path}${Platform.pathSeparator}defaultconfigs';
      File('$defCfgDir${Platform.pathSeparator}forge.toml')
          .createSync(recursive: true);
      File('$defCfgDir${Platform.pathSeparator}forge.toml')
          .writeAsStringSync('x = 1');
    });

    test('KubeJS / 默认配置等目录进入 overrides', () async {
      final r = await exportGameInstancePack(
        modsDir: modsDir,
        outputPath: outPath,
        name: 'x',
        packVersion: '1.0.0',
        mcVersion: '1.20.1',
        loader: 'forge',
        extraDirs: {
          'kubejs': kubeDir,
          'defaultconfigs': defCfgDir,
        },
      );
      expect(r.ok, isTrue, reason: r.message);
      final names = zipNames();
      expect(names, contains('overrides/kubejs/server_scripts/story.js'));
      expect(names, contains('overrides/defaultconfigs/forge.toml'));
    });

    test('不存在的附加目录被忽略，不产生空目录条目', () async {
      final r = await exportGameInstancePack(
        modsDir: modsDir,
        outputPath: outPath,
        name: 'x',
        packVersion: '1.0.0',
        mcVersion: '1.20.1',
        loader: 'forge',
        extraDirs: {
          'kubejs': kubeDir,
          'notexist': '${tmp.path}${Platform.pathSeparator}没有这个目录',
        },
      );
      expect(r.ok, isTrue, reason: r.message);
      final names = zipNames();
      expect(names.any((n) => n.startsWith('overrides/notexist')), isFalse);
      expect(names, contains('overrides/kubejs/server_scripts/story.js'));
    });

    test('自动携带目录清单覆盖 KubeJS 与 Forge 默认配置', () {
      expect(kInstancePackAutoDirs, contains('kubejs'));
      expect(kInstancePackAutoDirs, contains('defaultconfigs'));
      expect(kInstancePackAutoDirs, contains('customnpcs'));
      expect(kInstancePackAutoDirs, contains('tacz'));
      // 存档仍由用户勾选决定，不进自动清单。
      expect(kInstancePackAutoDirs, isNot(contains('saves')));
    });

    test('产物不含 modrinth.toml（规范里没有这个文件）', () async {
      final r = await pack();
      expect(r.ok, isTrue, reason: r.message);
      final names = zipNames();
      // mrpack 规范只要求 modrinth.index.json + 可选 overrides/。
      // HMCL / PCL / PrismLauncher / Modrinth App 四方源码搜 modrinth.toml
      // 全部零命中；同名文件在 Modrinth 生态里指单个 mod 项目的发布清单，
      // 与整合包无关，写进去只会误导。
      expect(names, isNot(contains('modrinth.toml')));
      expect(names, contains(mrpackIndex));
    });

    test('进度总数按真实文件数统计（不再是「目录个数」）', () async {
      final cfg = '${tmp.path}${Platform.pathSeparator}config';
      for (var i = 0; i < 3; i++) {
        File('$cfg${Platform.pathSeparator}f$i.txt')
            .createSync(recursive: true);
        File('$cfg${Platform.pathSeparator}f$i.txt').writeAsStringSync('x');
      }
      var lastTotal = 0;
      final r = await exportGameInstancePack(
        modsDir: modsDir,
        outputPath: outPath,
        name: 'x',
        packVersion: '1.0.0',
        mcVersion: '1.20.1',
        loader: 'forge',
        configDir: cfg,
        progressCb: (done, total, phase) => lastTotal = total,
      );
      expect(r.ok, isTrue, reason: r.message);
      // 1 个 mod + 3 个 config 文件 = 4（此前 config 目录只按 1 计）。
      expect(lastTotal, 4);
    });
  });

  // 回归：1.7.25 修复——打包端此前只收 .jar，把整合包放在 mods/ 下的
  // .zip（资源包 / 光影）全丢了。真实证据：DeceasedCraft 官方整合包
  // manifest files[] 共 317 条，实例 mods/ 顶层恰好 317 个 jar+zip，
  // 其中 11 个是 zip。只收 .jar 会让产物比原实例少 11 个文件。
  group('mods 目录收集口径', () {
    test('mods 下的 .zip 资源包必须一起打包', () async {
      File('$modsDir${Platform.pathSeparator}pack.zip')
          .writeAsBytesSync(List<int>.filled(50, 2));
      final r = await pack();
      expect(r.ok, isTrue, reason: r.message);
      final names = zipNames();
      expect(names, contains('overrides/mods/jei.jar'));
      expect(names, contains('overrides/mods/pack.zip'),
          reason: '整合包放在 mods/ 下的 .zip（资源包/光影）不能丢');
    });

    test('.jar.disabled 保留禁用态', () async {
      File('$modsDir${Platform.pathSeparator}off.jar.disabled')
          .writeAsBytesSync(List<int>.filled(30, 3));
      final r = await pack();
      expect(r.ok, isTrue, reason: r.message);
      expect(zipNames(), contains('overrides/mods/off.jar.disabled'));
    });

    test('跳过 .connector 等运行时缓存目录', () async {
      final conn = Directory(
          '$modsDir${Platform.pathSeparator}.connector')
        ..createSync(recursive: true);
      File('${conn.path}${Platform.pathSeparator}cached.jar')
          .writeAsBytesSync(List<int>.filled(10, 4));
      File('${conn.path}${Platform.pathSeparator}cached.jar.input')
          .writeAsStringSync('meta');
      final r = await pack();
      expect(r.ok, isTrue, reason: r.message);
      final names = zipNames();
      expect(names.any((n) => n.contains('.connector')), isFalse,
          reason: '.connector 是 Sinytra Connector 的转换缓存，不该进包');
      expect(names, contains('overrides/mods/jei.jar'));
    });

    test('子目录里的 .zip 也要带上（相对路径保持层级）', () async {
      final sub = Directory('${modsDir}${Platform.pathSeparator}sub')
        ..createSync(recursive: true);
      File('${sub.path}${Platform.pathSeparator}inner.zip')
          .writeAsBytesSync(List<int>.filled(20, 5));
      final r = await pack();
      expect(r.ok, isTrue, reason: r.message);
      expect(zipNames(), contains('overrides/mods/sub/inner.zip'));
    });

    test('普通子目录里的 jar 仍走层级路径', () async {
      final sub = Directory('${modsDir}${Platform.pathSeparator}sub')
        ..createSync(recursive: true);
      File('${sub.path}${Platform.pathSeparator}inner.jar')
          .writeAsBytesSync(List<int>.filled(20, 6));
      final r = await pack();
      expect(r.ok, isTrue, reason: r.message);
      expect(zipNames(), contains('overrides/mods/sub/inner.jar'));
    });

    test('非内容文件（txt / log / 旧备份）不进包', () async {
      File('$modsDir${Platform.pathSeparator}readme.txt')
          .writeAsStringSync('hello');
      File('$modsDir${Platform.pathSeparator}mods.zip')
          .writeAsBytesSync(List<int>.filled(9, 7));
      final r = await pack();
      expect(r.ok, isTrue, reason: r.message);
      final names = zipNames();
      expect(names.any((n) => n.endsWith('readme.txt')), isFalse);
      expect(names.any((n) => n.endsWith('mods.zip')), isFalse);
    });
  });
}
