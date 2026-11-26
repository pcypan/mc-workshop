// Mod 身份锁定：映射表读写/规范化/优先级、哈希批量查询、翻译前落表闭环。
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:mc_localizer_flutter/core/http_client.dart';
import 'package:mc_localizer_flutter/core/mod_identity_service.dart';
import 'package:mc_localizer_flutter/core/mod_names.dart';
import 'package:mc_localizer_flutter/core/modrinth_hash_lookup.dart';
import 'package:test/test.dart';

void main() {
  group('resource_names 映射表', () {
    late Directory tmp;
    late String path;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('mod_names_test');
      path = '${tmp.path}${Platform.pathSeparator}$kResourceNamesFileName';
    });
    tearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('文件名规范化：去 .disabled 后缀并统一小写', () {
      expect(normalizeModKey('JEI.jar'), 'jei.jar');
      expect(normalizeModKey('JEI.jar.disabled'), 'jei.jar');
      expect(normalizeModKey('JEI.jar.disabled.2'), 'jei.jar');
      expect(normalizeModKey('  Sodium.jar '), 'sodium.jar');
    });

    test('save/load 往返保留记录，按文件名与 modId 均可查', () {
      final t = ModNameTable();
      t.put('JEI.jar', const ModNameRecord(
        english: 'Just Enough Items',
        chinese: '物品管理器',
        modId: 'jei',
        projectId: 'uUDgN7oF',
        originalSha1: 'abc',
      ));
      expect(t.save(path), isTrue);
      final loaded = ModNameTable.load(path);
      expect(loaded.length, 1);
      expect(loaded.lookupByFileName('JEI.jar')!.chinese, '物品管理器');
      expect(loaded.lookupByFileName('JEI.jar.disabled')!.chinese, '物品管理器');
      expect(loaded.lookupByModId('JEI')!.chinese, '物品管理器');
    });

    test('旧版 mod_names.json 自动读取，保存后迁移到新路径且旧文件保留', () {
      final legacy = '${tmp.path}${Platform.pathSeparator}'
          '$kLegacyResourceNamesFileName';
      final legacyTable = ModNameTable();
      legacyTable.put('Sodium.jar', const ModNameRecord(
        english: 'Sodium',
        chinese: '钠',
        modId: 'sodium',
        source: kModNameSourceUser,
      ));
      expect(legacyTable.save(legacy), isTrue);

      // 新表不存在时自动读取旧表
      final migrated = ModNameTable.load(path);
      expect(migrated.lookupByFileName('Sodium.jar')!.chinese, '钠');
      expect(File(path).existsSync(), isFalse);

      // 任意一次保存即写到新路径，旧文件不删
      migrated.put('Iris.jar', const ModNameRecord(
        english: 'Iris',
        chinese: '彩虹',
      ));
      expect(migrated.save(path), isTrue);
      expect(File(path).existsSync(), isTrue);
      expect(File(legacy).existsSync(), isTrue);
      expect(ModNameTable.load(path).length, 2);
    });

    test('损坏文件静默回退空表', () {
      File(path).writeAsStringSync('not json');
      expect(ModNameTable.load(path).isEmpty, isTrue);
      expect(ModNameTable.load('${tmp.path}/none.json').isEmpty, isTrue);
    });

    test('用户来源记录不被自动查询覆盖', () {
      final t = ModNameTable();
      t.put('a.jar', const ModNameRecord(
        chinese: '用户自定义',
        source: kModNameSourceUser,
      ));
      t.put('a.jar', const ModNameRecord(
        chinese: '自动查询',
        source: kModNameSourceMcmod,
      ));
      expect(t.lookupByFileName('a.jar')!.chinese, '用户自定义');
    });

    test('新记录空字段不抹掉已有值', () {
      final t = ModNameTable();
      t.put('a.jar', const ModNameRecord(
        english: 'English', chinese: '中文', modId: 'mod_a',
      ));
      t.put('a.jar', const ModNameRecord(projectId: 'pid'));
      final r = t.lookupByFileName('a.jar')!;
      expect(r.english, 'English');
      expect(r.chinese, '中文');
      expect(r.modId, 'mod_a');
      expect(r.projectId, 'pid');
    });

    test('modId 变化时清理旧副键', () {
      final t = ModNameTable();
      t.put('a.jar', const ModNameRecord(modId: 'old'));
      t.put('a.jar', const ModNameRecord(modId: 'new'));
      expect(t.lookupByModId('old'), isNull);
      expect(t.lookupByModId('new'), isNotNull);
    });
  });

  group('Modrinth 哈希查询', () {
    setUp(() => resetHttpClientFactory());
    tearDown(() => resetHttpClientFactory());

    test('批量查询映射 sha1 -> projectId/title，title 由 project 接口补齐', () async {
      final h1 = 'a' * 40;
      final h2 = 'b' * 40;
      final calls = <String>[];
      setHttpClientFactoryForTesting(() => _fakeClient((req) {
        calls.add(req.url.toString());
        if (req.method == 'POST' && req.url.path.endsWith('/version_files')) {
          return http.Response(
            jsonEncode({
              h1: {'project_id': 'PID1'},
              h2: {'project_id': 'PID2'},
            }),
            200,
          );
        }
        if (req.url.path.endsWith('/project/PID1')) {
          return http.Response(
            jsonEncode({'title': 'Just Enough Items', 'slug': 'jei'}),
            200,
          );
        }
        if (req.url.path.endsWith('/project/PID2')) {
          return http.Response(
            jsonEncode({'title': 'Sodium', 'slug': 'sodium'}),
            200,
          );
        }
        return http.Response('{}', 404);
      }));
      final out = await lookupModrinthVersions([h1.toUpperCase(), h2]);
      expect(out.length, 2);
      expect(out[h1]!.projectId, 'PID1');
      expect(out[h1]!.english, 'Just Enough Items');
      expect(out[h2]!.slug, 'sodium');
      expect(calls.any((c) => c.contains('/version_files')), isTrue);
    });

    test('网络失败返回空 map，不抛异常', () async {
      setHttpClientFactoryForTesting(() => _fakeClient((_) => http.Response('err', 500)));
      final out = await lookupModrinthVersions(['c' * 40]);
      expect(out, isEmpty);
    });

    test('非法哈希被过滤', () async {
      var called = false;
      setHttpClientFactoryForTesting(() => _fakeClient((_) {
        called = true;
        return http.Response('{}', 200);
      }));
      final out = await lookupModrinthVersions(['not-a-hash']);
      expect(out, isEmpty);
      expect(called, isFalse);
    });
  });

  group('翻译前落表服务', () {
    late Directory tmp;
    late String path;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('capture_identity_test');
      path = '${tmp.path}${Platform.pathSeparator}$kResourceNamesFileName';
      resetHttpClientFactory();
    });
    tearDown(() {
      resetHttpClientFactory();
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('哈希命中 Modrinth 并补中文后写入映射表', () async {
      final h = 'd' * 40;
      setHttpClientFactoryForTesting(() => _fakeClient((req) {
        if (req.url.path.endsWith('/version_files')) {
          return http.Response(
            jsonEncode({h: {'project_id': 'PID'}}),
            200,
          );
        }
        if (req.url.path.endsWith('/project/PID')) {
          return http.Response(
            jsonEncode({'title': 'Mekanism', 'slug': 'mekanism'}),
            200,
          );
        }
        return http.Response('{}', 404);
      }));
      final result = await captureModIdentitiesBeforeTranslation(
        ['C:/games/mods/Mekanism.jar'],
        tablePath: path,
        hasher: (_) async => {'C:/games/mods/Mekanism.jar': h},
        zhLookup: (_) async => {'Mekanism': '通用机械'},
      );
      expect(result.scanned, 1);
      expect(result.identified, 1);
      expect(result.withChinese, 1);
      expect(result.written, 1);

      final table = ModNameTable.load(path);
      final rec = table.lookupByFileName('Mekanism.jar')!;
      expect(rec.english, 'Mekanism');
      expect(rec.chinese, '通用机械');
      expect(rec.projectId, 'PID');
      expect(rec.originalSha1, h);
    });

    test('Modrinth 未命中时返回统计、不写表、不抛错', () async {
      setHttpClientFactoryForTesting(() => _fakeClient((req) {
        if (req.url.path.endsWith('/version_files')) {
          return http.Response('{}', 200);
        }
        return http.Response('{}', 404);
      }));
      final result = await captureModIdentitiesBeforeTranslation(
        ['C:/mods/unknown.jar'],
        tablePath: path,
        hasher: (_) async => {'C:/mods/unknown.jar': 'e' * 40},
      );
      expect(result.scanned, 1);
      expect(result.identified, 0);
      expect(File(path).existsSync(), isFalse);
    });
  });
}

/// 极简假 http.Client，只实现 send。
class _FakeResponse extends http.StreamedResponse {
  _FakeResponse(http.Response r)
      : super(
          Stream<List<int>>.value(r.bodyBytes),
          r.statusCode,
          contentLength: r.bodyBytes.length,
          headers: r.headers,
        );
}

class _FakeClient extends http.BaseClient {
  final http.Response Function(http.BaseRequest) handler;
  _FakeClient(this.handler);
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async =>
      _FakeResponse(handler(request));
}

http.Client _fakeClient(http.Response Function(http.BaseRequest) handler) =>
    _FakeClient(handler);
