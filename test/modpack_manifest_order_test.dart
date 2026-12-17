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

  // 回归：真实遇到的新版 mcbbs.packmeta（manifestVersion 2）。
  // 版本与加载器只写在 addons 数组里，顶层没有 mcVersion 等字段，
  // 旧解析会得到空版本 → 安装报「整合包未声明 Minecraft 版本」。
  final v2Meta = jsonEncode({
    'manifestType': 'minecraftModpack',
    'manifestVersion': 2,
    'name': 'TheFool',
    'version': '0.1.1',
    'author': '流霜雾影',
    'addons': [
      {'id': 'game', 'version': '1.20.1'},
      {'id': 'forge', 'version': '47.3.12'},
    ],
    'libraries': [],
    'files': [
      {'path': 'config/a.txt', 'type': 'addon'},
    ],
    'settings': {'install_mods': true},
    'launchInfo': {'minMemory': 10715},
  });

  group('新版 mcbbs.packmeta（addons 结构）', () {
    test('mcbbsMcVersion 从 addons 的 game 条目取版本', () {
      final m = jsonDecode(v2Meta) as Map;
      expect(mcbbsMcVersion(m), '1.20.1');
    });

    test('mcbbsLoader 从 addons 的 forge 条目取加载器与版本', () {
      final m = jsonDecode(v2Meta) as Map;
      expect(mcbbsLoader(m), ('forge', '47.3.12'));
    });

    test('mcbbsMcVersion 兼容旧字段优先级高于 addons', () {
      final m = jsonDecode(jsonEncode({
        'manifest': {'mcVersion': '1.19.2'},
        'addons': [
          {'id': 'game', 'version': '1.20.1'},
        ],
      })) as Map;
      expect(mcbbsMcVersion(m), '1.19.2');
    });

    test('mcbbsMcVersion 对无版本信息的清单返回空串', () {
      final m = jsonDecode(jsonEncode({'name': 'x', 'files': []})) as Map;
      expect(mcbbsMcVersion(m), '');
    });

    test('汉化 detectModpack：新版 packmeta 能读出 1.20.1 / forge', () {
      final info = detectModpack(pack('thefool.zip', {
        'mcbbs.packmeta': v2Meta,
      }));
      expect(info.kind, ModpackKind.mcbbs);
      expect(info.mcVersion, '1.20.1', reason: '旧解析会得到空版本');
      expect(info.loader, contains('forge'));
    });

    test('安装 readPackRequirement：新版 packmeta 取到 1.20.1 + forge 47.3.12', () {
      final req = readPackRequirement(pack('thefool_install.zip', {
        'mcbbs.packmeta': v2Meta,
      }));
      expect(req.mcVersion, '1.20.1', reason: '修复前此处为空，导致安装直接失败');
      expect(req.loader, 'forge');
      expect(req.loaderVersion, '47.3.12');
    });

    test('下载阶段 packManifestMcVersion：新版 addons 结构取 game 版本', () {
      final m = jsonDecode(v2Meta) as Map;
      expect(packManifestMcVersion(m), '1.20.1');
    });
  });
}
