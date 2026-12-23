// 跨 mod 合批编排：去重、一次后端调用、译文分发、打包闭环、统计非负。
import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/core/batch_localizer.dart';
import 'package:mc_localizer_flutter/core/jar_utils.dart';
import 'package:mc_localizer_flutter/core/localizer.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late String jarA;
  late String jarB;
  late String badJar;
  late String jarWithZh;

  setUpAll(() {
    tmp = Directory.systemTemp.createTempSync('batch_localizer_test');
    jarA = _makeJar(tmp.path, 'moda', {
      'title': 'Yes',
      'x': 'Diamond',
      'dup': 'Yes', // 同 mod 内重复文案
    });
    jarB = _makeJar(tmp.path, 'modb', {
      'title': 'No', // 与 moda 的 title 撞键、但文本不同
      'y': 'Diamond', // 跨 mod 重复文案
      'z': 'Stone',
    });
    badJar = _makeJar(tmp.path, 'modbad', {}, withLang: false);
    jarWithZh = _makeJar(
      tmp.path,
      'modzh',
      {'a': 'Yes', 'b': 'No', 'c': 'Stone'},
      zh: {'a': '是', 'b': '否', 'c': '石头'},
    );
  });

  tearDownAll(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<(Map<String, String>, List<String>)> fakeBackend(
    Map<String, String> flat,
  ) async =>
      (
        {for (final e in flat.entries) e.key: '译-${e.value}'},
        <String>[],
      );

  test('prepareBatchJars：单个损坏 jar 只影响自己', () async {
    final r = await prepareBatchJars([jarA, badJar, jarB]);
    expect(r.ok.length, 2);
    expect(r.errors.length, 1);
    expect(r.errors[badJar], contains('未找到语言文件'));
    expect(r.ok.map((e) => e.jarPath), containsAll([jarA, jarB]));
  });

  test('prepareBatchJars：取消后停止解析', () async {
    var seen = 0;
    final r = await prepareBatchJars(
      [jarA, jarB],
      isCancelled: () => seen >= 1,
      onPhase: (_, _) => seen++,
    );
    expect(r.ok.length, 1);
    expect(r.errors, isEmpty);
  });

  test('prepareBatchJars：后台 worker 逐包回报 onPhase，结果按输入顺序回传', () async {
    final phases = <String>[];
    final r = await prepareBatchJars(
      [jarA, jarB],
      onPhase: (path, phase) =>
          phases.add('${path.split(Platform.pathSeparator).last}:$phase'),
    );
    expect(phases, ['moda.jar:解析中…', 'modb.jar:解析中…']);
    expect(r.ok.map((e) => e.jarPath).toList(), [jarA, jarB]);
    expect(r.errors, isEmpty);
  });

  test('translateBatchJars：跨 mod 去重、撞键避让、后端只调一次', () async {
    final preps = (await prepareBatchJars([jarA, jarB])).ok;
    var calls = 0;
    Map<String, String>? input;
    final r = await translateBatchJars(
      preps,
      backend: (flat) async {
        calls++;
        input = Map.of(flat);
        return fakeBackend(flat);
      },
    );
    expect(calls, 1);
    expect(r.calledBackend, isTrue);
    expect(r.originalTexts, 6);
    expect(r.uniqueTexts, 4); // Yes / Diamond / No / Stone
    expect(r.savedRequests, 2);
    expect(input!.keys, containsAll(['title', 'title#2']));
    expect(input!.length, 4);

    // 同 mod 内重复键、跨 mod 重复文本都拿到同一译文
    expect(r.byJar[jarA]!['title'], '译-Yes');
    expect(r.byJar[jarA]!['dup'], '译-Yes');
    expect(r.byJar[jarA]!['x'], '译-Diamond');
    expect(r.byJar[jarB]!['title'], '译-No');
    expect(r.byJar[jarB]!['y'], '译-Diamond');
    expect(r.byJar[jarB]!['z'], '译-Stone');
  });

  test('translateBatchJars：后端漏返键时保留原文', () async {
    final preps = (await prepareBatchJars([jarA])).ok;
    final r = await translateBatchJars(
      preps,
      backend: (flat) async => (<String, String>{}, <String>[]),
    );
    expect(r.byJar[jarA]!['title'], 'Yes');
    expect(r.byJar[jarA]!['x'], 'Diamond');
  });

  test('translateBatchJars：全部命中词库时不发任何请求', () async {
    final preps = (await prepareBatchJars(
      [jarA, jarB],
      glossary: const {
        'Yes': '是',
        'No': '否',
        'Diamond': '钻石',
        'Stone': '石头',
      },
    )).ok;
    var calls = 0;
    final r = await translateBatchJars(
      preps,
      backend: (flat) async {
        calls++;
        return fakeBackend(flat);
      },
    );
    expect(calls, 0);
    expect(r.calledBackend, isFalse);
    expect(r.uniqueTexts, 0);
    expect(r.byJar[jarA], isEmpty);
    expect(r.byJar[jarB], isEmpty);
  });

  test('mergedTranslationsForJar：词库预填优先于已有中文，机翻只补剩余', () async {
    final preps = (await prepareBatchJars(
      [jarWithZh],
      glossary: const {'Yes': '是的', 'No': '不要', 'Stone': '石块'},
    )).ok;
    final item = preps.single;
    expect(item.prep.baseTranslations.length, 3); // 已有中文 3 条
    expect(item.prep.prefilled.length, 3); // 词库预填 3 条（与上面重叠！）
    expect(item.prep.remaining, isEmpty);
    final merged = mergedTranslationsForJar(item, {'a': '机翻-Yes'});
    // 机翻键不在 remaining 里时仍会被合并，但统计口径按集合差计算
    expect(merged['a'], '机翻-Yes');
    expect(merged['b'], '不要');
    expect(merged['c'], '石块');
  });

  test('合批 → 打包端到端：两个 jar 的 zh_cn.json 都正确', () async {
    final preps = (await prepareBatchJars([jarA, jarB])).ok;
    final tr = await translateBatchJars(preps, backend: fakeBackend);
    for (final p in preps) {
      final result = await packLocalization(
        p.jarPath,
        p.prep,
        mergedTranslationsForJar(p, tr.byJar[p.jarPath]),
        outDir: tmp.path,
        mergeBackToGlossary: false,
      );
      expect(File(result.outPath).existsSync(), isTrue);
      expect(result.totalKeys, 3);
      expect(result.translatedKeys, 3);
      final bytes = readEntry(result.outPath, 'assets/${_modName(p.jarPath)}/lang/zh_cn.json');
      final obj = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      if (p.jarPath == jarA) {
        expect(obj['title'], '译-Yes');
        expect(obj['dup'], '译-Yes');
        expect(obj['x'], '译-Diamond');
      } else {
        expect(obj['title'], '译-No');
        expect(obj['y'], '译-Diamond');
        expect(obj['z'], '译-Stone');
      }
    }
  });

  test('translatedKeys 恒非负：已有中文与词库预填重叠时不再重复扣减', () async {
    // 旧公式 merged.length(3) - baseTranslations(3) - prefilled(3) = -3
    final result = await localizeSingleJar(
      jarWithZh,
      backend: (flat) async => (<String, String>{}, <String>[]),
      glossary: const {'Yes': '是的', 'No': '不要', 'Stone': '石块'},
      outDir: tmp.path,
      mergeBackToGlossary: false,
    );
    expect(result.totalKeys, 3);
    expect(result.prefilledKeys, 3);
    expect(result.translatedKeys, greaterThanOrEqualTo(0));
    expect(result.translatedKeys, 0, reason: '没有键真正走后端翻译');
  });
}

