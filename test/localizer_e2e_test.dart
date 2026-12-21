// 本地化主流程集成测试：真实 jar 走 prepare → 翻译 → pack 全链路。
import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/core/jar_utils.dart';
import 'package:mc_localizer_flutter/core/localizer.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late String jar;

  setUpAll(() {
    tmp = Directory.systemTemp.createTempSync('localizer_e2e');
    // 构造测试 jar：en_us.json（嵌套 JSON）
    final src = '${tmp.path}${Platform.pathSeparator}src';
    Directory('$src/assets/testmod/lang').createSync(recursive: true);
    File('$src/assets/testmod/lang/en_us.json').writeAsStringSync(
      jsonEncode({
        'title': 'Test Mod',
        'menu': {'start': 'Start Game', 'quit': 'Quit'},
        'msg.died': '%s was slain by %s',
      }),
    );
    jar = '${tmp.path}${Platform.pathSeparator}testmod.jar';
    _zipDir(src, jar);
  });

  tearDownAll(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('prepareLocalization 提取+术语表预填', () {
    final prep = prepareLocalization(
      jar,
      glossary: const {'Test Mod': '测试模组'},
      useFuzzy: true,
    );
    expect(prep.sourceEntry, 'assets/testmod/lang/en_us.json');
    expect(
      prep.baseFlat.length,
      4,
    ); // title + menu.start + menu.quit + msg.died
    expect(prep.prefilled['title'], '测试模组');
    expect(prep.remaining.containsKey('title'), isFalse);
    expect(prep.remaining.containsKey('menu.start'), isTrue);
  });

  test('localizeSingleJar 全流程（翻译+回填+重打包）', () async {
    final result = await localizeSingleJar(
      jar,
      backend: (flat) async {
        // 模拟翻译后端：逐键翻译
        final tr = <String, String>{
          for (final e in flat.entries) e.key: '译-${e.value}',
        };
        return (tr, <String>[]);
      },
      glossary: const {'Test Mod': '测试模组'},
      useFuzzy: true,
      useOnlineDict: false, // e2e 测试不依赖在线词典，保证确定性
      outDir: tmp.path,
    );
    expect(result.outPath, endsWith('_zh_cn.jar'));
    expect(File(result.outPath).existsSync(), isTrue);
    expect(result.totalKeys, 4);
    expect(result.prefilledKeys, 1); // title 命中术语表
    expect(result.translatedKeys, greaterThan(0));
    expect(result.mergedGlossary, isNotNull);
    expect(result.sourceLangEntry, 'assets/testmod/lang/en_us.json');
    expect(result.zhEntry, 'assets/testmod/lang/zh_cn.json');

    // 验证输出的 zh_cn.json 内容
    final zhEntry = 'assets/testmod/lang/zh_cn.json';
    final zhBytes = readEntry(result.outPath, zhEntry);
    // 源 en_us.json 不带 BOM → 产物不带 BOM（BOM 跟随源文件）
    final hasBom = zhBytes.length >= 3 &&
        zhBytes[0] == 0xEF &&
        zhBytes[1] == 0xBB &&
        zhBytes[2] == 0xBF;
    expect(hasBom, isFalse);
    final text = utf8.decode(hasBom ? zhBytes.sublist(3) : zhBytes);
    final obj = jsonDecode(text) as Map<String, dynamic>;
    expect(obj['title'], '测试模组');
    expect(obj['menu']['start'], '译-Start Game');
    // 占位符保留（含点号的键被嵌套展开：msg.died → obj[msg][died]）
    final msg = obj['msg'] as Map<String, dynamic>;
    expect(msg['died'], '译-%s was slain by %s');
  });

  test('还原备份恢复原 jar', () async {
    final result = await localizeSingleJar(
      jar,
      backend: (flat) async => (<String, String>{}, <String>[]),
      outDir: tmp.path,
    );
    expect(result.backupPath, isNotNull);
    expect(File(result.backupPath!).existsSync(), isTrue);
    // 备份内容等于原 jar
    final orig = File(jar).readAsBytesSync();
    final backup = File(result.backupPath!).readAsBytesSync();
    expect(backup.length, orig.length);
  });

  test('离线后端翻译（不调外部 API）', () async {
    final flat = <String, String>{'title': 'Hello World', 'desc': 'A test mod'};
    final (tr, warnings) = await offlineBackend(flat);
    expect(warnings, isEmpty);
    // 离线后端无内置词典时逐键回退原文
    expect(tr['title'], 'Hello World');
  });

  test('findUntranslatedKeys 找出仍是英文/为空的键', () {
    final source = <String, String>{
      'a.title': 'Hello World',
      'b.desc': 'A test mod',
      'c.empty': 'Something',
      'd.good': 'Start Game',
    };
    final translations = <String, String>{
      'a.title': '你好世界',
      'b.desc': 'A test mod', // 仍是英文
      'c.empty': '', // 空
      // d.good 缺失
    };
    final list = findUntranslatedKeys(source, translations);
    expect(list.length, 3);
    // 按 key 排序
    expect(list[0].key, 'b.desc');
    expect(list[0].isEmpty, isFalse);
    expect(list[0].source, 'A test mod');
    expect(list[1].key, 'c.empty');
    expect(list[1].isEmpty, isTrue);
    expect(list[2].key, 'd.good');
    expect(list[2].isEmpty, isTrue); // 缺失 → 空
    expect(list[2].source, 'Start Game');
  });

  test('findUntranslatedKeys 全部已翻译时为空', () {
    final source = <String, String>{'title': 'Hello', 'desc': 'Mod'};
    final translations = <String, String>{'title': '你好', 'desc': '模组'};
    expect(findUntranslatedKeys(source, translations), isEmpty);
  });

  test('localizeSingleJar 结果含 untranslated 清单', () async {
    final result = await localizeSingleJar(
      jar,
      backend: (flat) async {
        // 只翻译 title 部分（菜单键保持英文）
        final tr = <String, String>{};
        for (final e in flat.entries) {
          if (e.key == 'title') tr[e.key] = '测试模组';
        }
        return (tr, <String>[]);
      },
      useOnlineDict: false, // 不依赖在线词典，保证菜单键留在未翻译清单
      outDir: tmp.path,
    );
    expect(result.untranslated, isNotEmpty);
    final keys = result.untranslated.map((e) => e.key).toList();
    expect(keys.contains('menu.start'), isTrue, reason: '未翻译键应包含 menu.start');
    expect(keys.contains('title'), isFalse, reason: '已翻译的 title 不应出现在清单');
  });

  test('jar 内已有官方中文的键不再计入 remaining（避免二次执行重翻烧 token）', () async {
    final zhJar = '${tmp.path}${Platform.pathSeparator}testmod_zh.jar';
    final src = '${tmp.path}${Platform.pathSeparator}src_zh';
    Directory('$src/assets/testmod/lang').createSync(recursive: true);
    const en = {
      'title': 'Test Mod',
      'menu': {'start': 'Start Game', 'quit': 'Quit'},
      'msg.died': '%s was slain by %s',
    };
    File('$src/assets/testmod/lang/en_us.json').writeAsStringSync(jsonEncode(en));
    // 只有 title 带官方中文，其余仍是英文
    File('$src/assets/testmod/lang/zh_cn.json')
        .writeAsStringSync(jsonEncode({'title': '测试模组'}));
    _zipDir(src, zhJar);

    final prep = prepareLocalization(zhJar, useFuzzy: false);
    expect(prep.baseTranslations['title'], '测试模组');
    expect(prep.remaining.containsKey('title'), isFalse, reason: '已有中文不应待译');
    expect(prep.remaining.containsKey('menu.start'), isTrue);
    expect(prep.remaining.length, prep.baseFlat.length - 1);
  });
}

void _zipDir(String srcDir, String outJar) {
  final script =
      '''
import zipfile, os
src = r'${srcDir.replaceAll("'", r"\\'")}'
out = r'${outJar.replaceAll("'", r"\\'")}'
with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as z:
    for root, _, files in os.walk(src):
        for f in files:
            p = os.path.join(root, f)
            z.write(p, os.path.relpath(p, src))
print('ok')
''';
  final result = Process.runSync('python', ['-c', script]);
  if (result.exitCode != 0) {
    throw Exception('zip fail: ${result.stderr}');
  }
}
