// installModpack 流式 + isolate 回归：精简字节保留清单与 overrides，
// 剔除无关大文件，且下游能正常按 mrpack / manifest 分派。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/launcher/mod_center.dart'
    show slimPackBytesInIsolate;
import 'package:test/test.dart';

List<int> _zip(Map<String, List<int>> entries) {
  final archive = Archive();
  for (final e in entries.entries) {
    archive.addFile(ArchiveFile(e.key, e.value.length, e.value));
  }
  return ZipEncoder().encode(archive);
}

Map<String, List<int>> _unzip(List<int> bytes) {
  final zip = ZipDecoder().decodeBytes(bytes);
  return {for (final f in zip.files) f.name: f.content};
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('slim_bytes'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('精简后保留 mrpack 清单与 overrides，剔除无关大文件', () async {
    final index = jsonEncode({
      'name': '精简测试包',
      'files': [
        {'path': 'mods/a.jar'},
      ],
    });
    final p = '${tmp.path}${Platform.pathSeparator}slim.mrpack';
    File(p).writeAsBytesSync(_zip({
      'modrinth.index.json': utf8.encode(index),
      'overrides/config/options.txt': utf8.encode('gamma=1.0'),
      'client-overrides/mods/local.jar': [1, 2, 3],
      'mods/huge-unused.jar': List<int>.filled(1024, 7),
      'server-overrides/server.properties': utf8.encode('motd=x'),
    }));

    final slim = await slimPackBytesInIsolate(p);
    final entries = _unzip(slim);
    expect(entries.containsKey('modrinth.index.json'), isTrue);
    expect(entries.containsKey('overrides/config/options.txt'), isTrue);
    expect(entries.containsKey('client-overrides/mods/local.jar'), isTrue);
    expect(entries.containsKey('mods/huge-unused.jar'), isFalse,
        reason: '无关的 mods/ 大 jar 不应进精简包');
    expect(entries.containsKey('server-overrides/server.properties'), isFalse,
        reason: 'server-overrides 不应进客户端精简包');
    expect(utf8.decode(entries['modrinth.index.json']!), contains('精简测试包'));
  });

  test('精简后保留 manifest.json（CurseForge/MCBBS 通用）', () async {
    final p = '${tmp.path}${Platform.pathSeparator}cf.zip';
    File(p).writeAsBytesSync(_zip({
      'manifest.json': utf8.encode(jsonEncode({
        'name': 'CF包',
        'minecraft': {'version': '1.18.2'},
      })),
      'overrides/config/x.cfg': utf8.encode('v=1'),
      'mods/unneeded.jar': [9, 9, 9],
    }));
    final slim = await slimPackBytesInIsolate(p);
    final entries = _unzip(slim);
    expect(entries.containsKey('manifest.json'), isTrue);
    expect(entries.containsKey('overrides/config/x.cfg'), isTrue);
    expect(entries.containsKey('mods/unneeded.jar'), isFalse);
  });
}
