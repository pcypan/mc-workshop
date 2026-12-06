// 整合包一键汉化端到端：解包目录 → 一键汉化（内置资源包）→ 重打包，
// 验证汉化资源包确实随整合包一起分发，安装后自带汉化。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/modpack.dart';
import 'package:mc_localizer_flutter/core/one_click_flow.dart';
import 'package:test/test.dart';

void _writeJar(String path, Map<String, String> lang) {
  final archive = Archive();
  final bytes = utf8.encode(const JsonEncoder.withIndent('  ').convert(lang));
  archive.addFile(ArchiveFile('assets/demo/lang/en_us.json', bytes.length, bytes));
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(ZipEncoder().encode(archive));
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('mp_e2e'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('一键汉化的资源包会被重打包打进整合包 zip', () async {
    final sep = Platform.pathSeparator;
    // 模拟已解包的整合包目录：mods/ 里有 jar，modrinth.index.json 存在。
    final unpack = Directory('${tmp.path}${sep}unpacked')
      ..createSync(recursive: true);
    final mods = Directory('${unpack.path}${sep}mods')
      ..createSync(recursive: true);
    _writeJar('${mods.path}${sep}demo.jar', {
      'item.demo.stone': 'Stone',
      'item.demo.dirt': 'Dirt',
    });
    File('${unpack.path}$sep$mrpackIndex').writeAsStringSync(jsonEncode({
      'formatVersion': 1,
      'game': 'minecraft',
      'versionId': '1.0.0',
      'name': '测试包',
      'files': <dynamic>[],
      'dependencies': <String, dynamic>{},
    }));

    final cfg = AppConfig(dataDir: '${tmp.path}${sep}data')
      ..useBuiltinGlossary = false;

    // 步骤 2：一键汉化。
    final result = await runModpackOneClickLocalize(
      cfg: cfg,
      unpackDir: unpack.path,
      gameVersion: '1.20.4',
      backend: (flat) async => (
        flat.map((k, v) => MapEntry(k, v == 'Stone' ? '石头' : '泥土')),
        const <String>[],
      ),
    );
    expect(result.ok, isTrue, reason: result.error);
    expect(File(result.packPath!).existsSync(), isTrue);

    // 步骤 3：一键重打包（把解包目录打成 zip），同时收集进度回调。
    final outZip = '${tmp.path}$sep汉化整合包.mrpack';
    final progresses = <(int, int, String)>[];
    final (path, msg) = await packModpack(
      unpack.path,
      outZip,
      kind: 'mrpack',
      index: detectModpack(unpack.path).index,
      progressCb: (done, total, phase) => progresses.add((done, total, phase)),
    );
    expect(path, isNotNull, reason: msg);
    // 进度回调：至少触发收集文件 + 压缩归档两阶段，最终 done==total。
    expect(progresses, isNotEmpty);
    expect(progresses.map((p) => p.$3), contains('收集文件'));
    expect(progresses.map((p) => p.$3), contains('压缩归档'));
    expect(progresses.last.$1, progresses.last.$2);
    for (var i = 1; i < progresses.length; i++) {
      expect(progresses[i].$1, greaterThanOrEqualTo(progresses[i - 1].$1));
    }
    final zip = ZipDecoder().decodeBytes(File(outZip).readAsBytesSync());
    final names = zip.files.map((f) => f.name).toList();

    // 关键断言：内置汉化包在最终整合包里。
    expect(
      names.any((n) => n.contains('resourcepacks/') && n.endsWith('.zip')),
      isTrue,
      reason: '内置汉化包未随整合包打包：$names',
    );
    // mrpack 规范要求实例文件落在 overrides/ 下：HMCL / PCL / PrismLauncher
    // 都只解压 /overrides 与 /client-overrides，放在根目录它们看不到，
    // 而 files[] 里 downloads 为空的条目会被跳过 → 装出来是空实例。
    expect(names, contains('overrides/mods/demo.jar'));
    expect(names, contains(mrpackIndex));
  });
}
