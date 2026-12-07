/// 汉化指纹与台账：确认「汉化产物不会被当成原版重下」这条底线。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/localized_marker.dart';

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('localized_marker_test_');
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  File writeJar(String name, {bool withMarker = false}) {
    final archive = Archive();
    archive.addFile(
      ArchiveFile.bytes(
        'assets/demo/lang/en_us.json',
        utf8.encode('{"item.demo":"Demo"}'),
      ),
    );
    if (withMarker) {
      addMarkerToArchive(
        archive,
        const LocalizedMarker(
          lang: 'assets/demo/lang/zh_cn.json',
          sourceName: 'demo.jar',
          sourceSize: 12345,
        ),
      );
    }
    final f = File('${tmp.path}${Platform.pathSeparator}$name');
    f.writeAsBytesSync(ZipEncoder().encode(archive));
    return f;
  }

  test('写进 jar 的标记能读回来', () {
    final f = writeJar('demo.jar', withMarker: true);
    final marker = readMarkerFromJar(f.path);
    expect(marker, isNotNull);
    expect(marker!.lang, 'assets/demo/lang/zh_cn.json');
    expect(marker.sourceName, 'demo.jar');
    expect(hasMarkerInJar(f.path), isTrue);
  });

  test('普通 jar 没有标记', () {
    final f = writeJar('plain.jar');
    expect(readMarkerFromJar(f.path), isNull);
    expect(hasMarkerInJar(f.path), isFalse);
  });

  test('_zh_cn 命名的汉化产物直接判定为已处理', () {
    final f = writeJar('demo_zh_cn.jar');
    expect(looksHandled(f.path), isTrue);
  });

  test('同目录存在 _zh_cn 时原版路径无需重下', () {
    final original = writeJar('demo.jar');
    writeJar('demo_zh_cn.jar');
    expect(looksHandled(original.path), isTrue);
  });

  test('存在 .disabled 备份时原版无需重下', () {
    final f = writeJar('demo.jar');
    File('${f.path}.disabled').writeAsStringSync('backup');
    expect(looksHandled(f.path), isTrue);
  });

  test('原地汉化的同名 jar 靠 jar 内标记识别', () {
    final f = writeJar('demo.jar', withMarker: true);
    // deep 模式才读 zip；台账未记录时这是最后一道。
    expect(looksHandled(f.path), isTrue);
  });

  test('台账记录后可 O(1) 命中，且能落盘重载', () {
    final ledger = LocalizedLedger.init(tmp.path);
    final f = writeJar('demo.jar', withMarker: true);
    ledger.record(f.path, lang: 'assets/demo/lang/zh_cn.json');
    expect(LocalizedLedger.instance!.contains(f.path), isTrue);
    expect(looksHandled(f.path, deep: false), isTrue);

    // 重新从磁盘加载（模拟下次启动）。
    final again = LocalizedLedger.init(tmp.path);
    expect(again.contains(f.path), isTrue);
  });

  test('台账 forget 后不再命中（走回文件名启发式）', () {
    final ledger = LocalizedLedger.init(tmp.path);
    final f = writeJar('demo.jar');
    ledger.record(f.path);
    expect(ledger.contains(f.path), isTrue);
    ledger.forget(f.path);
    expect(ledger.contains(f.path), isFalse);
    expect(looksHandled(f.path), isFalse);
  });
}
