// 清单检测顺序回归：MCBBS 包常同时带一个带 addons 的 manifest.json，
// 若先判 manifest.json 会误判成 CurseForge（取错版本/加载器）。
// PCL ModModpack.vb 把 mcbbs.packmeta / mmc-pack.json 放在 manifest.json 之前。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/modpack.dart';
import 'package:mc_localizer_flutter/launcher/mod_center.dart'
    show packManifestMcVersion;
import 'package:mc_localizer_flutter/launcher/selfcontained_modpack.dart';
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
  setUp(() => tmp = Directory.systemTemp.createTempSync('mf_order'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  String pack(String name, Map<String, String> entries) {
    final p = '${tmp.path}${Platform.pathSeparator}$name';
    File(p).writeAsBytesSync(_zip(entries));
    return p;
  }

  // MCBBS 清单：版本与加载器只在这里声明，且带自己的 files。
  final mcbbsMeta = jsonEncode({
    'name': 'MCBBS双清单包',
    'manifest': {
      'mcVersion': '1.20.1',
      'loader': 'forge-47.2.0',
    },
    'files': [
      {'projectID': 11, 'fileID': 22},
    ],
  });
  // 同包里被扫描到的 CurseForge 风格 manifest.json（带 addons）。
  // 若先判它，版本会变成 1.19.2、加载器 forge-43.0.0 —— 典型误判。
  final misleadingManifest = jsonEncode({
    'name': '错误识别名',
    'addons': [
      {'id': 'forge', 'version': '43.0.0'},
    ],
    'minecraft': {
      'version': '1.19.2',
      'modLoaders': [
        {'id': 'forge-43.0.0', 'primary': true},
      ],
    },
    'files': [
      {'projectID': 99, 'fileID': 99},
    ],
  });

  group('清单检测顺序', () {
    test('汉化 detectModpack：双清单包应识别为 MCBBS 而非 CurseForge', () {
      final info = detectModpack(pack('dual.zip', {
        'manifest.json': misleadingManifest,
        'mcbbs.packmeta': mcbbsMeta,
      }));
      expect(info.kind, ModpackKind.mcbbs,
          reason: '双清单包被误判成 ${info.kind}');
      expect(info.mcVersion, '1.20.1');
    });

    test('汉化 detectModpack：仅带 addons 的 manifest.json 也应识别为 MCBBS', () {
      // 真实 MCBBS manifest.json：带 addons，MC 版本在 manifest.mcVersion。
      final mcbbsManifest = jsonEncode({
        'name': 'MCBBS单清单包',
        'manifest': {
          'mcVersion': '1.20.1',
          'loader': 'forge-47.2.0',
        },
        'addons': [
          {'id': 'forge', 'version': '47.2.0'},
        ],
        'files': [],
      });
      final info = detectModpack(pack('addons.zip', {
        'manifest.json': mcbbsManifest,
      }));
      expect(info.kind, ModpackKind.mcbbs,
          reason: '带 addons 的 manifest 应判 MCBBS，实际 ${info.kind}');
      expect(info.mcVersion, '1.20.1',
          reason: '应从 manifest.mcVersion 取版本，而非 CF minecraft.version');
    });

    test('安装 readPackRequirement：双清单包应取 MCBBS 的版本与加载器', () {
      final req = readPackRequirement(pack('dual_install.zip', {
        'manifest.json': misleadingManifest,
        'mcbbs.packmeta': mcbbsMeta,
      }));
      expect(req.mcVersion, '1.20.1');
      expect(req.loader, 'forge');
      expect(req.loaderVersion, '47.2.0');
    });

    test('安装 readPackRequirement：纯 CurseForge 包仍识别为 CurseForge', () {
      final cfOnly = jsonEncode({
        'name': '纯CF包',
        'minecraft': {
          'version': '1.18.2',
          'modLoaders': [
            {'id': 'forge-40.2.0', 'primary': true},
          ],
        },
        'files': [],
      });
      final req = readPackRequirement(pack('cf_only.zip', {
        'manifest.json': cfOnly,
      }));
      expect(req.mcVersion, '1.18.2');
      expect(req.loader, 'forge');
      expect(req.loaderVersion, '40.2.0');
    });

    test('下载阶段 packManifestMcVersion：MCBBS manifest 取 manifest.mcVersion', () {
      final m = jsonDecode(jsonEncode({
        'name': 'MCBBS包',
        'manifest': {'mcVersion': '1.20.1'},
        'addons': [
          {'id': 'forge', 'version': '47.2.0'},
        ],
        'minecraft': {'version': '1.19.2'},
      })) as Map;
      expect(packManifestMcVersion(m), '1.20.1',
          reason: '带 addons 应从 manifest.mcVersion 取，而非 CF minecraft.version');
    });

    test('下载阶段 packManifestMcVersion：纯 CF manifest 取 minecraft.version', () {
      final m = jsonDecode(jsonEncode({
        'minecraft': {'version': '1.18.2'},
      })) as Map;
      expect(packManifestMcVersion(m), '1.18.2');
    });
  });
}
