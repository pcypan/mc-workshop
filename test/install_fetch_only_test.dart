/// 安装整合包与一键汉化对齐的回归：
/// - CurseForge required=false 归入可选清单，不静默下载也不静默丢弃
/// - 仅补下模式跳过游戏环境准备与版本校验，只落 Mod/overrides
/// - 仅补下后重跑安装复用已下载文件（由 NetFile 校验保证，这里验证入口可重复）
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/mod_center.dart';
import 'package:mc_localizer_flutter/launcher/selfcontained_modpack.dart';

void _writeZip(String path, Map<String, List<int>> entries) {
  final archive = Archive();
  entries.forEach((name, bytes) {
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  File(path).writeAsBytesSync(ZipEncoder().encode(archive));
}

Map<String, dynamic> _cfManifest({
  required String name,
  required String mcVersion,
  required List<Map<String, dynamic>> files,
}) =>
    {
      'name': name,
      'minecraft': {
        'version': mcVersion,
        'modLoaders': [
          {'id': 'forge-47.2.0', 'primary': true},
        ],
      },
      'files': files,
      'overrides': 'overrides',
    };

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('install_fetch_only'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('CF required=false 不下载，回调可选清单', () async {
    final zip = '${tmp.path}${Platform.pathSeparator}optional.zip';
    _writeZip(zip, {
      'manifest.json': utf8.encode(jsonEncode(_cfManifest(
        name: 'optional-test',
        mcVersion: '1.20.1',
        files: [
          {'projectID': 915201, 'fileID': 7125700, 'required': false},
        ],
      ))),
    });
    final mcDir = '${tmp.path}${Platform.pathSeparator}mc';
    Directory(mcDir).createSync(recursive: true);

    List<String>? optional;
    final (count, name) = await installCurseforgePack(
      zip,
      mcDir,
      requireVersion: false,
      onOptionalMods: (paths) => optional = paths,
    );

    expect(name, 'optional-test');
    expect(count, 0);
    expect(optional, ['CurseForge #915201/7125700']);
    // 没走网络解析：不产生失败清单，也不留空 mod 文件。
    expect(Directory('$mcDir${Platform.pathSeparator}mods').existsSync(), isTrue);
  });

  test('仅补下模式跳过游戏环境准备与版本校验', () async {
    final zip = '${tmp.path}${Platform.pathSeparator}thin.zip';
    _writeZip(zip, {
      'manifest.json': utf8.encode(jsonEncode(_cfManifest(
        name: 'thin-pack',
        mcVersion: '99.99.99', // 本机肯定没装这个版本
        files: [
          {'projectID': 1, 'fileID': 2, 'required': false},
        ],
      ))),
    });
    final installRoot = '${tmp.path}${Platform.pathSeparator}installs';
    Directory(installRoot).createSync(recursive: true);

    // 普通安装会因版本缺失直接抛错；仅补下应顺利落到目标目录。
    await expectLater(
      installSelfContainedModpack(
        zip,
        installRoot,
        searchRoots: const [],
      ),
      throwsA(isA<Exception>()),
    );

    final result = await installSelfContainedModpack(
      zip,
      installRoot,
      searchRoots: const [],
      fetchOnly: true,
    );

    expect(result.name, 'thin-pack');
    expect(result.targetDir, contains('thin-pack'));
    expect(
        Directory('${result.targetDir}${Platform.pathSeparator}mods').existsSync(),
        isTrue);
    // 仅补下不建 versions/，游戏环境留到「继续安装」。
    expect(
        Directory('${result.targetDir}${Platform.pathSeparator}versions')
            .existsSync(),
        isFalse);

    // 再跑一次「继续安装」入口（仍是仅补下语义）不应报版本缺失。
    final again = await installSelfContainedModpack(
      zip,
      installRoot,
      searchRoots: const [],
      fetchOnly: true,
    );
    expect(again.fileCount, result.fileCount);
    // 首次非 fetchOnly 安装要真实拉一次版本清单来判定「99.99.99 不存在」，
    // 外网偶发抖动时会超过默认 30 秒；这类失败与被测逻辑无关，放宽超时。
  }, timeout: const Timeout(Duration(seconds: 120)));
}
