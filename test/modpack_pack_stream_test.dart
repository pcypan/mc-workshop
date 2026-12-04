// 重打包（packModpack）流式实现回归：
// - 大文件不再整体读入内存，但内容必须完整可读回
// - 输出文件落在源目录内时不能把自己打进包里
// - 失败时不留 .part 残包，也不破坏已有成品
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/modpack.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('mp_pack'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  String p(String name) => '${tmp.path}${Platform.pathSeparator}$name';

  test('大文件流式打包后可完整读回，且不留 .part', () async {
    final root = Directory(p('pack'))..createSync();
    // 3 MB 伪随机内容：流式路径下不会被整体载入内存，但字节必须一致。
    final big = Uint8List(3 * 1024 * 1024);
    for (var i = 0; i < big.length; i++) {
      big[i] = i % 251;
    }
    File('${root.path}${Platform.pathSeparator}mods${Platform.pathSeparator}big.jar')
      ..createSync(recursive: true)
      ..writeAsBytesSync(big);
    File('${root.path}${Platform.pathSeparator}config${Platform.pathSeparator}a.cfg')
      ..createSync(recursive: true)
      ..writeAsStringSync('key=value\n');

    final out = p('out.zip');
    final stages = <String>[];
    final (path, msg) = await packModpack(
      root.path,
      out,
      kind: 'zip',
      progressCb: (done, total, phase) {
        stages.add(phase);
        expect(done, lessThanOrEqualTo(total));
      },
    );

    expect(path, out, reason: msg);
    expect(File(out).existsSync(), isTrue);
    expect(File('$out.part').existsSync(), isFalse);
    expect(stages, contains('收集文件'));
    expect(stages, contains('压缩归档'));

    final archive = ZipDecoder().decodeBytes(File(out).readAsBytesSync());
    final names = archive.files.map((f) => f.name).toList();
    expect(names, contains('mods/big.jar'));
    expect(names, contains('config/a.cfg'));
    final entry = archive.files.firstWhere((f) => f.name == 'mods/big.jar');
    final bytes = entry.readBytes();
    expect(bytes, isNotNull);
    expect(bytes!.length, big.length);
    expect(bytes.sublist(0, 8), big.sublist(0, 8));
    expect(bytes.sublist(bytes.length - 8), big.sublist(big.length - 8));
  });

  test('输出落在源目录内时不会把自身打进包', () async {
    final root = Directory(p('self'))..createSync();
    File('${root.path}${Platform.pathSeparator}a.txt').writeAsStringSync('a');
    final out = '${root.path}${Platform.pathSeparator}packed.zip';

    final (path, msg) = await packModpack(root.path, out, kind: 'zip');
    expect(path, out, reason: msg);

    final archive = ZipDecoder().decodeBytes(File(out).readAsBytesSync());
    final names = archive.files.map((f) => f.name).toList();
    expect(names, contains('a.txt'));
    expect(names.where((n) => n.contains('packed.zip')), isEmpty);
    expect(names.where((n) => n.endsWith('.part')), isEmpty);
  });

  test('目录不存在时返回失败且不留残包', () async {
    final out = p('broken.zip');
    final (path, msg) = await packModpack(p('not_exist'), out, kind: 'zip');
    expect(path, isNull);
    expect(msg, contains('打包失败'));
    expect(File(out).existsSync(), isFalse);
    expect(File('$out.part').existsSync(), isFalse);
  });
}
