// 「仅补下」的工作目录复用判定回归：
// - 补下是增量语义，已解包的目录必须复用，不能删掉重解包
// - 完整一键汉化（fetchOnly=false）仍要清空重解包，不能复用
// - 没有工作目录 / 目录为空时不得误判为可复用
import 'dart:io';

import 'package:mc_localizer_flutter/core/modpack.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('mc_workshop_fetch_reuse_');
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  test('不存在的目录不算已解包', () {
    expect(isUnpackedWorkDir('${tmp.path}${Platform.pathSeparator}nope'), isFalse);
  });

  test('空目录不算已解包', () {
    final dir = Directory('${tmp.path}${Platform.pathSeparator}empty')..createSync();
    expect(isUnpackedWorkDir(dir.path), isFalse);
  });

  test('有 mods 目录即视为已解包', () {
    final dir = Directory('${tmp.path}${Platform.pathSeparator}pack')..createSync();
    Directory('${dir.path}${Platform.pathSeparator}mods').createSync();
    expect(isUnpackedWorkDir(dir.path), isTrue);
  });

  test('只有 manifest.json 也视为已解包（空 mods 的整合包）', () {
    final dir = Directory('${tmp.path}${Platform.pathSeparator}pack2')..createSync();
    File('${dir.path}${Platform.pathSeparator}manifest.json')
        .writeAsStringSync('{"minecraft":{}}');
    expect(isUnpackedWorkDir(dir.path), isTrue);
  });

  test('仅补下 + 已有工作目录 → 复用（不重新解包）', () {
    final dir = Directory('${tmp.path}${Platform.pathSeparator}pack3')..createSync();
    Directory('${dir.path}${Platform.pathSeparator}mods').createSync();
    expect(
      canReuseWorkDirForFetch(fetchOnly: true, unpackDir: dir.path),
      isTrue,
    );
  });

  test('完整一键汉化不复用工作目录（仍清空重解包）', () {
    final dir = Directory('${tmp.path}${Platform.pathSeparator}pack4')..createSync();
    Directory('${dir.path}${Platform.pathSeparator}mods').createSync();
    expect(
      canReuseWorkDirForFetch(fetchOnly: false, unpackDir: dir.path),
      isFalse,
    );
  });

  test('补下但还没解包过 → 不复用', () {
    expect(canReuseWorkDirForFetch(fetchOnly: true, unpackDir: null), isFalse);
    final dir = Directory('${tmp.path}${Platform.pathSeparator}pack5')..createSync();
    expect(
      canReuseWorkDirForFetch(fetchOnly: true, unpackDir: dir.path),
      isFalse,
    );
  });
}
