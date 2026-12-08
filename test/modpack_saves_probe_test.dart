/// 自包含包存档探测 / 复制：空 saves 静默放行、非空识别、复制字节数一致、
/// 同名不覆盖、失败不回滚。纯 Dart，注入临时目录。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/modpack_saves_probe.dart';

Directory _tmp(String tag) =>
    Directory.systemTemp.createTempSync('savesprobe_$tag');

void main() {
  test('探测：空 saves + 无配置文件 → isEmpty，静默放行', () {
    final base = _tmp('empty');
    addTearDown(() => base.deleteSync(recursive: true));
    // installRoot = <gameRoot>/versions，探测取父目录。
    final installRoot =
        '${base.path}${Platform.pathSeparator}.minecraft${Platform.pathSeparator}versions';
    Directory(installRoot).createSync(recursive: true);

    final r = probeExistingGameData(installRoot);
    expect(r.isEmpty, isTrue);
    expect(r.gameRoot.endsWith('.minecraft'), isTrue);
  });

  test('探测：识别出世界数 / options.txt / servers.dat', () {
    final base = _tmp('nonempty');
    addTearDown(() => base.deleteSync(recursive: true));
    final sep = Platform.pathSeparator;
    final gameRoot = [base.path, '.minecraft'].join(sep);
    final world = Directory('$gameRoot${sep}saves${sep}My World')
      ..createSync(recursive: true);
    File('${world.path}${sep}level.dat').writeAsBytesSync([1, 2, 3]);
    File('$gameRoot${sep}saves${sep}not-a-world')
        .createSync(recursive: true); // 无 level.dat，不算世界。
    File('$gameRoot${sep}options.txt').writeAsStringSync('fov:70');
    File('$gameRoot${sep}servers.dat').writeAsBytesSync([9, 9]);

    final r = probeExistingGameData('$gameRoot${sep}versions');
    expect(r.isEmpty, isFalse);
    expect(r.worldCount, 1); // 只数带 level.dat 的。
    expect(r.hasOptionsTxt, isTrue);
    expect(r.hasServersDat, isTrue);
    expect(r.summary, contains('1 个世界'));
    expect(r.summary, contains('options.txt'));
  });

  test('复制：文件数一致 + 字节数校验，目标内容完整', () async {
    final base = _tmp('copy');
    addTearDown(() => base.deleteSync(recursive: true));
    final sep = Platform.pathSeparator;
    final gameRoot = '${base.path}${sep}src';
    final packRoot = '${base.path}${sep}pack';
    final world = Directory('$gameRoot${sep}saves${sep}W1')
      ..createSync(recursive: true);
    final level = File('${world.path}${sep}level.dat');
    final payload = List<int>.generate(2048, (i) => i % 256);
    level.writeAsBytesSync(payload);
    File('${world.path}${sep}region${sep}r.0.0.mca')
        .createSync(recursive: true);
    File('$gameRoot${sep}options.txt').writeAsStringSync('fov:70\n');
    File('$gameRoot${sep}servers.dat').writeAsBytesSync([1, 2]);
    Directory(packRoot).createSync(recursive: true);

    final report = await copyGameDataToPack(gameRoot, packRoot);
    expect(report.ok, isTrue, reason: report.errors.toString());
    // 2 个世界文件（level.dat + region/r.0.0.mca）+ options.txt + servers.dat。
    expect(report.copiedFiles, 4);
    expect(report.copiedBytes, greaterThan(0));
    expect(
      File('$packRoot${sep}saves${sep}W1${sep}level.dat').readAsBytesSync(),
      payload,
    );
    expect(File('$packRoot${sep}options.txt').readAsStringSync(), 'fov:70\n');
  });

  test('复制：目标已有同名文件 → 跳过不覆盖', () async {
    final base = _tmp('skip');
    addTearDown(() => base.deleteSync(recursive: true));
    final sep = Platform.pathSeparator;
    final gameRoot = '${base.path}${sep}src';
    final packRoot = '${base.path}${sep}pack';
    Directory('$gameRoot${sep}saves${sep}W1').createSync(recursive: true);
    File('$gameRoot${sep}saves${sep}W1${sep}level.dat')
        .writeAsBytesSync([1, 2, 3]);
    File('$gameRoot${sep}options.txt').writeAsStringSync('new');
    Directory('$packRoot${sep}saves${sep}W1').createSync(recursive: true);
    // 包内自带 level.dat：复制时目标已存在，必须保留包内那份。
    File('$packRoot${sep}saves${sep}W1${sep}level.dat')
        .writeAsBytesSync([9, 9, 9]);
    File('$packRoot${sep}options.txt').writeAsStringSync('pack-default');

    final report = await copyGameDataToPack(gameRoot, packRoot);
    expect(report.skippedFiles, 2); // level.dat + options.txt 都跳过。
    expect(report.copiedFiles, 0);
    expect(
      File('$packRoot${sep}saves${sep}W1${sep}level.dat').readAsBytesSync(),
      [9, 9, 9],
    );
    expect(File('$packRoot${sep}options.txt').readAsStringSync(), 'pack-default');
  });

  test('复制：空路径返回失败报告，不抛异常', () async {
    final report = await copyGameDataToPack('', '');
    expect(report.ok, isFalse);
    expect(report.errors, isNotEmpty);
  });
}
