// 数据安全回归：备份失败绝不能覆盖原文件；API Key 迁移失败绝不能清空明文。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/api_key_store.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/jar_utils.dart';
import 'package:test/test.dart';

void main() {
  group('备份失败 fail-closed', () {
    late Directory tmp;
    late String jar;
    const langEntry = 'assets/demo/lang/en_us.json';

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('failclosed_backup');
      jar = '${tmp.path}${Platform.pathSeparator}demo.jar';
      _writeJar(jar, {
        langEntry: utf8.encode('{"title":"Demo"}'),
      });
    });

    tearDown(() {
      if (tmp.existsSync()) tmp.deleteSync(recursive: true);
    });

    test('就地模式备份失败时抛异常且不改动原 jar', () async {
      // 预备一个已存在的 .disabled，并把 jar 所在目录设为不可写来触发备份失败。
      // 更可控的做法：让备份目标是一个「目录」，copySync 到目录必然失败。
      final disabled = '$jar.disabled';
      Directory(disabled).createSync(); // 目标变目录 -> File.copySync 抛异常

      final original = File(jar).readAsBytesSync();
      expect(
        () => repackJar(jar, langEntry, utf8.encode('{"title":"汉化"}'),
            inPlace: true),
        throwsA(isA<BackupFailedException>()),
      );
      expect(
        File(jar).readAsBytesSync(),
        original,
        reason: '备份失败时原 jar 必须逐字节不变',
      );

      // 异步路径同样 fail-closed
      await expectLater(
        repackJarAsync(jar, langEntry, utf8.encode('{"title":"汉化"}'),
            inPlace: true),
        throwsA(isA<BackupFailedException>()),
      );
      expect(File(jar).readAsBytesSync(), original);
    });

    test('就地模式备份成功时正常写回（未被 fail-closed 误伤）', () {
      final result = repackJar(
        jar,
        langEntry,
        utf8.encode('{"title":"汉化"}'),
        inPlace: true,
      );
      expect(result.backupPath, endsWith('demo.jar.disabled'));
      expect(File(result.outPath).existsSync(), isTrue);
      expect(readEntry(result.outPath, 'assets/demo/lang/zh_cn.json'), isNotEmpty);
    });

    test('非就地模式备份失败仍产出独立文件、原 jar 不动', () {
      Directory('$jar.disabled').createSync();
      final result = repackJar(
        jar,
        langEntry,
        utf8.encode('{"title":"汉化"}'),
        outDir: tmp.path,
      );
      expect(result.backupWarning, isNotNull);
      expect(result.outPath, endsWith('demo_zh_cn.jar'));
      expect(File(result.outPath).existsSync(), isTrue);
    });
  });

  group('API Key 迁移 fail-closed', () {
    test('写入失败：返回 false 且明文完好保留', () async {
      final cfg = AppConfig(dataDir: '.');
      cfg.engine.apiKey = 'sk-KEEP';
      cfg.extraApiKeys = 'sk-EXTRA';
      cfg.verifyApiKey = 'sk-VERIFY';

      final ok = await migrateKeysVerified(
        cfg,
        const [
          (slot: kPrefPrimary, value: 'sk-KEEP'),
          (slot: kPrefExtra, value: 'sk-EXTRA'),
        ],
        write: (slot, value) async => false, // 凭据库不可用
        read: (slot) async => null,
      );

      expect(ok, isFalse);
      expect(cfg.engine.apiKey, 'sk-KEEP');
      expect(cfg.extraApiKeys, 'sk-EXTRA');
      expect(cfg.verifyApiKey, 'sk-VERIFY', reason: '未触及的槽位也必须保留');
    });

    test('回读不一致：返回 false 且明文完好保留', () async {
      final cfg = AppConfig(dataDir: '.');
      cfg.engine.apiKey = 'sk-KEEP';

      final ok = await migrateKeysVerified(
        cfg,
        const [(slot: kPrefPrimary, value: 'sk-KEEP')],
        write: (slot, value) async => true, // 声称写入成功
        read: (slot) async => null, // 但回读不到 -> 判定失败
      );

      expect(ok, isFalse);
      expect(cfg.engine.apiKey, 'sk-KEEP');
    });

    test('全部写入并回读成功：返回 true 且清空明文', () async {
      final cfg = AppConfig(dataDir: '.');
      cfg.engine.apiKey = 'sk-P';
      cfg.extraApiKeys = 'sk-E';
      cfg.verifyApiKey = 'sk-V';
      final store = <String, String>{};

      final ok = await migrateKeysVerified(
        cfg,
        const [
          (slot: kPrefPrimary, value: 'sk-P'),
          (slot: kPrefExtra, value: 'sk-E'),
          (slot: kPrefVerify, value: 'sk-V'),
        ],
        write: (slot, value) async {
          store[slot] = value;
          return true;
        },
        read: (slot) async => store[slot],
      );

      expect(ok, isTrue);
      expect(cfg.engine.apiKey, isEmpty);
      expect(cfg.extraApiKeys, isEmpty);
      expect(cfg.verifyApiKey, isEmpty);
      expect(store[kPrefPrimary], 'sk-P');
    });
  });
}

void _writeJar(String path, Map<String, List<int>> entries) {
  final archive = Archive();
  entries.forEach((name, bytes) {
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  final encoded = ZipEncoder().encode(archive);
  if (encoded == null) throw Exception('构造测试 jar 失败');
  File(path).writeAsBytesSync(encoded);
}
