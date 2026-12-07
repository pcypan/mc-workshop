// 下载默认路径：游戏中心按版本目录、资源获取按安装路径、整合包下载/安装各自可覆盖。
import 'dart:io';

import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/launcher/instance.dart';
import 'package:test/test.dart';

void main() {
  final sep = Platform.pathSeparator;
  late Directory tmp;
  late String fakeInstall;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('download_paths_test');
    fakeInstall = '${tmp.path}${sep}app';
    Directory(fakeInstall).createSync(recursive: true);
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  AppConfig newCfg() => AppConfig(
    dataDir: '${tmp.path}${sep}data',
  );

  test('默认路径落在安装路径下对应子目录', () {
    final cfg = newCfg();
    expect(cfg.resourceDownloadRoot(fakeInstall), '$fakeInstall${sep}downloads');
    expect(cfg.modpackDownloadRoot(fakeInstall), '$fakeInstall${sep}modpacks');
    expect(cfg.modpackInstallRoot(fakeInstall), '$fakeInstall$sep.minecraft${sep}versions');
    expect(AppConfig.appInstallDir(fakeInstall), fakeInstall);
    // PCL 式统一游戏根：安装目录自带的 .minecraft。
    expect(
      AppConfig.defaultMinecraftRoot(fakeInstall),
      '$fakeInstall$sep.minecraft',
    );
  });

  test('玩家自定义根目录优先于默认路径', () {
    final cfg = newCfg()
      ..resourceDownloadDir = 'D:/my-downloads'
      ..modpackDownloadDir = 'D:/my-packs'
      ..modpackInstallDir = 'D:/my-installed';
    expect(cfg.resourceDownloadRoot(fakeInstall), 'D:/my-downloads');
    expect(cfg.modpackDownloadRoot(fakeInstall), 'D:/my-packs');
    expect(cfg.modpackInstallRoot(fakeInstall), 'D:/my-installed');
  });

  test('取不到安装路径时返回空串，不写相对目录', () {
    final cfg = newCfg();
    expect(cfg.resourceDownloadRoot(''), isEmpty);
    expect(cfg.modpackDownloadRoot(''), isEmpty);
    expect(cfg.modpackInstallRoot(''), isEmpty);
  });

  group('首次安装物化默认路径', () {
    test('空配置填成实际路径，四项都非空', () {
      final cfg = newCfg();
      final gameRoot = '${tmp.path}${sep}mc';
      expect(cfg.materializeEmptyDownloadPaths(fakeInstall, gameRoot), 4);
      expect(cfg.gameCenterDownloadDir, gameRoot);
      expect(cfg.resourceDownloadDir, '$fakeInstall${sep}downloads');
      expect(cfg.modpackDownloadDir, '$fakeInstall${sep}modpacks');
      expect(cfg.modpackInstallDir, '$fakeInstall$sep.minecraft${sep}versions');
    });

    test('只填空值，玩家改过的路径不动', () {
      final cfg = newCfg()
        ..gameCenterDownloadDir = 'D:/my-game'
        ..resourceDownloadDir = 'D:/my-downloads';
      expect(
        cfg.materializeEmptyDownloadPaths(fakeInstall, '${tmp.path}${sep}mc'),
        2,
      );
      expect(cfg.gameCenterDownloadDir, 'D:/my-game');
      expect(cfg.resourceDownloadDir, 'D:/my-downloads');
      expect(cfg.modpackDownloadDir, '$fakeInstall${sep}modpacks');
      expect(cfg.modpackInstallDir, '$fakeInstall$sep.minecraft${sep}versions');
    });

    test('重复物化幂等，安装路径取不到时不写相对路径', () {
      final cfg = newCfg();
      expect(cfg.materializeEmptyDownloadPaths(fakeInstall, 'D:/mc'), 4);
      expect(cfg.materializeEmptyDownloadPaths(fakeInstall, 'D:/mc'), 0);

      final cfg2 = newCfg();
      expect(cfg2.materializeEmptyDownloadPaths('', ''), 0);
      expect(cfg2.resourceDownloadDir, isEmpty);
      expect(cfg2.modpackDownloadDir, isEmpty);
      expect(cfg2.modpackInstallDir, isEmpty);
    });

    test('物化后重载保持一致（写入 config.json）', () {
      final cfg = AppConfig(dataDir: tmp.path);
      cfg.materializeEmptyDownloadPaths(fakeInstall, 'D:/mc');
      expect(cfg.saveConfig(), isTrue);

      final reloaded = AppConfig.loadFrom(tmp.path);
      expect(reloaded.gameCenterDownloadDir, 'D:/mc');
      expect(reloaded.resourceDownloadDir, '$fakeInstall${sep}downloads');
      expect(reloaded.modpackDownloadDir, '$fakeInstall${sep}modpacks');
      expect(reloaded.modpackInstallDir, '$fakeInstall$sep.minecraft${sep}versions');
    });
  });

  group('旧版整合包安装路径迁移', () {
    test('旧默认值 <安装目录>/installed 迁到 .minecraft/versions', () {
      final cfg = newCfg()
        ..modpackInstallDir = '$fakeInstall${sep}installed';
      expect(cfg.migrateLegacyModpackInstallDir(fakeInstall), isTrue);
      expect(
        cfg.modpackInstallDir,
        '$fakeInstall$sep.minecraft${sep}versions',
      );
      // 幂等：迁过一次再调不重复改。
      expect(cfg.migrateLegacyModpackInstallDir(fakeInstall), isFalse);
    });

    test('1.7.3～1.7.6 的 .minecraft/installed 也迁到 versions', () {
      final cfg = newCfg()
        ..modpackInstallDir =
            '$fakeInstall$sep.minecraft${sep}installed';
      expect(cfg.migrateLegacyModpackInstallDir(fakeInstall), isTrue);
      expect(
        cfg.modpackInstallDir,
        '$fakeInstall$sep.minecraft${sep}versions',
      );
    });

    test('带尾斜杠 / 大小写差异的旧路径也能命中', () {
      final cfg = newCfg()
        ..modpackInstallDir = '${fakeInstall.toUpperCase()}${sep}installed\\';
      expect(cfg.migrateLegacyModpackInstallDir(fakeInstall), isTrue);
      expect(
        cfg.modpackInstallDir,
        '$fakeInstall$sep.minecraft${sep}versions',
      );
    });

    test('玩家自定义路径绝不迁移', () {
      for (final custom in [
        'D:/my-installed',
        '$fakeInstall${sep}installed-extra',
        '$fakeInstall$sep.minecraft${sep}installed-custom',
      ]) {
        final cfg = newCfg()..modpackInstallDir = custom;
        expect(cfg.migrateLegacyModpackInstallDir(fakeInstall), isFalse,
            reason: '自定义路径 $custom 不应被迁移');
        expect(cfg.modpackInstallDir, custom);
      }
    });

    test('留空不迁移，交给新默认值处理', () {
      final cfg = newCfg();
      expect(cfg.migrateLegacyModpackInstallDir(fakeInstall), isFalse);
      expect(cfg.modpackInstallDir, isEmpty);
      expect(cfg.materializeEmptyDownloadPaths(fakeInstall, 'D:/mc'), greaterThan(0));
      expect(
        cfg.modpackInstallDir,
        '$fakeInstall$sep.minecraft${sep}versions',
      );
    });

    test('迁移后保存重载保持一致', () {
      final cfg = AppConfig(dataDir: tmp.path)
        ..modpackInstallDir = '$fakeInstall${sep}installed';
      expect(cfg.migrateLegacyModpackInstallDir(fakeInstall), isTrue);
      expect(cfg.saveConfig(), isTrue);
      final reloaded = AppConfig.loadFrom(tmp.path);
      expect(
        reloaded.modpackInstallDir,
        '$fakeInstall$sep.minecraft${sep}versions',
      );
    });
  });

  test('四类路径配置保存后重载保持一致', () {
    final cfg = AppConfig(dataDir: tmp.path)
      ..gameCenterDownloadDir = 'D:/game-center'
      ..resourceDownloadDir = 'D:/resource'
      ..modpackDownloadDir = 'D:/packs'
      ..modpackInstallDir = 'D:/installed';
    expect(cfg.saveConfig(), isTrue);

    final reloaded = AppConfig.loadFrom(tmp.path);
    expect(reloaded.gameCenterDownloadDir, 'D:/game-center');
    expect(reloaded.resourceDownloadDir, 'D:/resource');
    expect(reloaded.modpackDownloadDir, 'D:/packs');
    expect(reloaded.modpackInstallDir, 'D:/installed');
  });

  test('游戏中心资源目录优先装进该游戏版本目录', () {
    final mc = '${tmp.path}${sep}mc';
    const id = '1.21.1-fabric';
    final versionDir = '$mc${sep}versions$sep$id';
    Directory(versionDir).createSync(recursive: true);

    expect(
      resourceDirForId(mc, id, AppConfig.resourcePackFolder),
      '$versionDir${sep}resourcepacks',
    );
    expect(
      resourceDirForId(mc, id, AppConfig.shaderFolder),
      '$versionDir${sep}shaderpacks',
    );
  });

  test('游戏中心 mod 下载目标必须等于模组页扫描目录（下载即出现在模组页）', () {
    final mc = '${tmp.path}${sep}mc';
    final actualModsDir = '$mc${sep}mods';
    Directory(actualModsDir).createSync(recursive: true);

    final target = gameInstanceResourceDir(
      mcDir: mc,
      instanceDir: '$mc${sep}versions${sep}fabric-loader-0.20.1-26.1.1',
      isolated: false,
      subFolder: AppConfig.modFolder,
      modsDir: actualModsDir,
    );
    expect(target, actualModsDir,
        reason: '游戏中心下载 mod 必须落到模组页扫描目录，否则「已安装」后模组页看不见');
  });

  test('游戏中心四类资源隔离时统统落到该实例文件夹，与误配的下载根无关', () {
    final mc = '${tmp.path}${sep}mc';
    final instanceDir = '$mc${sep}versions${sep}the-ultimate-fps-engine';
    // 真实事故复现：用户把 gameCenterDownloadDir 填成了资源下载根。
    newCfg().gameCenterDownloadDir = '${tmp.path}${sep}downloads';

    for (final entry in {
      AppConfig.modFolder: 'mods',
      AppConfig.resourcePackFolder: 'resourcepacks',
      AppConfig.shaderFolder: 'shaderpacks',
      AppConfig.dataPackFolder: 'datapacks',
    }.entries) {
      final target = gameInstanceResourceDir(
        mcDir: mc,
        instanceDir: instanceDir,
        isolated: true,
        subFolder: entry.key,
        modsDir: '',
      );
      expect(target, '$instanceDir$sep${entry.value}',
          reason: '隔离实例的 ${entry.key} 必须落在实例目录');
      expect(target, isNot(contains('downloads')));
    }
  });

  test('游戏中心非隔离实例四类资源落到游戏根目录对应文件夹', () {
    final mc = '${tmp.path}${sep}mc';
    for (final sub in [
      AppConfig.modFolder,
      AppConfig.resourcePackFolder,
      AppConfig.shaderFolder,
      AppConfig.dataPackFolder,
    ]) {
      expect(
        gameInstanceResourceDir(
          mcDir: mc,
          instanceDir: '$mc${sep}versions${sep}unused',
          isolated: false,
          subFolder: sub,
          modsDir: '',
        ),
        '$mc$sep$sub',
      );
    }
  });

  test('模组页扫描目录优先于实例目录，且游戏目录为空时不写相对路径', () {
    final mc = '${tmp.path}${sep}mc';
    expect(
      gameInstanceResourceDir(
        mcDir: mc,
        instanceDir: '$mc${sep}versions${sep}x',
        isolated: true,
        subFolder: AppConfig.modFolder,
        modsDir: '$mc${sep}mods',
      ),
      '$mc${sep}mods',
    );
    expect(
      gameInstanceResourceDir(
        mcDir: '',
        instanceDir: '$mc${sep}versions${sep}x',
        isolated: true,
        subFolder: AppConfig.modFolder,
        modsDir: '',
      ),
      isEmpty,
    );
  });

  test('版本目录已存在对应子目录时沿用；版本不存在时回退游戏目录', () {
    final mc = '${tmp.path}${sep}mc';
    const id = '1.20.4-forge';
    final sub = '$mc${sep}versions$sep$id${sep}mods';
    Directory(sub).createSync(recursive: true);
    expect(resourceDirForId(mc, id, AppConfig.modFolder), sub);

    expect(
      resourceDirForId(mc, 'not-installed', AppConfig.modFolder),
      '$mc${sep}mods',
    );
    expect(
      resourceDirForId(mc, '', AppConfig.dataPackFolder),
      '$mc${sep}datapacks',
    );
    expect(resourceDirForId('', id, AppConfig.modFolder), isEmpty);
  });

  group('启动时自动创建默认目录', () {
    test('默认配置创建七个目录，含 PCL 式 .minecraft 游戏根', () {
      final cfg = newCfg();
      final created = cfg.ensureDefaultDownloadDirs(installDir: fakeInstall);
      expect(created, 7);

      for (final sub in [
        '.minecraft',
        '.minecraft${sep}versions',
        'downloads${sep}mods',
        'downloads${sep}resourcepacks',
        'downloads${sep}shaderpacks',
        'downloads${sep}datapacks',
        'modpacks',
      ]) {
        expect(Directory('$fakeInstall$sep$sub').existsSync(), isTrue, reason: sub);
      }
      // 安装目录下不再直接用 versions/ 或 installed/：统一进 .minecraft/versions。
      expect(Directory('$fakeInstall${sep}versions').existsSync(), isFalse);
      expect(Directory('$fakeInstall${sep}installed').existsSync(), isFalse);
    });

    test('重复调用幂等，已存在的目录不计入新建数', () {
      final cfg = newCfg();
      expect(cfg.ensureDefaultDownloadDirs(installDir: fakeInstall), 7);
      expect(cfg.ensureDefaultDownloadDirs(installDir: fakeInstall), 0);
    });

    test('自定义路径时建到自定义位置，不创建旧的默认目录', () {
      final custom = '${tmp.path}${sep}custom';
      final cfg = newCfg()
        ..resourceDownloadDir = custom
        ..modpackDownloadDir = custom
        ..modpackInstallDir = custom;
      // 三个根指向同一目录：四个类型子目录新建，两个根随父目录一起建好，
      // 另加安装目录下的 .minecraft 根，共 5。
      expect(cfg.ensureDefaultDownloadDirs(installDir: fakeInstall), 5);
      expect(Directory('$custom${sep}mods').existsSync(), isTrue);
      expect(Directory('$custom${sep}datapacks').existsSync(), isTrue);
      expect(Directory('$fakeInstall${sep}downloads').existsSync(), isFalse);
    });

    test('相对路径被跳过并给出原因，不会在工作目录乱建', () {
      final cfg = newCfg()
        ..resourceDownloadDir = 'relative-downloads'
        ..modpackDownloadDir = 'relative-packs'
        ..modpackInstallDir = 'relative-installed';
      final errors = <String>[];
      final created = cfg.ensureDefaultDownloadDirs(
        installDir: fakeInstall,
        onError: errors.add,
      );
      // 只有 .minecraft 根落在安装目录下，正常建出来；其余相对路径全跳过。
      expect(created, 1);
      expect(Directory('$fakeInstall$sep.minecraft').existsSync(), isTrue);
      // 四个类型子目录 + 两个根，各给一条跳过原因。
      expect(errors, hasLength(6));
      expect(errors.first, contains('不是绝对路径'));
    });

    test('目标不可写时不抛异常，原因通过回调交给调用方', () {
      final blocker = File('${tmp.path}${sep}blocker');
      blocker.writeAsStringSync('not a directory');
      final cfg = newCfg()..resourceDownloadDir = blocker.path;
      final errors = <String>[];
      expect(
        () => cfg.ensureDefaultDownloadDirs(
          installDir: fakeInstall,
          onError: errors.add,
        ),
        returnsNormally,
      );
      expect(errors, isNotEmpty);
      expect(errors.first, contains('无法创建目录'));
    });
  });

  group('换安装目录后搬迁旧品牌绝对路径', () {
    test('旧根 MC 模组工坊 的下载/安装/输出路径整体搬到新根', () {
      final cfg = newCfg()
        ..resourceDownloadDir = 'D:${sep}MC 模组工坊${sep}downloads'
        ..modpackDownloadDir = 'D:${sep}MC 模组工坊${sep}modpacks'
        ..modpackInstallDir =
            'D:${sep}MC 模组工坊$sep.minecraft${sep}versions'
        ..gameCenterDownloadDir = 'D:${sep}MC 模组工坊$sep.minecraft'
        ..workshopOutputDir =
            'D:${sep}MC 模组工坊${sep}userdata${sep}workshop$sep包.zip';
      final newRoot = 'D:${sep}MCWorkshop';
      expect(cfg.relocateLegacyRootPaths(newRoot), 5);
      expect(cfg.resourceDownloadDir, '$newRoot${sep}downloads');
      expect(cfg.modpackDownloadDir, '$newRoot${sep}modpacks');
      expect(cfg.modpackInstallDir, '$newRoot$sep.minecraft${sep}versions');
      expect(cfg.gameCenterDownloadDir, '$newRoot$sep.minecraft');
      expect(
        cfg.workshopOutputDir,
        '$newRoot${sep}userdata${sep}workshop$sep包.zip',
      );
      // 幂等：已经在当前根下，再跑不改。
      expect(cfg.relocateLegacyRootPaths(newRoot), 0);
    });

    test('玩家自选的其它路径不动，旧品牌名的相似目录不误伤', () {
      final cfg = newCfg()
        ..resourceDownloadDir = 'E:${sep}my-downloads'
        ..modpackDownloadDir = 'D:${sep}MC 模组工坊备份${sep}modpacks'
        ..modpackInstallDir = 'F:${sep}games$sep.minecraft${sep}versions';
      expect(cfg.relocateLegacyRootPaths('D:${sep}MCWorkshop'), 0);
      expect(cfg.resourceDownloadDir, 'E:${sep}my-downloads');
      expect(cfg.modpackDownloadDir, 'D:${sep}MC 模组工坊备份${sep}modpacks');
      expect(cfg.modpackInstallDir, 'F:${sep}games$sep.minecraft${sep}versions');
    });

    test('当前安装根本身带旧品牌名时不做搬迁，避免自我拼接', () {
      final cfg = newCfg()
        ..resourceDownloadDir = 'D:${sep}MC 模组工坊${sep}downloads';
      expect(cfg.relocateLegacyRootPaths('D:${sep}MC 模组工坊'), 0);
      expect(cfg.resourceDownloadDir, 'D:${sep}MC 模组工坊${sep}downloads');
    });

    test('旧品牌名 MC 模组汉化器 同样搬迁；空值不处理', () {
      final cfg = newCfg()
        ..resourceDownloadDir = 'D:${sep}MC 模组汉化器${sep}downloads'
        ..modpackDownloadDir = '';
      expect(cfg.relocateLegacyRootPaths('D:${sep}MCWorkshop'), 1);
      expect(cfg.resourceDownloadDir, 'D:${sep}MCWorkshop${sep}downloads');
      expect(cfg.modpackDownloadDir, isEmpty);
    });
  });
}
