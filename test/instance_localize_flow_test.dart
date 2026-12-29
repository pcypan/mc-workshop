// 实例汉化核心链路：按勾选范围执行、未勾选项不触碰、实例目录布局扫描。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/modpack_manuals.dart';
import 'package:mc_localizer_flutter/core/one_click_flow.dart';
import 'package:test/test.dart';

void _writeJar(String path, Map<String, List<int>> entries) {
  final archive = Archive();
  entries.forEach((name, bytes) {
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(ZipEncoder().encode(archive));
}

void _writeLangJar(String path, Map<String, String> lang) {
  final bytes = utf8.encode(jsonEncode(lang));
  _writeJar(path, {'assets/demo/lang/en_us.json': bytes});
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('instance_localize'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('只勾选 Mod：生成并启用资源包，不翻译也未改动未勾选的 FTB 任务书', () async {
    final sep = Platform.pathSeparator;
    final instance = Directory('${tmp.path}${sep}instance')
      ..createSync(recursive: true);
    _writeLangJar('${instance.path}${sep}mods${sep}demo.jar', {
      'item.demo.stone': 'Stone',
    });
    final ftbDir = Directory(
      '${instance.path}${sep}config${sep}ftbquests${sep}quests',
    )..createSync(recursive: true);
    final ftbFile = File('${ftbDir.path}${sep}chapters.snbt')
      ..writeAsStringSync(
        '{ title: "Chapter One", description: ["Start here"] }',
      );
    final originalFtb = ftbFile.readAsStringSync();
    final cfg = AppConfig(dataDir: '${tmp.path}${sep}data')
      ..useBuiltinGlossary = false;
    final stages = <InstanceLocalizeStage>[];

    final result = await runInstanceOneClickLocalize(
      cfg: cfg,
      instanceDir: instance.path,
      gameVersion: '1.20.4',
      selection: const InstanceLocalizeSelection.none().copyWith(mods: true),
      backend: (flat) async => (
        flat.map((k, v) => MapEntry(k, v == 'Stone' ? '石头' : '译：$v')),
        const <String>[],
      ),
      onStage: stages.add,
    );

    expect(result.ok, isTrue, reason: result.error);
    expect(result.modCount, 1);
    expect(result.appliedKeys, 1);
    expect(result.manualFtbFiles, 0);
    expect(stages, [
      InstanceLocalizeStage.scanning,
      InstanceLocalizeStage.translating,
      InstanceLocalizeStage.exporting,
      InstanceLocalizeStage.applying,
      InstanceLocalizeStage.done,
    ]);

    final packDir = Directory(result.packPath!);
    expect(packDir.existsSync(), isTrue);
    expect(
      File('${packDir.path}${sep}assets${sep}demo${sep}lang${sep}zh_cn.json')
          .readAsStringSync(),
      contains('石头'),
    );
    final options = File('${instance.path}${sep}options.txt')
        .readAsStringSync();
    expect(options, contains('file/mcworkshop_zh'));
    // 未勾选的 FTB 任务书保持原样，不能被顺带写回。
    expect(ftbFile.readAsStringSync(), originalFtb);
    expect(File('${ftbFile.path}.disabled').existsSync(), isFalse);
  });

  test('只勾选 FTB 任务书：就地写回并留备份，无需生成资源包也不碰 Mod', () async {
    final sep = Platform.pathSeparator;
    final instance = Directory('${tmp.path}${sep}instance_ftb')
      ..createSync(recursive: true);
    _writeLangJar('${instance.path}${sep}mods${sep}demo.jar', {
      'item.demo.stone': 'Stone',
    });
    final ftbDir = Directory(
      '${instance.path}${sep}config${sep}ftbquests${sep}quests',
    )..createSync(recursive: true);
    final ftbFile = File('${ftbDir.path}${sep}chapters.snbt')
      ..writeAsStringSync(
        '{ title: "Chapter One", description: ["Start here"] }',
      );
    final cfg = AppConfig(dataDir: '${tmp.path}${sep}data_ftb')
      ..useBuiltinGlossary = false;
    final stages = <InstanceLocalizeStage>[];

    final result = await runInstanceOneClickLocalize(
      cfg: cfg,
      instanceDir: instance.path,
      gameVersion: '1.20.4',
      selection: const InstanceLocalizeSelection.none().copyWith(
        ftbQuests: true,
      ),
      backend: (flat) async => (
        {for (final e in flat.entries) e.key: '中文：${e.value}'},
        const <String>[],
      ),
      onStage: stages.add,
    );

    expect(result.ok, isTrue, reason: result.error);
    expect(result.modCount, 0);
    expect(result.manualFtbFiles, 1);
    expect(result.manualTexts, greaterThan(0));
    expect(result.packPath, isNull);
    expect(stages, [
      InstanceLocalizeStage.scanning,
      InstanceLocalizeStage.translating,
      InstanceLocalizeStage.exporting,
      InstanceLocalizeStage.done,
    ]);
    expect(ftbFile.readAsStringSync(), contains('中文：Chapter One'));
    expect(File('${ftbFile.path}.disabled').existsSync(), isTrue);
    expect(
      Directory('${instance.path}${sep}resourcepacks').existsSync(),
      isFalse,
      reason: '只写回任务书时不应生成多余资源包',
    );
  });

  test('实例目录布局：Patchouli 只扫 mods/*.jar，不误扫 libraries', () async {
    final sep = Platform.pathSeparator;
    final instance = Directory('${tmp.path}${sep}game')
      ..createSync(recursive: true);
    final book = {
      'assets/guide/patchouli_books/guide/en_us/book.json': utf8.encode(
        jsonEncode({
          'name': 'The Guide',
          'landingText': 'Welcome to the guide',
        }),
      ),
    };
    _writeJar('${instance.path}${sep}mods${sep}guide.jar', book);
    _writeJar('${instance.path}${sep}libraries${sep}guide.jar', {
      'assets/libbook/patchouli_books/lib/en_us/book.json': utf8.encode(
        jsonEncode({'name': 'Library Book', 'landingText': 'Should skip'}),
      ),
    });
    final ftbDir = Directory(
      '${instance.path}${sep}config${sep}ftbquests${sep}quests',
    )..createSync(recursive: true);
    File('${ftbDir.path}${sep}chapters.snbt').writeAsStringSync(
      '{ title: "Chapter One", description: ["Start here"] }',
    );
    _writeJar('${instance.path}${sep}plugins${sep}DemoPlugin.jar', {
      'plugin.yml': utf8.encode(
        'name: DemoPlugin\n'
        'main: com.example.Demo\n'
        'version: 1.0.0\n'
        'description: A friendly demo plugin\n',
      ),
    });

    final patchouliOnly = await scanModpackManuals(
      instance.path,
      kinds: const {ModpackManualKind.patchouli},
      instanceLayout: true,
    );
    expect(patchouliOnly.bookCount, 1);
    expect(patchouliOnly.ftbFileCount, 0);
    expect(patchouliOnly.pluginJarCount, 0);

    final multi = await scanModpackManuals(
      instance.path,
      kinds: const {
        ModpackManualKind.patchouli,
        ModpackManualKind.ftbQuests,
        ModpackManualKind.serverPlugin,
      },
      instanceLayout: true,
    );
    expect(multi.bookCount, 1);
    expect(multi.ftbFileCount, 1);
    expect(multi.pluginJarCount, 1);
  });
}