String _modName(String jarPath) =>
    jarPath.split(Platform.pathSeparator).last.replaceAll('.jar', '');

String _makeJar(
  String tmpPath,
  String name,
  Map<String, dynamic> en, {
  Map<String, dynamic>? zh,
  bool withLang = true,
}) {
  final src = '$tmpPath${Platform.pathSeparator}${name}_src';
  if (withLang) {
    final lang = '$src${Platform.pathSeparator}assets'
        '${Platform.pathSeparator}$name${Platform.pathSeparator}lang';
    Directory(lang).createSync(recursive: true);
    File('$lang${Platform.pathSeparator}en_us.json')
        .writeAsStringSync(jsonEncode(en));
    if (zh != null) {
      File('$lang${Platform.pathSeparator}zh_cn.json')
          .writeAsStringSync(jsonEncode(zh));
    }
  } else {
    Directory(src).createSync(recursive: true);
    File('$src${Platform.pathSeparator}readme.txt')
        .writeAsStringSync('no lang files');
  }
  final jar = '$tmpPath${Platform.pathSeparator}$name.jar';
  _zipDir(src, jar);
  return jar;
}

void _zipDir(String srcDir, String outJar) {
  final script = '''
import zipfile, os
src = r'${srcDir.replaceAll("'", r"\'")}'
out = r'${outJar.replaceAll("'", r"\'")}'
with zipfile.ZipFile(out, 'w', zipfile.ZIP_DEFLATED) as z:
    for root, _, files in os.walk(src):
        for f in files:
            p = os.path.join(root, f)
            z.write(p, os.path.relpath(p, src))
''';
  final result = Process.runSync('python', ['-c', script]);
  if (result.exitCode != 0) {
    throw Exception('zip fail: ${result.stderr}');
  }
}
