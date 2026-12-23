// 「下载 → 汉化 → 进游戏」一键链路：注入假后端，验证扫描/翻译/导出/应用全闭环。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/one_click_flow.dart';
import 'package:test/test.dart';

void _writeJar(String path, Map<String, String> lang) {
  final archive = Archive();
  final bytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(lang));
  archive.addFile(ArchiveFile('assets/demo/lang/en_us.json', bytes.length, bytes));
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(ZipEncoder().encode(archive));
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('one_click_test'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('一键链路把 Mod 汉化后导出资源包并装进实例、写入 options.txt', () async {
    final sep = Platform.pathSeparator;
    final mods = Directory('${tmp.path}${sep}mods')..createSync(recursive: true);
    final instance = Directory('${tmp.path}${sep}instance')
      ..createSync(recursive: true);
    _writeJar('${mods.path}${sep}demo.jar', {
      'item.demo.stone': 'Stone',
      'item.demo.dirt': 'Dirt',
    });

    Directory('${tmp.path}${sep}data').createSync(recursive: true);
    final cfg = AppConfig(dataDir: '${tmp.path}${sep}data')
      ..useBuiltinGlossary = false; // 避免内置词库预填导致后端不被调用
    final stages = <OneClickStage>[];

    final result = await runOneClickLocalize(
      cfg: cfg,
      modsDir: mods.path,
      instanceDir: instance.path,
      gameVersion: '1.20.4',
      backend: (flat) async => (
        flat.map((k, v) => MapEntry(k, v == 'Stone' ? '石头' : '泥土')),
        const <String>[],
      ),
      onStage: stages.add,
    );

    expect(result.ok, isTrue, reason: result.error);
    expect(result.modCount, 1);
    expect(result.appliedKeys, 2);
    expect(result.packPath, isNotNull);
    expect(result.stage, OneClickStage.done);
    // 阶段顺序：扫描 → 翻译 → 导出 → 应用 → 完成
    expect(stages, [
      OneClickStage.scanning,
      OneClickStage.translating,
      OneClickStage.exporting,
      OneClickStage.applying,
      OneClickStage.done,
    ]);

    // 资源包确实进了实例的 resourcepacks/（文件夹形态：摊开成
    // resourcepacks/mcworkshop_zh/，与整合包安装口径一致）
    final packDir = Directory(result.packPath!);
    expect(packDir.existsSync(), isTrue, reason: '文件夹形态汉化包应存在：${result.packPath}');
    expect(packDir.path.split(sep), contains('resourcepacks'));
    expect(File('${packDir.path}${sep}pack.mcmeta').existsSync(), isTrue);
    expect(
      File('${packDir.path}${sep}assets${sep}demo${sep}lang${sep}zh_cn.json')
          .existsSync(),
      isTrue,
    );

    // options.txt 里写进了启用条目
    final options = File('${instance.path}${sep}options.txt');
    expect(options.existsSync(), isTrue);
    expect(options.readAsStringSync(), contains('resourcePacks:'));
    expect(options.readAsStringSync(), contains('file/'));
    expect(options.readAsStringSync(), contains('file/mcworkshop_zh'));
  });

  test('mods 目录没有可汉化 Mod 时明确失败，不产出资源包', () async {
    final sep = Platform.pathSeparator;
    final empty = Directory('${tmp.path}${sep}empty_mods')
      ..createSync(recursive: true);
    final instance = Directory('${tmp.path}${sep}instance2')
      ..createSync(recursive: true);
    final cfg = AppConfig(dataDir: '${tmp.path}${sep}data2');

    final result = await runOneClickLocalize(
      cfg: cfg,
      modsDir: empty.path,
      instanceDir: instance.path,
      gameVersion: '1.20.4',
      backend: (flat) async => (flat, const <String>[]),
    );

    expect(result.ok, isFalse);
    expect(result.stage, OneClickStage.scanning);
    expect(result.error, contains('没有找到可汉化的 Mod'));
    expect(Directory('${instance.path}${sep}resourcepacks').existsSync(), isFalse);
  });

  test('翻译后端整体失败时链路稳健完成，产出的资源包仍是合法 zip', () async {
    // 引擎约定：翻译失败回填英文原文，不抛错、不中断。链路应照样导出合法包。
    final sep = Platform.pathSeparator;
    final mods = Directory('${tmp.path}${sep}mods3')..createSync(recursive: true);
    final instance = Directory('${tmp.path}${sep}instance3')
      ..createSync(recursive: true);
    _writeJar('${mods.path}${sep}demo.jar', {
      'item.demo.stone': 'Stone',
    });
    final cfg = AppConfig(dataDir: '${tmp.path}${sep}data3')
      ..useBuiltinGlossary = false;

    final result = await runOneClickLocalize(
      cfg: cfg,
      modsDir: mods.path,
      instanceDir: instance.path,
      gameVersion: '1.20.4',
      backend: (flat) async => (flat, const ['后端不可用，保留原文']),
    );

    expect(result.ok, isTrue, reason: result.error);
    expect(result.packPath, isNotNull);
    // 即便没有新译文，导出的包仍是能被 MC 读取的合法资源包（含 pack.mcmeta）。
    // 文件夹形态：packPath 是目录。
    final packDir = Directory(result.packPath!);
    expect(File('${packDir.path}${sep}pack.mcmeta').existsSync(), isTrue);
  });

  test('整合包一键汉化：资源包内置到解包目录 resourcepacks/，不碰游戏实例', () async {
    final sep = Platform.pathSeparator;
    final unpack = Directory('${tmp.path}${sep}unpacked')
      ..createSync(recursive: true);
    final mods = Directory('${unpack.path}${sep}mods')
      ..createSync(recursive: true);
    _writeJar('${mods.path}${sep}demo.jar', {
      'item.demo.stone': 'Stone',
      'item.demo.dirt': 'Dirt',
    });
    final cfg = AppConfig(dataDir: '${tmp.path}${sep}data_mp')
      ..useBuiltinGlossary = false;
    final stages = <ModpackLocalizeStage>[];

    final result = await runModpackOneClickLocalize(
      cfg: cfg,
      unpackDir: unpack.path,
      gameVersion: '1.20.4',
      backend: (flat) async => (
        flat.map((k, v) => MapEntry(k, v == 'Stone' ? '石头' : '泥土')),
        const <String>[],
      ),
      onStage: stages.add,
    );

    expect(result.ok, isTrue, reason: result.error);
    expect(result.modCount, 1);
    expect(result.appliedKeys, 2);
    expect(result.stage, ModpackLocalizeStage.done);
    expect(stages, [
      ModpackLocalizeStage.scanning,
      ModpackLocalizeStage.translating,
      ModpackLocalizeStage.exporting,
      ModpackLocalizeStage.done,
    ]);

    // 资源包内置到解包目录的 resourcepacks/（重打包会一起打进整合包）。
    final packFile = File(result.packPath!);
    expect(packFile.existsSync(), isTrue);
    expect(packFile.path.split(sep), contains('resourcepacks'));
    expect(packFile.path, contains(unpack.path));
    final archive = ZipDecoder().decodeBytes(packFile.readAsBytesSync());
    expect(archive.files.map((f) => f.name), contains('pack.mcmeta'));
    expect(
      archive.files.map((f) => f.name),
      contains('assets/demo/lang/zh_cn.json'),
    );

    // 解包根的 options.txt 被写上启用行（重打包一起带走，第三方装完即中文）。
    final opt = File('${unpack.path}${sep}options.txt');
    expect(opt.existsSync(), isTrue);
    expect(
      opt.readAsStringSync(),
      contains('file/MC汉化启动器_整合包汉化包.zip'),
    );
    // 仍然只动解包副本：阶段序列上面已断言到 done，没有额外写实例的动作。
  });

  test('整合包一键汉化透传逐条进度：onProgress 收到 (done,total) 且最终 done==total',
      () async {
    final sep = Platform.pathSeparator;
    final unpack = Directory('${tmp.path}${sep}unpacked_prog')
      ..createSync(recursive: true);
    final mods = Directory('${unpack.path}${sep}mods')
      ..createSync(recursive: true);
    _writeJar('${mods.path}${sep}demo.jar', {
      'item.demo.stone': 'Stone',
      'item.demo.dirt': 'Dirt',
      'item.demo.grass': 'Grass',
    });
    final cfg = AppConfig(dataDir: '${tmp.path}${sep}data_prog')
      ..useBuiltinGlossary = false;
    final progresses = <(int, int)>[];

    final result = await runModpackOneClickLocalize(
      cfg: cfg,
      unpackDir: unpack.path,
      gameVersion: '1.20.4',
      backend: (flat) async => (
        flat.map((k, v) => MapEntry(k, '译_$v')),
        const <String>[],
      ),
      onProgress: (done, total) => progresses.add((done, total)),
    );

    expect(result.ok, isTrue, reason: result.error);
    expect(result.appliedKeys, 3);
    // 底层按「每个 Mod 完成」回调一次；这里 1 个 Mod → 至少一次 (3,3)。
    expect(progresses, isNotEmpty);
    expect(progresses.last.$1, progresses.last.$2);
    expect(progresses.last.$2, 3);
    // total 全程一致，done 单调不减（进度条不会倒退）。
    expect(progresses.every((p) => p.$2 == 3), isTrue);
    for (var i = 1; i < progresses.length; i++) {
      expect(progresses[i].$1, greaterThanOrEqualTo(progresses[i - 1].$1));
    }
  });

  test('整合包解包目录无 Mod 时明确失败', () async {
    final sep = Platform.pathSeparator;
    final empty = Directory('${tmp.path}${sep}empty_unpack')
      ..createSync(recursive: true);
    final cfg = AppConfig(dataDir: '${tmp.path}${sep}data_mp2')
      ..useBuiltinGlossary = false;
    final result = await runModpackOneClickLocalize(
      cfg: cfg,
      unpackDir: empty.path,
      gameVersion: '1.20.4',
      backend: (flat) async => (flat, const <String>[]),
    );
    expect(result.ok, isFalse);
    expect(result.error, contains('没有可汉化的 Mod'));
  });

  test('应用阶段目标实例目录不存在时，明确失败且不误报成功', () async {
    final sep = Platform.pathSeparator;
    final mods = Directory('${tmp.path}${sep}mods4')..createSync(recursive: true);
    _writeJar('${mods.path}${sep}demo.jar', {
      'item.demo.stone': 'Stone',
    });
    final cfg = AppConfig(dataDir: '${tmp.path}${sep}data4')
      ..useBuiltinGlossary = false;
    final missingInstance = '${tmp.path}${sep}no_such_instance';

    final result = await runOneClickLocalize(
      cfg: cfg,
      modsDir: mods.path,
      instanceDir: missingInstance,
      gameVersion: '1.20.4',
      backend: (flat) async => (flat, const <String>[]),
    );

    expect(result.ok, isFalse);
    expect(result.error, isNotNull);
    expect(result.error, contains('一键汉化过程出错'));
  });

  test('onProgress 透传翻译逐条进度，最终 done 追上 total', () async {
    final sep = Platform.pathSeparator;
    final mods = Directory('${tmp.path}${sep}mods_p')..createSync(recursive: true);
    final instance = Directory('${tmp.path}${sep}inst_p')
      ..createSync(recursive: true);
    _writeJar('${mods.path}${sep}demo.jar', {
      'item.demo.stone': 'Stone',
      'item.demo.dirt': 'Dirt',
      'item.demo.cobble': 'Cobblestone',
    });
    final cfg = AppConfig(dataDir: '${tmp.path}${sep}data_p')
      ..useBuiltinGlossary = false;
    final progress = <(int, int)>[];

    final result = await runOneClickLocalize(
      cfg: cfg,
      modsDir: mods.path,
      instanceDir: instance.path,
      gameVersion: '1.20.4',
      backend: (flat) async => (
        flat.map((k, v) => MapEntry(k, '译:$v')),
        const <String>[],
      ),
      onProgress: (done, total) => progress.add((done, total)),
    );

    expect(result.ok, isTrue, reason: result.error);
    expect(progress, isNotEmpty, reason: '翻译应回调逐条进度');
    final last = progress.last;
    expect(last.$1, last.$2, reason: '最终已完成数应等于总数');
    // done 单调不减
    for (var i = 1; i < progress.length; i++) {
      expect(progress[i].$1, greaterThanOrEqualTo(progress[i - 1].$1));
    }
  });

  test('applyToInstance=false 只导出资源包，不碰实例、不写 options.txt', () async {
    final sep = Platform.pathSeparator;
    final mods = Directory('${tmp.path}${sep}mods_noapply')
      ..createSync(recursive: true);
    final instance = Directory('${tmp.path}${sep}inst_untouched')
      ..createSync(recursive: true);
    _writeJar('${mods.path}${sep}demo.jar', {
      'item.demo.stone': 'Stone',
    });
    final cfg = AppConfig(dataDir: '${tmp.path}${sep}data_noapply')
      ..useBuiltinGlossary = false;

    final result = await runOneClickLocalize(
      cfg: cfg,
      modsDir: mods.path,
      instanceDir: instance.path,
      gameVersion: '1.20.4',
      backend: (flat) async => (
        flat.map((k, v) => MapEntry(k, '译:$v')),
        const <String>[],
      ),
      applyToInstance: false,
    );

    expect(result.ok, isTrue, reason: result.error);
    expect(result.packPath, isNotNull);
    // 资源包已导出（在 data 目录下），但实例里没有 resourcepacks/、没有 options.txt。
    expect(File(result.packPath!).existsSync(), isTrue);
    expect(Directory('${instance.path}${sep}resourcepacks').existsSync(), isFalse);
    expect(File('${instance.path}${sep}options.txt').existsSync(), isFalse);
  });
}
