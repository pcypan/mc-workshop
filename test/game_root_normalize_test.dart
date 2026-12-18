/// 「游戏目录被点到单个实例上」的回归：
///
/// 版本管理里自包含整合包条目的 root 是包内实例目录
/// （`<.minecraft>/versions/<包名>`）。旧版本在版本库点选这类条目时直接把它
/// 写回 `launcher.json` 的 minecraftDir，结果启动页只剩这一个整合包，其它
/// 整合包全"消失"。这里锁定两件事：
///   1. `gameRootForDir` 能把实例目录（包括自包含包根）还原成外层游戏根；
///   2. `defaultWorkDirFor` 在拿到被污染的游戏根时也能还原，不再拼出
///      `…/versions/<包名>/versions/<id>` 这种怪路径。
///
/// 纯 Dart：注入临时目录，不碰真实磁盘、不联网。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/instance.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('game_root_'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  String join(List<String> parts) => parts.join(Platform.pathSeparator);

  /// 造一个自包含整合包：`<mc>/versions/<包名>/versions/<版本>/<版本>.json`。
  String makeSelfContainedPack(
    String mcRoot,
    String pack, {
    String version = '1.20.1-forge-47.4.0',
    String? mcVersion,
  }) {
    final packRoot = join([mcRoot, 'versions', pack]);
    final vDir = join([packRoot, 'versions', version]);
    Directory(vDir).createSync(recursive: true);
    File(join([vDir, '$version.json'])).writeAsStringSync(
      '{"id":"$version","inheritsFrom":"${mcVersion ?? '1.20.1'}"}',
    );
    return packRoot;
  }

  group('gameRootForDir', () {
    test('版本目录（…/versions/<id>）→ 还原成 .minecraft 根', () {
      final mcRoot = join([tmp.path, '.minecraft']);
      final vDir = join([mcRoot, 'versions', '1.20.1-forge-47.4.0']);
      Directory(vDir).createSync(recursive: true);
      File(join([vDir, '1.20.1-forge-47.4.0.json']))
          .writeAsStringSync('{"id":"1.20.1-forge-47.4.0"}');
      expect(gameRootForDir(vDir), mcRoot);
    });

    test('自包含整合包根（…/versions/<包名>）→ 还原成外层 .minecraft 根', () {
      // 真实包根里嵌有 versions/<版本>/<版本>.json；它的父级 versions/
      // 属于外层游戏根，不能停在包答案。
      final mcRoot = join([tmp.path, '.minecraft']);
      final packRoot = makeSelfContainedPack(mcRoot, 'DeceasedCraft_Beta');
      expect(gameRootForDir(packRoot), mcRoot);
    });

    test('自包含包根与外层普通版本并存时，仍还原成外层 .minecraft 根', () {
      final mcRoot = join([tmp.path, '.minecraft']);
      final regular = join([mcRoot, 'versions', '1.20.1']);
      Directory(regular).createSync(recursive: true);
      File(join([regular, '1.20.1.json'])).writeAsStringSync('{"id":"1.20.1"}');
      final packRoot = makeSelfContainedPack(mcRoot, 'MyPack');
      expect(gameRootForDir(packRoot), mcRoot);
    });

    test('versions 目录本身也还原成外层 .minecraft 根', () {
      final mcRoot = join([tmp.path, '.minecraft']);
      makeSelfContainedPack(mcRoot, 'MyPack');
      expect(gameRootForDir(join([mcRoot, 'versions'])), mcRoot);
    });

    test('常规 .minecraft 根原样返回', () {
      final mcRoot = join([tmp.path, '.minecraft']);
      makeSelfContainedPack(mcRoot, 'DeceasedCraft_Beta');
      expect(gameRootForDir(mcRoot), mcRoot);
    });

    test('空的 versions 目录（没有版本 json）不当作实例目录', () {
      final mcRoot = join([tmp.path, '.minecraft']);
      Directory(join([mcRoot, 'versions'])).createSync(recursive: true);
      expect(gameRootForDir(mcRoot), mcRoot);
    });

    test('普通版本目录（versions/<id>/<id>.json）同样还原成 .minecraft 根', () {
      final mcRoot = join([tmp.path, '.minecraft']);
      final vDir = join([mcRoot, 'versions', '26.3']);
      Directory(vDir).createSync(recursive: true);
      File(join([vDir, '26.3.json'])).writeAsStringSync('{"id":"26.3"}');
      expect(gameRootForDir(vDir), mcRoot);
    });

    test('不存在的路径 / 空串原样返回，不造目录', () {
      expect(gameRootForDir(''), '');
      final ghost = join([tmp.path, 'ghost']);
      expect(gameRootForDir(ghost), ghost);
    });
  });

  group('defaultWorkDirFor 面对被污染的游戏根', () {
    test('minecraftDir 指到某版本的目录时，仍按真正的 .minecraft 根解析', () {
      final mcRoot = join([tmp.path, '.minecraft']);
      // 被误写进 minecraftDir 的形态：`…/versions/26.3`。
      final vDir = join([mcRoot, 'versions', '26.3']);
      Directory(vDir).createSync(recursive: true);
      File(join([vDir, '26.3.json'])).writeAsStringSync('{"id":"26.3"}');
      // 再放一个普通版本 `versions/1.20.1-forge-47.4.0` 作为 selectedVersion。
      final target = join([mcRoot, 'versions', '1.20.1-forge-47.4.0']);
      Directory(target).createSync(recursive: true);
      File(join([target, '1.20.1-forge-47.4.0.json']))
          .writeAsStringSync('{"id":"1.20.1-forge-47.4.0"}');

      // 被污染：minecraftDir = 版本目录。
      final d = defaultWorkDirFor(vDir, '1.20.1-forge-47.4.0');
      expect(d, target);
      expect(isVersionsDirPath(d), isFalse);
    });

    test('正常游戏根 + 选中版本：仍返回 versions/<id>', () {
      final mcRoot = join([tmp.path, '.minecraft']);
      final vDir = join([mcRoot, 'versions', '26.3']);
      Directory(vDir).createSync(recursive: true);
      expect(defaultWorkDirFor(mcRoot, '26.3'), vDir);
    });

    test('正常游戏根 + 选中项不存在：退回游戏根', () {
      final mcRoot = join([tmp.path, '.minecraft']);
      Directory(mcRoot).createSync(recursive: true);
      expect(defaultWorkDirFor(mcRoot, '不存在的版本'), mcRoot);
    });
  });
}
