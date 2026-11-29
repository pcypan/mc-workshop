// 回归：中文整合包用 GBK 编码文件名且未设置 UTF-8 标志时，archive 严格 UTF-8
// 解码会抛 FormatException，导致整包识别/解包失败、扫描不到任何 Mod。
// 「沉浸战斗 v4.0.7」就是这种包（resourcepacks/沉浸战斗汉化.zip 等 5 个条目）。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/modpack.dart';
import 'package:mc_localizer_flutter/core/workshop_localizer.dart';
import 'package:test/test.dart';

/// 用 archive 生成标准 zip，再把其中某个 ASCII 名字的字节替换为 GBK 中文，
/// 保持长度一致（4 字节 ASCII → 2 个 GBK 汉字），同时清掉 UTF-8 标志位。
/// 这样 central/local header 的长度字段都不用改，得到一个真实的 GBK 包。
List<int> _makeGbkZip() {
  const asciiName = 'AAAA'; // 4 字节，替换为 2 个 GBK 汉字
  const gbkBytes = <int>[0xB3, 0xC7, 0xBD, 0xFC]; // 沉浸

  final ar = Archive();
  final lang = utf8.encode('{"block.demo.stone":"Stone"}');
  ar.addFile(ArchiveFile.bytes('mods/demo.jar', _tinyJar()));
  ar.addFile(ArchiveFile.bytes('manifest.json', utf8.encode('{"name":"GBK包","files":[]}')));
  ar.addFile(ArchiveFile.bytes(asciiName, utf8.encode('hello')));
  final bytes = ZipEncoder().encode(ar)!;

  // 在字节流里找到所有 ASCII 名字出现的位置并替换为 GBK 字节（local + central）。
  final nameAscii = asciiCodeUnits;
  for (var i = 0; i < bytes.length - nameAscii.length; i++) {
    var match = true;
    for (var j = 0; j < nameAscii.length; j++) {
      if (bytes[i + j] != nameAscii[j]) {
        match = false;
        break;
      }
    }
    if (match) {
      for (var j = 0; j < gbkBytes.length; j++) {
        bytes[i + j] = gbkBytes[j];
      }
    }
  }
  return bytes;
}

const List<int> asciiCodeUnits = [0x41, 0x41, 0x41, 0x41]; // AAAA

List<int> _tinyJar() {
  final ar = Archive();
  final bytes = utf8.encode('{"block.demo.stone":"Stone"}');
  ar.addFile(ArchiveFile.bytes('assets/demo/lang/en_us.json', bytes));
  return ZipEncoder().encode(ar)!;
}

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('gbk_zip'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('GBK 文件名 + 无 UTF-8 标志的整合包仍可识别、解包并扫到 Mod', () async {
    final pack = '${tmp.path}${Platform.pathSeparator}gbk.zip';
    File(pack).writeAsBytesSync(_makeGbkZip());

    final info = detectModpack(pack);
    expect(info.ok, isTrue, reason: info.error);
    expect(info.kind, ModpackKind.curseforge);

    final root = '${tmp.path}${Platform.pathSeparator}unpacked';
    final (_, msg, stats) = unpackModpack(pack, root);
    expect(stats.files, greaterThan(0), reason: msg);
    expect(
      File('$root${Platform.pathSeparator}mods${Platform.pathSeparator}demo.jar')
          .existsSync(),
      isTrue,
      reason: 'GBK 条目不应阻断其它条目解包',
    );

    final scan = await scanWorkshopDirectory(root, glossary: const {});
    expect(scan.entries.length, 1);
    expect(scan.entries.first.prep, isNotNull);
  });
}
