// 阶段2：失败清单 + 显式重试队列测试。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/workshop_localizer.dart';
import 'package:test/test.dart';

void _writeJar(String path, Map<String, String> lang) {
  final archive = Archive();
  final bytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(lang));
  archive.addFile(ArchiveFile('assets/demo/lang/en_us.json', bytes.length, bytes));
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(ZipEncoder().encode(archive)!);
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('retry_failed'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<List<WorkshopEntry>> scanWith(Map<String, String> lang) async {
    final mods = Directory('${tmp.path}${Platform.pathSeparator}mods')
      ..createSync(recursive: true);
    _writeJar('${mods.path}${Platform.pathSeparator}demo.jar', lang);
    return (await scanWorkshopDirectory(mods.path, glossary: const {})).entries;
  }

  test('空译文与占位符丢失的键进入失败清单', () async {
    final entries = await scanWith({
      'k.empty': 'Empty me',
      'k.bad': 'Hello %s',
      'k.ok': 'Good',
    });
    final result = await translateWorkshopEntries(
      entries,
      (flat) async => (
        {
          'k.empty': '', // 空译文 → 失败
          'k.bad': '你好', // 丢 %s → 失败
          'k.ok': '好', // 成功
        },
        const <String>[],
      ),
    );

    final e = entries.single;
    expect(e.failedKeys.keys, containsAll(['k.empty', 'k.bad']));
    expect(e.failedKeys.containsKey('k.ok'), isFalse);
    expect(e.translations['k.ok'], '好');
    expect(result.failedKeys, 2);
    expect(result.rejectedKeys, 2);
  });

  test('retryFailed 只重试失败键，成功后从清单移除，不覆盖已成功译文', () async {
    final entries = await scanWith({'k.a': 'Alpha', 'k.b': 'Beta'});
    // 第一轮：a 成功、b 失败
    await translateWorkshopEntries(
      entries,
      (flat) async => ({'k.a': '阿尔法', 'k.b': ''}, const <String>[]),
    );
    final e = entries.single;
    expect(e.failedKeys.keys, {'k.b'});
    expect(e.translations['k.a'], '阿尔法');

    // 第二轮：只重试 b；backend 只应收到失败键
    Map<String, String>? received;
    final retryResult = await translateWorkshopEntries(
      entries,
      (flat) async {
        received = flat;
        return ({'k.b': '贝塔'}, const <String>[]);
      },
      mode: WorkshopTranslateMode.retryFailed,
    );

    expect(received, {'k.b': 'Beta'}, reason: '重试必须只发失败键');
    expect(e.failedKeys, isEmpty);
    expect(e.translations['k.b'], '贝塔');
    expect(e.translations['k.a'], '阿尔法', reason: '重试不应覆盖已成功译文');
    expect(retryResult.failedKeys, 0);
  });

  test('后端整体抛异常后所有键进失败清单，条目为失败态，可被重试治愈', () async {
    final entries = await scanWith({'k.a': 'Alpha', 'k.b': 'Beta'});
    final first = await translateWorkshopEntries(
      entries,
      (flat) async => throw StateError('network down'),
    );
    final e = entries.single;
    expect(e.status, WorkshopEntryStatus.failed);
    expect(e.failedKeys.keys, containsAll(['k.a', 'k.b']));
    expect(first.failedKeys, 2);

    // 整体失败条目在 retryFailed 模式下仍进入候选并恢复为 done
    final second = await translateWorkshopEntries(
      entries,
      (flat) async => ({'k.a': '阿尔法', 'k.b': '贝塔'}, const <String>[]),
      mode: WorkshopTranslateMode.retryFailed,
    );
    expect(e.status, WorkshopEntryStatus.done);
    expect(e.failedKeys, isEmpty);
    expect(second.appliedKeys, 2);
    expect(second.failedKeys, 0);
  });

  test('模式名序列化往返包含 retryFailed，未知值仍回退 append', () {
    for (final m in WorkshopTranslateMode.values) {
      expect(
        workshopTranslateModeFromName(workshopTranslateModeName(m)),
        m,
      );
    }
    expect(
      workshopTranslateModeFromName('nonsense'),
      WorkshopTranslateMode.append,
    );
  });

  test('无失败键时 retryFailed 不发起任何请求', () async {
    final entries = await scanWith({'k.a': 'Alpha'});
    var called = false;
    final result = await translateWorkshopEntries(
      entries,
      (flat) async {
        called = true;
        return ({'k.a': '阿尔法'}, const <String>[]);
      },
      mode: WorkshopTranslateMode.retryFailed,
    );
    expect(called, isFalse);
    expect(result.changedEntries, 0);
    expect(result.appliedKeys, 0);
  });
}
