// Mod 在线更新检查：汉化保护（核心）+ 普通更新判定 + 版本比较 + 无身份兜底。
import 'dart:io';

import 'package:mc_localizer_flutter/core/mod_names.dart';
import 'package:mc_localizer_flutter/core/mod_update_checker.dart';
import 'package:mc_localizer_flutter/launcher/mod_center.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late String tablePath;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('mod_update_checker_test');
    tablePath = '${tmp.path}${Platform.pathSeparator}$kModsNameFileName';
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  CenterFile remote(String version, {String sha1 = 'remotesha'}) => CenterFile(
        name: 'demo-$version.jar',
        url: 'https://example.com/demo-$version.jar',
        size: 100,
        sha1: sha1,
        version: version,
        releaseType: 'release',
        gameVersions: const ['1.20.1'],
        loaders: const ['forge'],
      );

  Future<List<CenterFile>> Function(CenterItem) fakeFetch(List<CenterFile> files) =>
      (_) async => files;

  ModView view({
    String fileName = 'demo.jar',
    String modVersion = '1.0.0',
    String path = '',
    String modId = '',
  }) =>
      ModView(
        path: path.isEmpty ? '${tmp.path}${Platform.pathSeparator}$fileName' : path,
        fileName: fileName,
        modVersion: modVersion,
        modId: modId,
      );

  group('汉化保护（最重要）', () {
    test('身份表哈希与当前哈希不一致 → 标记需重译，绝不返回可更新', () async {
      final table = ModNameTable();
      table.put('demo.jar', const ModNameRecord(
        english: 'Demo',
        projectId: 'demoProject',
        originalSha1: 'original_hash', // 翻译前的原版哈希
        source: kModNameSourceModrinth,
      ));
      expect(table.save(tablePath), isTrue);

      final results = await checkModUpdates(
        [view(modVersion: '1.0.0')],
        identityTablePath: tablePath,
        gameVersion: '1.20.1',
        loader: 'forge',
        hashOf: (_) async => 'localized_hash', // 改写过 ≠ original
        fetchFiles: fakeFetch([remote('2.0.0')]),
      );

      expect(results.length, 1);
      expect(results.first.status, ModUpdateStatus.localizedNeedRetranslate);
      expect(results.first.canUpdate, isFalse); // 关键：不可直接更新
      expect(results.first.needsRetranslate, isTrue);
      // localized 是给 UI 用的独立标记：更新按钮据此改成「更新并重译」。
      expect(results.first.localized, isTrue);
      expect(results.first.latest?.version, '2.0.0');
      expect(results.first.note, contains('丢失中文'));
    });

    test('localized 参与序列化；旧缓存缺字段时按状态兜底', () {
      const info = ModUpdateInfo(
        filePath: 'C:/mods/a.jar',
        fileName: 'a.jar',
        status: ModUpdateStatus.localizedNeedRetranslate,
        localized: true,
      );
      final back = ModUpdateInfo.fromJson(info.toJson());
      expect(back.localized, isTrue);

      // 1.7.28 之前的缓存没有 localized 字段，只能看状态推断。
      final legacy = ModUpdateInfo.fromJson(const {
        'filePath': 'C:/mods/b.jar',
        'fileName': 'b.jar',
        'status': 'localizedNeedRetranslate',
      });
      expect(legacy.localized, isTrue);

      // 普通可更新不该被误判成已汉化。
      final plain = ModUpdateInfo.fromJson(const {
        'filePath': 'C:/mods/c.jar',
        'fileName': 'c.jar',
        'status': 'hasUpdate',
      });
      expect(plain.localized, isFalse);
    });

    test('哈希一致（未被汉化）且远端更新 → 普通可更新', () async {
      final table = ModNameTable();
      table.put('demo.jar', const ModNameRecord(
        english: 'Demo',
        projectId: 'demoProject',
        originalSha1: 'same_hash',
        source: kModNameSourceModrinth,
      ));
      expect(table.save(tablePath), isTrue);

      final results = await checkModUpdates(
        [view(modVersion: '1.0.0')],
        identityTablePath: tablePath,
        hashOf: (_) async => 'same_hash', // 与身份表一致 = 原版未改
        fetchFiles: fakeFetch([remote('2.0.0', sha1: 'remote2')]),
      );

      expect(results.first.status, ModUpdateStatus.hasUpdate);
      expect(results.first.canUpdate, isTrue);
    });

    test('远端只剩其它 MC 版本 → noCompatible，不给更新入口', () async {
      final table = ModNameTable();
      table.put('demo.jar', const ModNameRecord(
        english: 'Demo',
        projectId: 'demoProject',
        originalSha1: 'same_hash',
        source: kModNameSourceModrinth,
      ));
      expect(table.save(tablePath), isTrue);

      // 远端只有 1.21.1 的文件，实例是 1.20.1：绝不能降级挑一个新版本装进去。
      final onlyNewer = CenterFile(
        name: 'demo-2.0.0.jar',
        url: 'https://example.com/demo-2.0.0.jar',
        size: 100,
        sha1: 'sha-new',
        version: '2.0.0',
        releaseType: 'release',
        gameVersions: const ['1.21.1'],
        loaders: const ['forge'],
      );
      final results = await checkModUpdates(
        [view(modVersion: '1.0.0')],
        identityTablePath: tablePath,
        gameVersion: '1.20.1',
        loader: 'forge',
        hashOf: (_) async => 'same_hash',
        fetchFiles: fakeFetch([onlyNewer]),
      );

      expect(results.first.status, ModUpdateStatus.noCompatible);
      expect(results.first.canUpdate, isFalse);
      expect(results.first.note, contains('不会跨版本更新'));
    });

    test('同版本但加载器不符（fabric 文件 + forge 实例）→ noCompatible', () async {
      final table = ModNameTable();
      table.put('demo.jar', const ModNameRecord(
        english: 'Demo',
        projectId: 'demoProject',
        originalSha1: 'same_hash',
        source: kModNameSourceModrinth,
      ));
      expect(table.save(tablePath), isTrue);

      final fabricOnly = CenterFile(
        name: 'demo-2.0.0-fabric.jar',
        url: 'https://example.com/demo-2.0.0-fabric.jar',
        size: 100,
        sha1: 'sha-f',
        version: '2.0.0',
        releaseType: 'release',
        gameVersions: const ['1.20.1'],
        loaders: const ['fabric'],
      );
      final results = await checkModUpdates(
        [view(modVersion: '1.0.0')],
        identityTablePath: tablePath,
        gameVersion: '1.20.1',
        loader: 'forge',
        hashOf: (_) async => 'same_hash',
        fetchFiles: fakeFetch([fabricOnly]),
      );

      expect(results.first.status, ModUpdateStatus.noCompatible);
      expect(results.first.canUpdate, isFalse);
    });

    test('无身份记录 + .disabled 伴生 → 保守跳过（疑似汉化/禁用）', () async {
      final results = await checkModUpdates(
        [view()],
        identityTablePath: tablePath, // 空表
        hashOf: (_) async => 'whatever',
        fetchFiles: fakeFetch([remote('2.0.0')]),
        disabledExists: (_) => true, // 有伴生备份
      );
      expect(results.first.status, ModUpdateStatus.noIdentity);
      expect(results.first.note, contains('跳过更新'));
    });
  });

  group('版本判定', () {
    setUp(() {
      final table = ModNameTable();
      table.put('demo.jar', const ModNameRecord(
        english: 'Demo',
        projectId: 'demoProject',
        originalSha1: 'same_hash',
        source: kModNameSourceModrinth,
      ));
      table.save(tablePath);
    });

    test('本地版本 >= 远端 → 已是最新', () async {
      final results = await checkModUpdates(
        [view(modVersion: '2.1.0')],
        identityTablePath: tablePath,
        hashOf: (_) async => 'same_hash',
        fetchFiles: fakeFetch([remote('2.0.0')]),
      );
      expect(results.first.status, ModUpdateStatus.upToDate);
    });

    test('远端哈希命中当前文件 → 已是最新（即使版本号解析失败）', () async {
      final results = await checkModUpdates(
        [view(modVersion: 'weird')],
        identityTablePath: tablePath,
        hashOf: (_) async => 'MATCHED',
        fetchFiles: fakeFetch([remote('9.9.9', sha1: 'matched')]),
      );
      expect(results.first.status, ModUpdateStatus.upToDate);
    });

    test('带 MC 版本前缀的 mod 版本不被误判为落后（47.2.0 vs 1.20.1-…）', () async {
      // 本地 `1.20.1-forge-47.2.0` 与远端 `47.2.0` 是同一版本，
      // 旧逻辑取第一组数字 1.20.1 < 47.2.0 会误报可更新。
      final results = await checkModUpdates(
        [view(modVersion: '1.20.1-forge-47.2.0')],
        identityTablePath: tablePath,
        gameVersion: '1.20.1',
        hashOf: (_) async => 'same_hash',
        fetchFiles: fakeFetch([remote('47.2.0')]),
      );
      expect(results.first.status, ModUpdateStatus.upToDate);
    });

    test('剥掉 MC 版本前缀后确实落后 → 仍报可更新', () async {
      final results = await checkModUpdates(
        [view(modVersion: '1.20.1-forge-47.2.0')],
        identityTablePath: tablePath,
        gameVersion: '1.20.1',
        hashOf: (_) async => 'same_hash',
        fetchFiles: fakeFetch([remote('47.3.0')]),
      );
      expect(results.first.status, ModUpdateStatus.hasUpdate);
    });

    test('MC 版本在尾部的版本号（v3.0.0+1.20.1）不误判', () async {
      final results = await checkModUpdates(
        [view(modVersion: 'v3.0.0+1.20.1')],
        identityTablePath: tablePath,
        gameVersion: '1.20.1',
        hashOf: (_) async => 'same_hash',
        fetchFiles: fakeFetch([remote('3.0.0')]),
      );
      expect(results.first.status, ModUpdateStatus.upToDate);
    });

    test('按 MC 版本 + 加载器挑适配版本，而非单纯第一个', () async {
      final files = [
        CenterFile(
          name: 'demo-fabric.jar',
          url: 'https://example.com/f.jar',
          version: '3.0.0',
          gameVersions: const ['1.19.2'],
          loaders: const ['fabric'],
        ),
        remote('2.0.0'), // forge 1.20.1
      ];
      final results = await checkModUpdates(
        [view(modVersion: '1.0.0')],
        identityTablePath: tablePath,
        gameVersion: '1.20.1',
        loader: 'forge',
        hashOf: (_) async => 'same_hash',
        fetchFiles: fakeFetch(files),
      );
      expect(results.first.latest?.version, '2.0.0');
    });
  });

  group('容错', () {
    test('无 projectId → noIdentity，不抛异常', () async {
      final table = ModNameTable();
      table.put('demo.jar', const ModNameRecord(
        english: 'Demo',
        // 无 projectId
        source: kModNameSourceMcmod,
      ));
      table.save(tablePath);

      final results = await checkModUpdates(
        [view()],
        identityTablePath: tablePath,
        hashOf: (_) async => 'h',
        fetchFiles: fakeFetch([remote('2.0.0')]),
      );
      expect(results.first.status, ModUpdateStatus.noIdentity);
    });

    test('网络失败 → 单个 error，不影响其它 mod', () async {
      final table = ModNameTable();
      table.put('ok.jar', const ModNameRecord(
        english: 'OK',
        projectId: 'okProject',
        originalSha1: 'same',
        source: kModNameSourceModrinth,
      ));
      table.put('bad.jar', const ModNameRecord(
        english: 'Bad',
        projectId: 'badProject',
        originalSha1: 'same',
        source: kModNameSourceModrinth,
      ));
      table.save(tablePath);

      final results = await checkModUpdates(
        [view(fileName: 'bad.jar'), view(fileName: 'ok.jar', modVersion: '1.0.0')],
        identityTablePath: tablePath,
        hashOf: (_) async => 'same',
        fetchFiles: (item) async {
          if (item.id == 'badProject') throw Exception('network down');
          return [remote('2.0.0')];
        },
      );
      expect(results[0].status, ModUpdateStatus.error);
      expect(results[1].status, ModUpdateStatus.hasUpdate);
    });

    test('单个 mod 列表为空 → 直接返回空', () async {
      final results = await checkModUpdates(
        const [],
        identityTablePath: tablePath,
      );
      expect(results, isEmpty);
    });
  });

  group('jar 元数据反查（无身份表兜底）', () {
    test('身份表无 projectId 时，读 jar modId 反查到项目 → 能查更新', () async {
      final table = ModNameTable();
      table.put('demo.jar', const ModNameRecord(
        english: 'Demo',
        // 故意无 projectId
        source: kModNameSourceMcmod,
      ));
      table.save(tablePath);

      JarIdentity? sawIdentity;
      final results = await checkModUpdates(
        [view(modVersion: '1.0.0')],
        identityTablePath: tablePath,
        gameVersion: '1.20.1',
        loader: 'forge',
        hashOf: (_) async => 'h',
        fetchFiles: fakeFetch([remote('2.0.0')]),
        readJarIdentity: (_) => const JarIdentity(modId: 'demomod', version: '1.0.0'),
        resolveProject: (identity, {loader = ""}) async {
          sawIdentity = identity;
          return const ResolvedProject(platform: 'modrinth', projectId: 'demoProject');
        },
      );

      expect(sawIdentity?.modId, 'demomod');
      expect(results.first.status, ModUpdateStatus.hasUpdate);
      expect(results.first.latest?.version, '2.0.0');
    });

    test('jar 也没 modId → 仍 noIdentity', () async {
      final results = await checkModUpdates(
        [view()],
        identityTablePath: '',
        readJarIdentity: (_) => const JarIdentity(),
        resolveProject: (identity, {loader = ""}) async =>
            const ResolvedProject(platform: '', projectId: ''),
      );
      expect(results.first.status, ModUpdateStatus.noIdentity);
      expect(results.first.note, contains('jar 内元数据'));
    });

    test('反查抛异常 → 不崩，返回 noIdentity', () async {
      final results = await checkModUpdates(
        [view()],
        identityTablePath: '',
        readJarIdentity: (_) => const JarIdentity(modId: 'x'),
        resolveProject: (identity, {loader = ""}) async => throw StateError('net'),
      );
      expect(results.first.status, ModUpdateStatus.noIdentity);
    });

    test('有 projectId 时不触发 jar 反查', () async {
      final table = ModNameTable();
      table.put('demo.jar', const ModNameRecord(
        english: 'Demo',
        projectId: 'demoProject',
        originalSha1: 'same',
        source: kModNameSourceModrinth,
      ));
      table.save(tablePath);

      var called = false;
      final results = await checkModUpdates(
        [view()],
        identityTablePath: tablePath,
        hashOf: (_) async => 'same',
        fetchFiles: fakeFetch([remote('1.0.0')]),
        readJarIdentity: (_) {
          called = true;
          return const JarIdentity();
        },
      );
      expect(called, isFalse);
      expect(results.first.status, ModUpdateStatus.upToDate);
    });
  });
}
