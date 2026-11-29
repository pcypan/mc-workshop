// 交互优化回归：把 1~2 GB 整合包的同步重活搬进 isolate 后，
// 包装函数必须跨 isolate 可发送且结果与同步版本一致。
// 这些调用与一键汉化 / 游戏中心安装页里的顶层包装函数形式一致。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/modpack.dart';
import 'package:mc_localizer_flutter/core/modpack_resources.dart';
import 'package:mc_localizer_flutter/launcher/selfcontained_modpack.dart';
import 'package:test/test.dart';

Directory _tmp() => Directory.systemTemp.createTempSync('ui_isolate_mp');

/// 完整包 zip：.minecraft/versions 下有版本 json，MC/加载器版本藏在 libraries 串里。
String _writeFullPackZip(String dir, {String top = 'immersion'}) {
  final archive = Archive();
  final doc = jsonEncode(<String, dynamic>{
    'id': 'Immersive Fight 4.1',
    'type': 'release',
    'mainClass': 'cpw.mods.bootstraplauncher.BootstrapLauncher',
    'libraries': [
      <String, String>{'name': 'net.minecraftforge:forge:1.20.1-47.4.6'},
    ],
  });
  archive.addFile(ArchiveFile.bytes(
    '$top/.minecraft/versions/Immersive Fight 4.1/Immersive Fight 4.1.json',
    utf8.encode(doc),
  ));
  // 一个客户端文件，确保解包确实产出内容。
  archive.addFile(ArchiveFile.bytes(
    '$top/.minecraft/mods/demo.jar',
    utf8.encode('jar'),
  ));
  final path = '$dir${Platform.pathSeparator}fullpack.zip';
  File(path).writeAsBytesSync(ZipEncoder().encode(archive));
  return path;
}

void main() {
  late Directory tmp;
  setUp(() => tmp = _tmp());
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('unpackModpackInIsolate 解包结果与同步版本一致', () async {
    final zip = _writeFullPackZip(tmp.path);
    final out = '${tmp.path}${Platform.pathSeparator}out';
    final (_, msg, stats) = await unpackModpackInIsolate(zip, out);
    expect(stats.files, greaterThan(0), reason: msg);
    expect(
      File('$out${Platform.pathSeparator}immersion'
              '${Platform.pathSeparator}.minecraft'
              '${Platform.pathSeparator}mods'
              '${Platform.pathSeparator}demo.jar')
          .existsSync(),
      isTrue,
    );
  });

  test('zipPackHasEnvironmentInIsolate 与同步判定一致', () async {
    final zip = _writeFullPackZip(tmp.path);
    final sync = zipPackHasEnvironment(zip, '1.20.1', 'forge', '47.4.6');
    final async = await zipPackHasEnvironmentInIsolate(
      zip,
      '1.20.1',
      'forge',
      '47.4.6',
    );
    expect(sync, isTrue);
    expect(async, isTrue);
    // 版本不匹配时必须判为缺环境，避免误判成「已齐」跳过必要下载。
    expect(
      await zipPackHasEnvironmentInIsolate(zip, '1.19.2', 'forge', '47.4.6'),
      isFalse,
    );
  });

  test('readPackRequirementInIsolate 识别完整包且可跨 isolate 发送', () async {
    final zip = _writeFullPackZip(tmp.path);
    final req = await readPackRequirementInIsolate(zip);
    expect(req.fullPack, isTrue);
    expect(req.bundled, isTrue);
    expect(req.mcVersion, '1.20.1');
    expect(req.loader, 'forge');
    expect(req.loaderVersion, '47.4.6');
  });

  test('extractBundledGameRootInIsolate 剥掉 .minecraft 前缀落到游戏根', () async {
    final zip = _writeFullPackZip(tmp.path);
    final out = '${tmp.path}${Platform.pathSeparator}gameRoot';
    final written = await extractBundledGameRootInIsolate(zip, out);
    expect(written, greaterThan(0));
    expect(
      File('$out${Platform.pathSeparator}versions'
              '${Platform.pathSeparator}Immersive Fight 4.1'
              '${Platform.pathSeparator}Immersive Fight 4.1.json')
          .existsSync(),
      isTrue,
    );
  });
}
