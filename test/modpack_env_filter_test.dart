// Modrinth env 三态分流回归：required 下载、unsupported 跳过、optional 单列。
// PCL ModModpack.vb 同款语义。覆盖解析纯函数 + 汉化资源分析层。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/modpack.dart';
import 'package:mc_localizer_flutter/core/modpack_resources.dart';
import 'package:test/test.dart';

List<int> _zip(Map<String, String> entries) {
  final archive = Archive();
  for (final e in entries.entries) {
    final bytes = utf8.encode(e.value);
    archive.addFile(ArchiveFile(e.key, bytes.length, bytes));
  }
  return ZipEncoder().encode(archive);
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('env_filter'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  final reqFile = {
    'path': 'mods/required.jar',
    'downloads': ['https://cdn.example/required.jar'],
    'env': {'client': 'required', 'server': 'required'},
    'fileSize': 100,
  };
  final optFile = {
    'path': 'mods/optional.jar',
    'downloads': ['https://cdn.example/optional.jar'],
    'env': {'client': 'optional', 'server': 'required'},
    'fileSize': 200,
  };
  final unsupFile = {
    'path': 'mods/serveronly.jar',
    'downloads': ['https://cdn.example/serveronly.jar'],
    'env': {'client': 'unsupported', 'server': 'required'},
    'fileSize': 300,
  };
  final plainFile = {
    'path': 'mods/plain.jar',
    'downloads': ['https://cdn.example/plain.jar'],
    'fileSize': 400,
  };

  group('mrpack env 解析', () {
    test('required / optional / unsupported / 无 env 默认 required', () {
      expect(mrpackEnvClient(reqFile), 'required');
      expect(mrpackEnvClient(optFile), 'optional');
      expect(mrpackEnvClient(unsupFile), 'unsupported');
      expect(mrpackEnvClient(plainFile), 'required');
    });

    test('env 直接写成字符串也能识别', () {
      expect(mrpackEnvClient({'path': 'a.jar', 'env': 'optional'}), 'optional');
      expect(
          mrpackEnvClient({'path': 'b.jar', 'env': 'unsupported'}), 'unsupported');
    });
  });

  group('汉化资源分析层 env 分流', () {
    test('unsupported 不进待下载，optional 单列，required 正常下载', () {
      final index = {
        'name': 'env包',
        'files': [reqFile, optFile, unsupFile, plainFile],
      };
      final p = '${tmp.path}${Platform.pathSeparator}env.mrpack';
      File(p).writeAsBytesSync(_zip({
        'modrinth.index.json': jsonEncode(index),
      }));
      final info = detectModpack(p);
      expect(info.kind, ModpackKind.mrpack);

      final report = analyzeModpackResources(info: info);
      final keys = report.mods.map((m) => m.key).toList();
      expect(keys, contains('mods/required.jar'));
      expect(keys, contains('mods/plain.jar'));
      expect(keys, isNot(contains('mods/serveronly.jar')),
          reason: 'client=unsupported 不应进待下载');
      expect(keys, isNot(contains('mods/optional.jar')),
          reason: 'client=optional 不应自动下载');
      expect(report.optionalMods.map((m) => m.key), contains('mods/optional.jar'),
          reason: 'optional 应单列供提示');
      expect(report.declaredModCount, 4);
    });
  });
}
