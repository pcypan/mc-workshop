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

  group('留空即跟随安装目录', () {
    test('字段留空时取值按当前安装目录现算，换目录自动跟随', () {
      final cfg = newCfg();
      expect(cfg.resourceDownloadRoot(fakeInstall), '$fakeInstall${sep}downloads');
      expect(cfg.modpackDownloadRoot(fakeInstall), '$fakeInstall${sep}modpacks');
      expect(
        cfg.modpackInstallRoot(fakeInstall),
        '$fakeInstall$sep.minecraft${sep}versions',
      );
      // 同一份配置换到别的安装根，取值跟着变，配置本身不动。
      const other = 'D:/other-app';
      expect(cfg.resourceDownloadRoot(other), 'D:/other-app${sep}downloads');
      expect(cfg.modpackDownloadRoot(other), 'D:/other-app${sep}modpacks');
      expect(cfg.modpackInstallRoot(other), 'D:/other-app$sep.minecraft${sep}versions');
      expect(cfg.resourceDownloadDir, isEmpty);
      expect(cfg.modpackDownloadDir, isEmpty);
      expect(cfg.modpackInstallDir, isEmpty);
    });

    test('玩家改过的路径优先，不再跟随安装目录', () {
      final cfg = newCfg()
        ..resourceDownloadDir = 'D:/my-downloads'
        ..modpackDownloadDir = 'D:/my-packs'
        ..modpackInstallDir = 'D:/my-installed';
      expect(cfg.resourceDownloadRoot(fakeInstall), 'D:/my-downloads');
      expect(cfg.modpackDownloadRoot(fakeInstall), 'D:/my-packs');
      expect(cfg.modpackInstallRoot(fakeInstall), 'D:/my-installed');
    });

    test('游戏中心留空时回落游戏根，配置里不落绝对路径', () {
      final cfg = newCfg();
      expect(cfg.gameCenterRoot('${tmp.path}${sep}mc'), '${tmp.path}${sep}mc');
      expect(cfg.gameCenterDownloadDir, isEmpty);
    });

    test('空配置保存重载后仍为空，下次取值继续跟随', () {
      final cfg = AppConfig(dataDir: tmp.path);
      expect(cfg.saveConfig(), isTrue);
      final reloaded = AppConfig.loadFrom(tmp.path);
      expect(reloaded.resourceDownloadDir, isEmpty);
      expect(reloaded.modpackDownloadDir, isEmpty);
      expect(reloaded.modpackInstallDir, isEmpty);
      expect(
        reloaded.modpackInstallRoot(fakeInstall),
        '$fakeInstall$sep.minecraft${sep}versions',
      );
    });
  });

  group('把已物化的默认路径还原成留空', () {
    test('等于当前安装根推导默认值的四项被清空，取值不变', () {
      final cfg = newCfg()
        ..resourceDownloadDir = '$fakeInstall${sep}downloads'
        ..modpackDownloadDir = '$fakeInstall${sep}modpacks'
        ..modpackInstallDir = '$fakeInstall$sep.minecraft${sep}versions'
        ..gameCenterDownloadDir = '$fakeInstall$sep.minecraft';
      expect(cfg.dropMaterializedDefaults(installDir: fakeInstall), 4);
      expect(cfg.resourceDownloadDir, isEmpty);
      expect(cfg.modpackDownloadDir, isEmpty);
      expect(cfg.modpackInstallDir, isEmpty);
      expect(cfg.gameCenterDownloadDir, isEmpty);
      // 清空只是换回「现算」，实际落点一模一样。
      expect(cfg.resourceDownloadRoot(fakeInstall), '$fakeInstall${sep}downloads');
      expect(
        cfg.modpackInstallRoot(fakeInstall),
        '$fakeInstall$sep.minecraft${sep}versions',
      );
      // 幂等。
      expect(cfg.dropMaterializedDefaults(installDir: fakeInstall), 0);
    });

    test('指向另一个还留着本程序的安装根时也清空（换目录场景）', () {
      final oldRoot = '${tmp.path}${sep}old-app';
      Directory(oldRoot).createSync(recursive: true);
      File('$oldRoot${sep}mc_localizer_flutter.exe').writeAsStringSync('x');
      final cfg = newCfg()
        ..resourceDownloadDir = '$oldRoot${sep}downloads'
        ..modpackInstallDir = '$oldRoot$sep.minecraft${sep}versions';
      expect(cfg.dropMaterializedDefaults(installDir: fakeInstall), 2);
      expect(cfg.resourceDownloadRoot(fakeInstall), '$fakeInstall${sep}downloads');
      expect(
        cfg.modpackInstallRoot(fakeInstall),
        '$fakeInstall$sep.minecraft${sep}versions',
      );
    });

    test('玩家自选目录与形似目录不动', () {
      final cfg = newCfg()
        ..resourceDownloadDir = 'E:/my-downloads'
        ..modpackDownloadDir = '$fakeInstall${sep}modpacks-extra'
        ..modpackInstallDir = 'F:/games$sep.minecraft${sep}versions';
      expect(cfg.dropMaterializedDefaults(installDir: 'G:/other-app'), 0);
      expect(cfg.resourceDownloadDir, 'E:/my-downloads');
      expect(cfg.modpackDownloadDir, '$fakeInstall${sep}modpacks-extra');
      expect(cfg.modpackInstallDir, 'F:/games$sep.minecraft${sep}versions');
    });

    test('游戏中心等于探测到的游戏根时清空', () {
      final cfg = newCfg()
        ..gameCenterDownloadDir = 'D:/pcl/.minecraft'
        ..resourceDownloadDir = 'E:/keep-me';
      expect(
        cfg.dropMaterializedDefaults(
          installDir: fakeInstall,
          gameDir: 'D:/pcl/.minecraft',
        ),
        1,
      );
      expect(cfg.gameCenterDownloadDir, isEmpty);
      expect(cfg.resourceDownloadDir, 'E:/keep-me');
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

    test('留空不迁移，取值交给默认值', () {
      final cfg = newCfg();
      expect(cfg.migrateLegacyModpackInstallDir(fakeInstall), isFalse);
      expect(cfg.modpackInstallDir, isEmpty);
      expect(
        cfg.modpackInstallRoot(fakeInstall),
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

    test('normalizeInstallPaths：先 relocate 再 drop，顺序依赖成立', () {
      final newRoot = 'D:${sep}MCWorkshop';
      // 旧品牌根下的「物化默认值」：relocate 改成当前根后，drop 应能清空。
      final cfg = newCfg()
        ..resourceDownloadDir = 'D:${sep}MC 模组工坊${sep}downloads'
        ..modpackInstallDir =
            'D:${sep}MC 模组工坊$sep.minecraft${sep}versions';
      final r = cfg.normalizeInstallPaths(installDir: newRoot);
      expect(r.relocated, 2, reason: '两步都做了：先搬旧根');
      expect(r.dropped, 2, reason: '搬到当前根后认出是默认值，清空');
      expect(r.changed, isTrue);
      expect(cfg.resourceDownloadDir, isEmpty, reason: '彻底回到留空=跟随');
      expect(cfg.modpackInstallDir, isEmpty);
    });

    test('normalizeInstallPaths 与分别调用两步等价', () {
      final newRoot = 'D:${sep}MCWorkshop';
      final a = newCfg()
        ..resourceDownloadDir = 'D:${sep}MC 模组工坊${sep}downloads'
        ..modpackInstallDir =
            'D:${sep}MC 模组工坊$sep.minecraft${sep}versions';
      final b = newCfg()
        ..resourceDownloadDir = 'D:${sep}MC 模组工坊${sep}downloads'
        ..modpackInstallDir =
            'D:${sep}MC 模组工坊$sep.minecraft${sep}versions';
      a.normalizeInstallPaths(installDir: newRoot);
      b.relocateLegacyRootPaths(newRoot);
      b.dropMaterializedDefaults(installDir: newRoot);
      expect(a.resourceDownloadDir, b.resourceDownloadDir);
      expect(a.modpackInstallDir, b.modpackInstallDir);
    });
  });

  group('gameCenterDirSuspect：误填探测要跨盘有效', () {
    /// 造一个「像游戏根」的目录：内部有 versions。
    String makeRoot(String name) {
      final p = '${tmp.path}$sep$name';
      Directory('$p${sep}versions').createSync(recursive: true);
      return p;
    }

    test('值下面就有 .minecraft：安装目录在别的盘也照样提示', () {
      final parent = '${tmp.path}${sep}MC';
      final root = '$parent$sep.minecraft';
      Directory('$root${sep}versions').createSync(recursive: true);
      // installDir 故意给到另一个盘：旧实现「建议值必须同盘」会直接返回 null，
      // 于是「C 盘装程序、D 盘放游戏」这类最常见的误填永远得不到提示。
      final suspect = AppConfig.gameCenterDirSuspect(
        parent,
        'D:/somewhere-else/app',
      );
      expect(suspect, root);
    });

    test('值穿过了 .minecraft：截到该段为止', () {
      final root = makeRoot('.minecraft');
      final wrong = '$root${sep}saves';
      expect(AppConfig.gameCenterDirSuspect(wrong, fakeInstall), root);
    });

    test('空壳 .minecraft 不当成游戏根，不误导用户', () {
      final parent = '${tmp.path}$sep空壳';
      Directory('$parent$sep.minecraft').createSync(recursive: true);
      expect(
        AppConfig.gameCenterDirSuspect(parent, 'D:/no-such-install'),
        isNull,
      );
    });

    test('已经是游戏根就不再提示', () {
      final root = makeRoot('.minecraft');
      expect(AppConfig.gameCenterDirSuspect(root, fakeInstall), isNull);
    });
  });
}
