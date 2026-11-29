// 模组回收站数据层：列出 / 还原 / 彻底删除 / 清空。
import 'dart:io';

import 'package:mc_localizer_flutter/launcher/mod_manager.dart';
import 'package:mc_localizer_flutter/launcher/mod_trash.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  late String modsDir;
  late String trashDirPath;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('mod_trash_test_');
    modsDir = '${tmp.path}${Platform.pathSeparator}mods';
    Directory(modsDir).createSync(recursive: true);
    trashDirPath = trashDir(modsDir);
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  void put(String name, [String content = 'x']) {
    File('$modsDir${Platform.pathSeparator}$name').writeAsStringSync(content);
  }

  void putTrash(String name, [String content = 'x']) {
    Directory(trashDirPath).createSync(recursive: true);
    File('$trashDirPath${Platform.pathSeparator}$name')
        .writeAsStringSync(content);
  }

  test('trashMod 移入 .trash 后可被 listTrash 列出', () {
    put('a.jar');
    final moved = trashMod(
      ModEntry(
        fileName: 'a.jar',
        path: '$modsDir${Platform.pathSeparator}a.jar',
        enabled: true,
        sizeBytes: 1,
        modId: 'a',
        modName: 'A',
        modVersion: '',
        loaderKind: '未知',
        hasZhCn: false,
      ),
    );
    expect(moved, contains('.trash'));

    final entries = listTrash(modsDir);
    expect(entries, hasLength(1));
    expect(entries.single.displayName, 'a.jar');
    expect(entries.single.keepDisabled, isFalse);
    expect(
      entries.single.restorePath,
      '$modsDir${Platform.pathSeparator}a.jar',
    );
  });

  test('restoreTrash：还原回 mods 目录', () {
    put('a.jar');
    trashMod(
      ModEntry(
        fileName: 'a.jar',
        path: '$modsDir${Platform.pathSeparator}a.jar',
        enabled: true,
        sizeBytes: 1,
        modId: 'a',
        modName: 'A',
        modVersion: '',
        loaderKind: '未知',
        hasZhCn: false,
      ),
    );
    expect(
      File('$modsDir${Platform.pathSeparator}a.jar').existsSync(),
      isFalse,
    );

    final restored = restoreTrash(modsDir, listTrash(modsDir).single);
    expect(restored, '$modsDir${Platform.pathSeparator}a.jar');
    expect(File(restored).existsSync(), isTrue);
    expect(listTrash(modsDir), isEmpty);
  });

  test('restoreTrash：同名冲突时自动加 .restored 后缀，不覆盖', () {
    put('a.jar', 'original');
    trashMod(
      ModEntry(
        fileName: 'a.jar',
        path: '$modsDir${Platform.pathSeparator}a.jar',
        enabled: true,
        sizeBytes: 8,
        modId: 'a',
        modName: 'A',
        modVersion: '',
        loaderKind: '未知',
        hasZhCn: false,
      ),
    );
    put('a.jar', 'newer'); // 还原前又有同名文件（例如重新安装了新版）

    final restored = restoreTrash(modsDir, listTrash(modsDir).single);
    expect(restored, endsWith('a.restored.jar'));
    expect(
      File('$modsDir${Platform.pathSeparator}a.jar').readAsStringSync(),
      'newer',
      reason: '已有文件不能被覆盖',
    );
    expect(File(restored).readAsStringSync(), 'original');
  });

  test('.disabled 语义保留：还原后仍为禁用态', () {
    put('a.jar.disabled');
    trashMod(
      ModEntry(
        fileName: 'a.jar.disabled',
        path: '$modsDir${Platform.pathSeparator}a.jar.disabled',
        enabled: false,
        sizeBytes: 1,
        modId: 'a',
        modName: 'A',
        modVersion: '',
        loaderKind: '未知',
        hasZhCn: false,
      ),
    );
    final entries = listTrash(modsDir);
    expect(entries.single.keepDisabled, isTrue);

    final restored = restoreTrash(modsDir, entries.single);
    expect(restored, endsWith('a.jar.disabled'));
  });

  test('彻底删除与清空：不可恢复但仍如实返回数量', () {
    putTrash('a.jar');
    putTrash('b.jar');
    putTrash('c.jar');

    expect(listTrash(modsDir), hasLength(3));
    deleteTrashEntry(listTrash(modsDir).first);
    expect(listTrash(modsDir), hasLength(2));

    final n = clearTrash(modsDir);
    expect(n, 2);
    expect(listTrash(modsDir), isEmpty);
  });

  test('空回收站：listTrash 返回空列表，不抛异常', () {
    expect(listTrash(modsDir), isEmpty);
    expect(clearTrash(modsDir), 0);
  });
}
