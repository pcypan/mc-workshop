// 阶段4：翻译会话持久化与崩溃恢复测试。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/lang_parser.dart';
import 'package:mc_localizer_flutter/core/localizer.dart';
import 'package:mc_localizer_flutter/core/workshop_localizer.dart';
import 'package:mc_localizer_flutter/core/workshop_session.dart';
import 'package:test/test.dart';

void _writeJar(String path, Map<String, String> lang) {
  final archive = Archive();
  final bytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(lang));
  archive.addFile(ArchiveFile('assets/demo/lang/en_us.json', bytes.length, bytes));
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(ZipEncoder().encode(archive));
}

LocalizationPrep _prep(String path) => LocalizationPrep(
      jarPath: path,
      sourceEntry: 'assets/demo/lang/en_us.json',
      meta: LangMeta(type: 'json'),
      baseFlat: {'k.a': 'Alpha', 'k.b': 'Beta'},
      baseTranslations: const {},
      prefilled: const {},
      remaining: {'k.a': 'Alpha', 'k.b': 'Beta'},
    );

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('session_test'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  WorkshopSessionData dataOf(List<WorkshopEntry> entries, {bool completed = false}) =>
      WorkshopSessionData(
        entries: entries,
        inputDir: 'C:\\mods',
        outputPath: 'C:\\out\\zh.zip',
        mcVersion: '1.20.4',
        instanceDir: 'C:\\.minecraft',
        backendName: 'deepseek',
        modeName: 'append',
        savedAtMs: 1700000000000,
        completed: completed,
      );

  test('会话保存与完整加载往返：译文/失败键/质检/prep 都不丢', () async {
    final jar = '${tmp.path}${Platform.pathSeparator}demo.jar';
    _writeJar(jar, {'k.a': 'Alpha', 'k.b': 'Beta'});
    final scanned = await scanWorkshopDirectory(tmp.path, glossary: const {});
    final e = scanned.entries.single;
    await translateWorkshopEntries(
      scanned.entries,
      (flat) async => ({'k.a': '阿尔法', 'k.b': ''}, const <String>[]),
    );
    expect(e.failedKeys, {'k.b': 'Beta'});
    expect(e.qc, isNotNull);

    saveWorkshopSession(tmp.path, dataOf(scanned.entries));
    final info = readWorkshopSessionInfo(tmp.path);
    expect(info, isNotNull);
    expect(info!.entryCount, 1);
    expect(info.translatedKeys, 1);
    expect(info.failedKeys, 1);
    expect(info.hasPendingWork, isTrue);

    final loaded = loadWorkshopSession(tmp.path);
    expect(loaded, isNotNull);
    final le = loaded!.entries.single;
    expect(le.path, e.path);
    expect(le.translations['k.a'], '阿尔法');
    expect(le.failedKeys, {'k.b': 'Beta'});
    expect(le.prep, isNotNull);
    expect(le.prep!.baseFlat, e.prep!.baseFlat);
    expect(le.qc, isNotNull);
    expect(loaded.backendName, 'deepseek');
    expect(loaded.modeName, 'append');
  });

  test('running 态恢复为 scanned（崩溃中断证据）', () {
    final e = WorkshopEntry('C:\\a.jar', prep: _prep('C:\\a.jar'), status: WorkshopEntryStatus.running)
      ..translations.addAll({'k.a': '阿尔法'});
    saveWorkshopSession(tmp.path, dataOf([e]));
    final loaded = loadWorkshopSession(tmp.path)!;
    expect(loaded.entries.single.status, WorkshopEntryStatus.scanned);
    expect(loaded.entries.single.translations['k.a'], '阿尔法',
        reason: 'running 改 scanned 但已写入译文要保留');
  });

  test('completed 会话 hasPendingWork=false；清除后读不到', () {
    final e = WorkshopEntry('C:\\a.jar', prep: _prep('C:\\a.jar'), status: WorkshopEntryStatus.done)
      ..doneKeys = 2;
    saveWorkshopSession(tmp.path, dataOf([e], completed: true));
    expect(readWorkshopSessionInfo(tmp.path)!.hasPendingWork, isFalse);

    clearWorkshopSession(tmp.path);
    expect(readWorkshopSessionInfo(tmp.path), isNull);
    expect(loadWorkshopSession(tmp.path), isNull);
  });

  test('不存在的路径与损坏文件安全返回 null', () {
    expect(readWorkshopSessionInfo(tmp.path), isNull);
    expect(loadWorkshopSession(tmp.path), isNull);
    final f = File('${tmp.path}${Platform.pathSeparator}workshop_session.json');
    f.writeAsStringSync('{not valid json');
    expect(readWorkshopSessionInfo(tmp.path), isNull);
    expect(loadWorkshopSession(tmp.path), isNull);
    f.writeAsStringSync(jsonEncode({'version': 999, 'entries': []}));
    expect(loadWorkshopSession(tmp.path), isNull, reason: '版本不匹配应拒绝加载');
  });

  test('恢复后可继续重试失败键并导出所需的译文完整', () async {
    final e = WorkshopEntry('C:\\a.jar', prep: _prep('C:\\a.jar'), status: WorkshopEntryStatus.done)
      ..translations.addAll({'k.a': '阿尔法'})
      ..failedKeys.addAll({'k.b': 'Beta'});
    saveWorkshopSession(tmp.path, dataOf([e]));
    final loaded = loadWorkshopSession(tmp.path)!;
    final le = loaded.entries.single;

    final result = await translateWorkshopEntries(
      [le],
      (flat) async => ({'k.b': '贝塔'}, const <String>[]),
      mode: WorkshopTranslateMode.retryFailed,
    );
    expect(le.translations['k.b'], '贝塔');
    expect(le.failedKeys, isEmpty);
    expect(result.appliedKeys, 1);
    expect(le.translations.length, 2, reason: '恢复后译文应完整可导出');
  });

  test('后台加载会话（isolate）与同步加载结果一致', () async {
    final e = WorkshopEntry('C:\\a.jar', prep: _prep('C:\\a.jar'), status: WorkshopEntryStatus.done)
      ..translations.addAll({'k.a': '阿尔法'})
      ..failedKeys.addAll({'k.b': 'Beta'});
    saveWorkshopSession(tmp.path, dataOf([e]));

    final loaded = await loadWorkshopSessionAsync(tmp.path);
    expect(loaded, isNotNull);
    final le = loaded!.entries.single;
    expect(le.path, e.path);
    expect(le.translations['k.a'], '阿尔法');
    expect(le.failedKeys, {'k.b': 'Beta'});
    expect(le.prep!.baseFlat, e.prep!.baseFlat);
    expect(le.qc, isNotNull);
    expect(await loadWorkshopSessionAsync('${tmp.path}${Platform.pathSeparator}missing'), isNull);
  });
}
