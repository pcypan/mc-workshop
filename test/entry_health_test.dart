/// 版本库体检三态判定：alive / orphan / missing。
/// 纯 Dart，注入临时目录，不碰真实磁盘。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/game_scanner.dart';

Directory _tmp(String tag) =>
    Directory.systemTemp.createTempSync('entryhealth_$tag');

GameScanEntry _entry(String root, String id) => GameScanEntry(
      key: gameKey(root, id),
      root: root,
      id: id,
      displayName: id,
      mcVersion: '1.20.1',
      loader: 'vanilla',
      modsCount: 0,
      launchable: true,
      isStar: true, // 手工字段：体检只读不改，测试结束时还在。
    );

void main() {
  test('alive：root 存在且版本 json 可解析', () {
    final base = _tmp('alive');
    addTearDown(() => base.deleteSync(recursive: true));
    final root = base.path;
    final v = Directory(
      '$root${Platform.pathSeparator}versions${Platform.pathSeparator}1.20.1',
    )..createSync(recursive: true);
    File('${v.path}${Platform.pathSeparator}1.20.1.json')
        .writeAsStringSync('{"id":"1.20.1"}');

    expect(probeEntryHealth(_entry(root, '1.20.1')), EntryHealth.alive);
  });

  test('orphan：root 在但没有实例 json / json 损坏', () {
    final base = _tmp('orphan');
    addTearDown(() => base.deleteSync(recursive: true));
    final root = base.path;
    final e = _entry(root, '1.20.1');
    // root 在、versions/<id> 不在 → orphan。
    expect(probeEntryHealth(e), EntryHealth.orphan);

    final v = Directory(
      '$root${Platform.pathSeparator}versions${Platform.pathSeparator}1.20.1',
    )..createSync(recursive: true);
    final f = File('${v.path}${Platform.pathSeparator}1.20.1.json');
    // json 存在但空 / 损坏 → orphan（不是 alive）。
    f.writeAsStringSync('');
    expect(probeEntryHealth(e), EntryHealth.orphan);
    f.writeAsStringSync('not json');
    expect(probeEntryHealth(e), EntryHealth.orphan);
    // 有合法 id 键才恢复 alive。
    f.writeAsStringSync('{"id":"1.20.1"}');
    expect(probeEntryHealth(e), EntryHealth.alive);
  });

  test('missing：root 不存在', () {
    final base = _tmp('missing');
    addTearDown(() => base.deleteSync(recursive: true));
    final gone = '${base.path}${Platform.pathSeparator}gone';
    expect(probeEntryHealth(_entry(gone, '1.20.1')), EntryHealth.missing);
  });

  test('体检纯读：不修改条目字段', () {
    final base = _tmp('pure');
    addTearDown(() => base.deleteSync(recursive: true));
    final e = _entry('${base.path}${Platform.pathSeparator}gone', '1.20.1');
    probeEntryHealth(e);
    expect(e.isStar, isTrue); // 手工字段保持不变。
    expect(e.root, '${base.path}${Platform.pathSeparator}gone');
  });
}
