// 整合包一键汉化的手册类扫描/翻译/写回归测试。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/ftb_quests.dart';
import 'package:mc_localizer_flutter/core/modpack_manuals.dart';
import 'package:mc_localizer_flutter/core/one_click_flow.dart';
import 'package:mc_localizer_flutter/core/patchouli_books.dart';
import 'package:mc_localizer_flutter/core/server_plugin_l10n.dart';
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

List<int> _jsonBytes(Object value) => utf8.encode(jsonEncode(value));

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('mp_manual'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('扫描解包目录：Patchouli jar 内手册 + config 内 FTB SNBT', () async {
    final sep = Platform.pathSeparator;
    _writeJar('${tmp.path}${sep}mods${sep}guide.jar', {
      'assets/guide/patchouli_books/guide/en_us/book.json': _jsonBytes({
        'name': 'The Guide',
        'landingText': 'Welcome to the guide',
      }),
      'assets/guide/patchouli_books/guide/en_us/entries/intro.json': _jsonBytes({
        'name': 'Introduction',
        'pages': [
          {'text': 'Click \$(l:entries/next) to continue'},
        ],
      }),
    });
    final ftbDir = Directory('${tmp.path}${sep}config${sep}ftbquests${sep}quests')
      ..createSync(recursive: true);
    File('${ftbDir.path}${sep}chapters.snbt').writeAsStringSync(
      '{ title: "Chapter One", description: ["Start here"] }',
    );

    final scan = await scanModpackManuals(tmp.path);
    expect(scan.bookCount, 1);
    expect(scan.patchouliFileCount, 2);
    expect(scan.ftbFileCount, 1);
    final texts = scan.buildTexts();
    expect(texts.length, greaterThanOrEqualTo(4));
    expect(
      texts.any((t) => t.kind == ModpackManualKind.patchouli && t.macros.isNotEmpty),
      isTrue,
      reason: 'Patchouli 宏应被抽出保护',
    );
    expect(
      texts.any((t) => t.kind == ModpackManualKind.ftbQuests),
      isTrue,
    );
  });

  test('翻译回填：宏还原、占位符保护、术语表预填', () async {
    final sep = Platform.pathSeparator;
    _writeJar('${tmp.path}${sep}mods${sep}guide.jar', {
      'assets/guide/patchouli_books/guide/en_us/entries/intro.json': _jsonBytes({
        'name': 'Introduction',
        'pages': [
          {'text': 'Click \$(l:entries/next) to continue'},
        ],
      }),
    });
    final ftbDir = Directory('${tmp.path}${sep}config${sep}ftbquests${sep}quests')
      ..createSync(recursive: true);
    File('${ftbDir.path}${sep}chapters.snbt').writeAsStringSync(
      '{ title: "Chapter One", description: ["Get %s now"] }',
    );
    final scan = await scanModpackManuals(tmp.path);

    final badPlaceholderCalls = <String>[];
    final result = await translateModpackManuals(
      scan,
      (flat) async => (
        flat.map(
          (k, v) => MapEntry(k, v.contains('%s') ? '缺少占位符' : 'Zh：$v'),
        ),
        const <String>[],
      ),
      glossary: const {'Introduction': '简介'},
    );
    expect(result.prefilledTexts, greaterThanOrEqualTo(1));
    expect(result.rejectedTexts, 1, reason: '%s 被破坏的文本应被拦截');
    badPlaceholderCalls.clear();

    // 中文原文不应送翻译
    final zhScan = ModpackManualScanResult(
      patchouli: PatchouliScanResult(
        files: [
          PatchouliBookFile(
            jarPath: 'x.jar',
            entryName: 'assets/x/patchouli_books/b/en_us/book.json',
            original: {'name': '中文手册'},
            spans: extractPatchouliTexts({'name': '中文手册'}),
          ),
        ],
      ),
      ftb: const FtbQuestScanResult(),
    );
    expect(zhScan.buildTexts(), isEmpty);
  });

  test('后端超时回填原文时拒绝写入，不把英文当译文计成功', () async {
    final sep = Platform.pathSeparator;
    final ftbDir = Directory('${tmp.path}${sep}config${sep}ftbquests${sep}quests')
      ..createSync(recursive: true);
    final snbt = File('${ftbDir.path}${sep}chapters.snbt')
      ..writeAsStringSync('{ title: "Chapter One", description: ["Start here"] }');
    final scan = await scanModpackManuals(tmp.path);

    final result = await translateModpackManuals(
      scan,
      (flat) async => (Map<String, String>.from(flat), const <String>[]),
      glossary: const {},
    );
    expect(result.appliedTexts, 0, reason: '原文回填不能被当译文计数');
    expect(result.rejectedTexts, greaterThan(0));

    await applyModpackManuals(scan);
    expect(snbt.readAsStringSync(), contains('"Start here"'));
  });

  test('写回：Patchouli 生成 zh_cn 资源包条目、FTB 写回 SNBT 并备份', () async {
    final sep = Platform.pathSeparator;
    final jar = '${tmp.path}${sep}mods${sep}guide.jar';
    _writeJar(jar, {
      'assets/guide/patchouli_books/guide/en_us/entries/intro.json': _jsonBytes({
        'name': 'Introduction',
        'pages': [
          {'text': 'Hello world'},
        ],
      }),
    });
    final snbt = '${tmp.path}${sep}config${sep}ftbquests${sep}quests${sep}ch.snbt';
    File(snbt)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('{ title: "Quest A" }');

    final scan = await scanModpackManuals(tmp.path);
    final tr = await translateModpackManuals(
      scan,
      (flat) async => (
        flat.map((k, v) => MapEntry(k, v == 'Quest A' ? '任务甲' : '你好世界')),
        const <String>[],
      ),
      glossary: const {},
    );
    expect(tr.appliedTexts, 3);

    final applied = await applyModpackManuals(scan);
    expect(applied.resourcePackEntries.length, 1);
    final zhName = applied.resourcePackEntries.keys.first;
    expect(zhName, contains('/zh_cn/'));
    final zhJson = jsonDecode(utf8.decode(applied.resourcePackEntries.values.first));
    expect(zhJson['name'], '你好世界');

    expect(applied.ftbFilesWritten, 1);
    expect(applied.ftbTextsWritten, 1);
    expect(File('$snbt.disabled').existsSync(), isTrue);
    expect(File(snbt).readAsStringSync(), contains('任务甲'));
    // 原 JAR 不应被改写
    final zip = ZipDecoder().decodeBytes(File(jar).readAsBytesSync());
    expect(
      zip.files.any((f) => f.name.contains('/zh_cn/')),
      isFalse,
      reason: 'Patchouli 走资源包覆盖，不允许改写原 JAR',
    );
  });

  test('扫描解包目录：BetterQuesting / HQM 的 JSON 任务书一起进来', () async {
    final sep = Platform.pathSeparator;
    final bqDir = Directory('${tmp.path}${sep}config${sep}betterquesting')
      ..createSync(recursive: true);
    File('${bqDir.path}${sep}DefaultQuests.json').writeAsStringSync(jsonEncode({
      'questDatabase:9': {
        '0:10': {
          'properties:10': {
            'betterquesting:10': {
              'name:8': 'Getting Started',
              'desc:8': 'Craft a wooden pickaxe.',
            },
          },
        },
      },
    }));
    final hqmDir = Directory('${tmp.path}${sep}config${sep}hqm')
      ..createSync(recursive: true);
    File('${hqmDir.path}${sep}quests.json').writeAsStringSync(jsonEncode({
      'quests': [
        {'name': 'The First Night', 'desc': 'Survive until dawn'},
      ],
    }));

    final scan = await scanModpackManuals(tmp.path);
    expect(scan.bqFileCount, 2);
    expect(scan.questFileCount, 2);
    final texts = scan.buildTexts();
    expect(
      texts.where((t) => t.kind == ModpackManualKind.bqQuests).length,
      4,
    );

    final tr = await translateModpackManuals(
      scan,
      (flat) async => (
        flat.map((k, v) => MapEntry(k, '译：$v')),
        const <String>[],
      ),
      glossary: const {},
    );
    expect(tr.rejectedTexts, 0);
    expect(tr.appliedTexts, 4);

    final applied = await applyModpackManuals(scan);
    expect(applied.bqFilesWritten, 2);
    expect(applied.bqTextsWritten, 4);
    expect(
      File('${hqmDir.path}${sep}quests.json').readAsStringSync(),
      contains('译：The First Night'),
    );
    expect(
      File('${hqmDir.path}${sep}quests.json.bak').existsSync(),
      isTrue,
      reason: 'JSON 任务书写回前必须留 .bak',
    );
  });

  test('坏掉的任务书 JSON 不拖垮整包扫描', () async {
    final sep = Platform.pathSeparator;
    final bqDir = Directory('${tmp.path}${sep}config${sep}betterquesting')
      ..createSync(recursive: true);
    File('${bqDir.path}${sep}DefaultQuests.json')
        .writeAsStringSync('{ broken json');
    File('${bqDir.path}${sep}QuestSettings.json')
        .writeAsStringSync(jsonEncode({'name': 'Settings'}));

    final scan = await scanModpackManuals(tmp.path);
    // 坏文件跳过；QuestSettings 虽有 name 但不像任务书文案，能抽到也无妨。
    expect(scan.bqFileCount, lessThanOrEqualTo(1));
    expect(scan.isEmpty, isFalse);
  });

  test('光影包：只汉化 shaders/lang，zh_CN 写回 zip 且留 .disabled', () async {
    final sep = Platform.pathSeparator;
    final zipPath = '${tmp.path}${sep}shaderpacks${sep}BLS.zip';
    _writeJar(zipPath, {
      'shaders/lang/en_US.lang': utf8.encode(
        'option.CLOUDS=Clouds\noption.SHADOW=Shadow Quality\n',
      ),
      'shaders/composite.frag': utf8.encode(
        '// this comment must stay\n#define CLOUDS 1\n',
      ),
    });

    final scan = await scanModpackManuals(tmp.path);
    expect(scan.shaderPackCount, 1);
    final texts = scan.buildTexts();
    final shaderTexts =
        texts.where((t) => t.kind == ModpackManualKind.shader).toList();
    expect(shaderTexts.length, 2);
    expect(shaderTexts.map((t) => t.source), contains('Clouds'));

    final tr = await translateModpackManuals(
      scan,
      (flat) async => (
        flat.map((k, v) => MapEntry(k, v == 'Clouds' ? '云层' : '阴影质量')),
        const <String>[],
      ),
      glossary: const {},
    );
    expect(tr.appliedTexts, 2);

    final applied = await applyModpackManuals(scan);
    expect(applied.shaderPacksWritten, 1);
    expect(applied.shaderTextsWritten, 2);
    expect(File('$zipPath.disabled').existsSync(), isTrue);

    final out = ZipDecoder().decodeBytes(File(zipPath).readAsBytesSync());
    final names = out.files.map((f) => f.name).toList();
    expect(names, contains('shaders/lang/zh_CN.lang'));
    final zh = utf8.decode(
      out.files.firstWhere((f) => f.name == 'shaders/lang/zh_CN.lang').content,
    );
    expect(zh, contains('云层'));
    // GLSL 源码一字不动
    final frag = utf8.decode(
      out.files.firstWhere((f) => f.name == 'shaders/composite.frag').content,
    );
    expect(frag, contains('this comment must stay'));
    expect(frag, contains('#define CLOUDS 1'));
  });

  test('光影包（目录形态）：写 zh_CN.lang 进目录，GLSL 不动', () async {
    final sep = Platform.pathSeparator;
    final packDir = Directory('${tmp.path}${sep}shaderpacks${sep}DirPack${sep}shaders${sep}lang')
      ..createSync(recursive: true);
    File('${packDir.path}${sep}en_US.lang')
        .writeAsStringSync('option.CLOUDS=Clouds\noption.WATER=Water Quality\n');
    final fragDir = Directory('${tmp.path}${sep}shaderpacks${sep}DirPack${sep}shaders')
        .path;
    final frag = File('$fragDir${sep}composite.frag')
      ..writeAsStringSync('#version 120\n// do not touch\n');

    final scan = await scanModpackManuals(tmp.path);
    expect(scan.shaderPackCount, 1);
    final texts = scan.buildTexts()
        .where((t) => t.kind == ModpackManualKind.shader)
        .toList();
    expect(texts.length, 2);

    await translateModpackManuals(
      scan,
      (flat) async => (
        flat.map((k, v) => MapEntry(k, v == 'Clouds' ? '云层' : '水体质量')),
        const <String>[],
      ),
      glossary: const {},
    );
    final applied = await applyModpackManuals(scan);
    expect(applied.shaderPacksWritten, 1);

    final zh = File(
        '${tmp.path}${sep}shaderpacks${sep}DirPack${sep}shaders${sep}lang${sep}zh_CN.lang');
    expect(zh.existsSync(), isTrue);
    expect(zh.readAsStringSync(), contains('云层'));
    expect(frag.readAsStringSync(), contains('do not touch'));
    expect(frag.readAsStringSync(), isNot(contains('云层')));
  });

  test('KubeJS 脚本：抽到显示文本，写回解包副本并留 .bak', () async {
    final sep = Platform.pathSeparator;
    final jsPath = '${tmp.path}${sep}kubejs${sep}server_scripts${sep}greet.js';
    File(jsPath)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('''
PlayerEvents.loggedIn(event => {
  event.player.tell(Component.literal("Welcome to the server"))
  event.player.tell(Component.literal("minecraft:stone"))
})
''');

    final scan = await scanModpackManuals(tmp.path);
    expect(scan.scriptFileCount, 1);
    final texts = scan.buildTexts()
        .where((t) => t.kind == ModpackManualKind.script)
        .toList();
    expect(texts.length, 1);
    expect(texts.single.source, 'Welcome to the server');

    await translateModpackManuals(
      scan,
      (flat) async => (
        flat.map((k, v) => MapEntry(k, '欢迎来到服务器')),
        const <String>[],
      ),
      glossary: const {},
    );
    final applied = await applyModpackManuals(scan);
    expect(applied.scriptFilesWritten, 1);
    expect(applied.scriptTextsWritten, 1);
    final out = File(jsPath).readAsStringSync();
    expect(out, contains('Component.literal("欢迎来到服务器")'));
    expect(out, contains('Component.literal("minecraft:stone")'));
    expect(File('$jsPath.bak').existsSync(), isTrue);
  });

  test('端到端：一键汉化把手册一起带上，且 FTB SNBT 在解包目录被汉化', () async {
    final sep = Platform.pathSeparator;
    final unpack = Directory('${tmp.path}${sep}unpacked')
      ..createSync(recursive: true);
    _writeJar('${unpack.path}${sep}mods${sep}demo.jar', {
      'assets/demo/lang/en_us.json': _jsonBytes({'item.demo.stone': 'Stone'}),
      'assets/demo/patchouli_books/demo/en_us/book.json': _jsonBytes({
        'name': 'Demo Guide',
      }),
    });
    final ftbDir = Directory('${unpack.path}${sep}config${sep}ftbquests${sep}quests')
      ..createSync(recursive: true);
    File('${ftbDir.path}${sep}ch.snbt').writeAsStringSync(
      '{ title: "The Quest" }',
    );

    final cfg = AppConfig(dataDir: '${tmp.path}${sep}data')
      ..useBuiltinGlossary = false;
    final manualScans = <(int, int, int)>[];
    final manualProgress = <(int, int)>[];
    final modProgress = <(int, int)>[];
    final result = await runModpackOneClickLocalize(
      cfg: cfg,
      unpackDir: unpack.path,
      gameVersion: '1.20.4',
      onManualScan: (s) => manualScans.add((s.books, s.ftbFiles, s.texts)),
      onManualProgress: (done, total) => manualProgress.add((done, total)),
      onProgress: (done, total) => modProgress.add((done, total)),
      backend: (flat) async => (
        flat.map(
          (k, v) => MapEntry(
            k,
            switch (v) {
              'Stone' => '石头',
              'Demo Guide' => '演示指南',
              'The Quest' => '这个任务',
              _ => '译文：$v',
            },
          ),
        ),
        const <String>[],
      ),
    );

    // 手册扫描与进度必须单独上报，UI 才能画出与 Mod 并列的手册进度条。
    expect(manualScans, hasLength(1));
    expect(manualScans.single.$1, 1, reason: 'Patchouli 手册本数');
    expect(manualScans.single.$2, 1, reason: 'FTB 任务文件数');
    expect(manualScans.single.$3, 2, reason: '手册待译文本数');
    expect(manualProgress, isNotEmpty, reason: '手册翻译进度必须独立回调');
    expect(manualProgress.last, (2, 2), reason: '手册进度应跑到 100%');
    // Mod 进度不再混入手册文本：总数只覆盖 Mod 词条。
    expect(modProgress, isNotEmpty);
    expect(modProgress.every((e) => e.$2 == 1), isTrue,
        reason: 'Mod 进度总数应只含 Mod 词条，不含手册文本');

    expect(result.ok, isTrue, reason: result.error);
    expect(result.modCount, 1);
    expect(result.manualBooks, 1);
    expect(result.manualFtbFiles, 1);
    expect(result.manualTexts, 2);

    // 内置资源包里同时有语言文件和 Patchouli zh_cn
    final rp = ZipDecoder().decodeBytes(File(result.packPath!).readAsBytesSync());
    final names = rp.files.map((f) => f.name).toList();
    expect(names, contains('assets/demo/lang/zh_cn.json'));
    expect(
      names.any((n) => n.contains('patchouli_books') && n.contains('/zh_cn/')),
      isTrue,
      reason: 'Patchouli zh_cn 应随内置资源包分发：$names',
    );

    // FTB SNBT 写回了解包副本
    expect(
      File('${ftbDir.path}${sep}ch.snbt').readAsStringSync(),
      contains('这个任务'),
    );
  });

  test('整包流水线收服务器插件：plugins/*.jar 的 plugin.yml 进待译并写回', () async {
    final sep = Platform.pathSeparator;
    final jarPath = '${tmp.path}${sep}plugins${sep}DemoPlugin.jar';
    _writeJar(jarPath, {
      'plugin.yml': utf8.encode(
        'name: DemoPlugin\n'
        'main: com.example.Demo\n'
        'version: 1.0.0\n'
        'description: A friendly demo plugin\n'
        'commands:\n'
        '  hello:\n'
        '    description: Say hello to everyone\n',
      ),
      'messages.yml': utf8.encode('greeting: Welcome to the server\n'),
    });

    final scan = await scanModpackManuals(tmp.path);
    expect(scan.pluginJarCount, 1);
    final pluginTexts = scan
        .buildTexts()
        .where((t) => t.kind == ModpackManualKind.serverPlugin)
        .toList();
    expect(pluginTexts, isNotEmpty, reason: 'plugin.yml 文案应进整包待译');
    expect(
      pluginTexts.map((t) => t.source),
      contains('A friendly demo plugin'),
    );

    await translateModpackManuals(
      scan,
      (batch) async => (
        {for (final e in batch.entries) e.key: '中文：${e.value}'},
        const <String>[],
      ),
      glossary: const {},
      useFuzzy: false,
    );
    final applied = await applyModpackManuals(scan);
    expect(applied.pluginJarsWritten, 1);
    expect(applied.pluginTextsWritten, greaterThan(0));

    // 写回后 jar 内 plugin.yml 应出现中文，且留了 .disabled 备份。
    final again = scanServerPluginJar(jarPath);
    expect(again.files['plugin.yml'], contains('中文'));
    expect(File('$jarPath.disabled').existsSync(), isTrue);
  });

  // 回归：scanPatchouliBooks 是同步解压 + 解析，循环内不让出事件循环时
  // 几百个 Mod 会把主线程占满（实测 123 个 jar 冻结 UI 35 秒、进度条不动）。
  // 这里用「扫描期间是否还能跑到别的微任务」来验证循环确实让出了控制权。
  test('扫描大量 jar 时会让出事件循环（界面不被冻住）', () async {
    final sep = Platform.pathSeparator;
    for (var i = 0; i < 20; i++) {
      _writeJar('${tmp.path}${sep}mods${sep}book$i.jar', {
        'assets/m$i/patchouli_books/b$i/en_us/book.json': _jsonBytes({
          'name': 'Book $i',
          'landingText': 'Hello $i',
        }),
      });
    }
    // 用一个「每帧自增」的心跳模拟 UI：若扫描期间完全不让出，
    // 心跳只能在扫描开始前与结束后各跑一次。
    var beats = 0;
    var stop = false;
    Future<void> heartbeat() async {
      while (!stop) {
        beats++;
        await Future<void>.delayed(Duration.zero);
      }
    }

    final hb = heartbeat();
    final scan = await scanModpackManuals(tmp.path);
    stop = true;
    await hb;

    expect(scan.bookCount, 20);
    // 让出的次数应远多于 jar 数（每 4 个让一次，加上各阶段间的让步），
    // 20 个 jar 时明显大于「只让出 2 次」的同步情形。
    expect(beats, greaterThan(5));
  });
}
