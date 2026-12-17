// options.txt 资源包指针清理回归：
//
// 整合包作者常在 overrides/options.txt 的 resourcePacks 里启用包内没带的
// 资源包（实测 TheFool 写了 7 条 `resources/xxx.zip`，包内根本没有该目录）。
// 装完启动时游戏会对每个不存在的包报错刷屏，玩家要手动去资源包页逐个关掉。
//
// 覆盖：
// - 内置条目 vanilla / mod_resources 恒保留
// - file/<名> 与 resources/<名> 两种写法的存在性判定
// - 只删确认不存在的条目；目录形式的资源包也算有效
// - 全空时补回 vanilla；判定失败 / 文件缺失时不改动
import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/core/workshop_apply.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('rp_prune'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  String p(String rel) =>
      '${tmp.path}${Platform.pathSeparator}${rel.replaceAll('/', Platform.pathSeparator)}';

  void putFile(String rel, [String body = 'x']) {
    final f = File(p(rel));
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(body);
  }

  List<String> readPacks() {
    final f = File(p('options.txt'));
    for (final line in f.readAsLinesSync()) {
      final t = line.trimLeft();
      if (!t.toLowerCase().startsWith('resourcepacks:')) continue;
      final raw = t.substring('resourcePacks:'.length).trim();
      final decoded = jsonDecode(raw);
      if (decoded is List) return decoded.map((e) => '$e').toList();
    }
    return const [];
  }

  test('vanilla / mod_resources 恒保留，缺失的 file/ 与 resources/ 被剔除', () {
    // 实际只有这些文件 / 目录存在。
    putFile('resourcepacks/Minecraft-Mod-Language-Modpack-Converted-1.20.1.zip');
    Directory(p('resourcepacks/MyPackDir')).createSync(recursive: true);
    final packs = [
      'vanilla',
      'mod_resources',
      'file/Minecraft-Mod-Language-Modpack-Converted-1.20.1.zip',
      // 作者写成 resources/ 前缀，但文件其实在 resourcepacks/ 根下 —— 认。
      'resources/Minecraft-Mod-Language-Modpack-Converted-1.20.1.zip',
      'MyPackDir',
      'resources/不存在的包.zip',
      'file/也不存在.zip',
    ];
    putFile('options.txt', 'resourcePacks:${jsonEncode(packs)}');

    final removed = pruneMissingResourcePacks(tmp.path);

    expect(removed, containsAll(<String>[
      'resources/不存在的包.zip',
      'file/也不存在.zip',
    ]));
    expect(removed, hasLength(2));
    expect(readPacks(), <String>[
      'vanilla',
      'mod_resources',
      'file/Minecraft-Mod-Language-Modpack-Converted-1.20.1.zip',
      'resources/Minecraft-Mod-Language-Modpack-Converted-1.20.1.zip',
      'MyPackDir',
    ]);
  });

  test('模组内置资源包（显示名 / 命名空间 id）不因目录里没文件被误删', () {
    final packs = [
      'vanilla',
      'mod_resources',
      'fabric',
      'Moonlight Mods Dynamic Assets',
      'somemod:builtin_pack',
      'file/gone.zip',
    ];
    putFile('options.txt', 'resourcePacks:${jsonEncode(packs)}');

    final removed = pruneMissingResourcePacks(tmp.path);

    expect(removed, <String>['file/gone.zip']);
    expect(readPacks(), <String>[
      'vanilla',
      'mod_resources',
      'fabric',
      'Moonlight Mods Dynamic Assets',
      'somemod:builtin_pack',
    ]);
  });

  test('resources/ 作为包内子目录前缀时，也认 resourcepacks/resources/', () {
    putFile('resourcepacks/resources/子目录包.zip');
    putFile(
      'options.txt',
      'resourcePacks:["vanilla","resources/子目录包.zip"]',
    );

    final removed = pruneMissingResourcePacks(tmp.path);

    expect(removed, isEmpty);
    expect(readPacks(), contains('resources/子目录包.zip'));
  });

  test('列表清空后补回 vanilla，且改写前留备份', () {
    putFile(
      'options.txt',
      'resourcePacks:["vanilla","file/gone1.zip","file/gone2.zip"]',
    );

    final removed = pruneMissingResourcePacks(tmp.path);

    expect(removed, hasLength(2));
    expect(readPacks(), <String>['vanilla']);
    // 改写前留了 .mcworkshop.bak，出问题可手动恢复。
    expect(File(p('options.txt.mcworkshop.bak')).existsSync(), isTrue);
  });

  test('没有可剔除项时不改盘、不返回', () {
    putFile('resourcepacks/ok.zip');
    putFile('options.txt', 'resourcePacks:["vanilla","file/ok.zip"]');
    final before = File(p('options.txt')).readAsStringSync();

    final removed = pruneMissingResourcePacks(tmp.path);

    expect(removed, isEmpty);
    expect(File(p('options.txt')).readAsStringSync(), before);
    expect(File(p('options.txt.mcworkshop.bak')).existsSync(), isFalse);
  });

  test('options.txt 不存在 / 无 resourcePacks 行 → 安全返回', () {
    expect(pruneMissingResourcePacks(tmp.path), isEmpty);
    putFile('options.txt', 'lang:zh_cn\nfov:0.5\n');
    expect(pruneMissingResourcePacks(tmp.path), isEmpty);
    // 行还在，内容未被破坏。
    expect(File(p('options.txt')).readAsStringSync(), contains('lang:zh_cn'));
  });

  test('resourcePacks 行 JSON 解析不了 → 原样保留', () {
    putFile('options.txt', 'resourcePacks:[broken json');
    expect(pruneMissingResourcePacks(tmp.path), isEmpty);
    expect(
      File(p('options.txt')).readAsStringSync(),
      contains('resourcePacks:[broken json'),
    );
  });
}
