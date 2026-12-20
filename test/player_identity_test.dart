import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/player_identity.dart';
import 'package:mc_localizer_flutter/launcher/launch_plan.dart' show offlineUuid;

void main() {
  late Directory root;
  final sep = Platform.pathSeparator;

  setUp(() {
    root = Directory.systemTemp.createTempSync('pid_probe_');
  });

  tearDown(() {
    if (root.existsSync()) root.deleteSync(recursive: true);
  });

  void writeUserCache(List<Map<String, String>> entries) {
    File('${root.path}${sep}usercache.json').writeAsStringSync(
      jsonEncode([
        for (final e in entries)
          {
            'name': e['name'],
            'uuid': e['uuid'],
            'expiresOn': '2030-01-01 00:00:00 +0000'
          }
      ]),
    );
  }

  void writePlayerData(String world, String uuid) {
    final dir = Directory(
      [root.path, 'saves', world, 'playerdata'].join(sep),
    )..createSync(recursive: true);
    File('${dir.path}${sep}$uuid.dat').writeAsBytesSync([0]);
  }

  test('没有 usercache 时不报冲突', () {
    final r = findStoredPlayerIdConflict(
      roots: [root.path],
      username: 'Steve',
      currentUuid: offlineUuid('Steve'),
    );
    expect(r, isNull);
  });

  test('同名同 UUID 不算冲突', () {
    writeUserCache([
      {'name': 'Steve', 'uuid': offlineUuid('Steve')},
    ]);
    final r = findStoredPlayerIdConflict(
      roots: [root.path],
      username: 'Steve',
      currentUuid: offlineUuid('Steve'),
    );
    expect(r, isNull);
  });

  test('同名不同 UUID：即使没有存档数据也要报出来', () {
    writeUserCache([
      {'name': 'Steve', 'uuid': '11111111-2222-3333-4444-555555555555'},
    ]);
    final r = findStoredPlayerIdConflict(
      roots: [root.path],
      username: 'Steve',
      currentUuid: offlineUuid('Steve'),
    );
    expect(r, isNotNull);
    expect(r!.hasWorldData, isFalse);
    expect(r.storedUuid, '11111111-2222-3333-4444-555555555555');
  });

  test('存档里有旧 UUID 的 playerdata 时标记 hasWorldData', () {
    const old = 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee';
    writeUserCache([
      {'name': 'steve', 'uuid': old},
    ]);
    writePlayerData('新世界', old);
    final r = findStoredPlayerIdConflict(
      roots: [root.path],
      username: 'Steve',
      currentUuid: offlineUuid('Steve'),
    );
    expect(r, isNotNull);
    expect(r!.hasWorldData, isTrue);
    expect(r.message, contains(old));
    expect(r.message, contains(offlineUuid('Steve')));
  });

  test('名字大小写不同也算同一个人（离线 UUID 却是另一个）', () {
    writeUserCache([
      {'name': 'steve', 'uuid': offlineUuid('steve')},
    ]);
    final r = findStoredPlayerIdConflict(
      roots: [root.path],
      username: 'Steve',
      currentUuid: offlineUuid('Steve'),
    );
    expect(r, isNotNull, reason: 'Steve 与 steve 的离线 UUID 本来就不同');
    expect(r!.storedUuid, offlineUuid('steve'));
  });

  test('usernamecache.json（uuid → name）也能发现', () {
    File('${root.path}${sep}usernamecache.json').writeAsStringSync(
      jsonEncode({'0123456789abcdef0123456789abcdef': 'Alex'}),
    );
    final r = findStoredPlayerIdConflict(
      roots: [root.path],
      username: 'Alex',
      currentUuid: offlineUuid('Alex'),
    );
    expect(r, isNotNull);
    expect(r!.storedUuid, '01234567-89ab-cdef-0123-456789abcdef');
  });

  test('多个根去重后依次查找', () {
    final other = Directory.systemTemp.createTempSync('pid_other_');
    try {
      writeUserCache([
        {'name': 'Steve', 'uuid': offlineUuid('Steve')},
      ]);
      File('${other.path}${sep}usercache.json').writeAsStringSync(
        jsonEncode([
          {'name': 'Steve', 'uuid': 'ffffffffffffffffffffffffffffffff'}
        ]),
      );
      final r = findStoredPlayerIdConflict(
        roots: [root.path, root.path, other.path],
        username: 'Steve',
        currentUuid: offlineUuid('Steve'),
      );
      expect(r, isNotNull);
      expect(r!.storedUuid, 'ffffffff-ffff-ffff-ffff-ffffffffffff');
    } finally {
      other.deleteSync(recursive: true);
    }
  });

  test('formatPlayerUuid 只整理合法 32 位十六进制', () {
    expect(formatPlayerUuid('0123456789ABCDEF0123456789abcdef'),
        '01234567-89ab-cdef-0123-456789abcdef');
    expect(formatPlayerUuid('not-a-uuid'), 'not-a-uuid');
    expect(normalizePlayerUuid('01234567-89AB-CDEF-0123-456789abcdef'),
        '0123456789abcdef0123456789abcdef');
  });
}
