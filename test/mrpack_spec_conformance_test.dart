// mrpack 规范一致性回归：
//
// 对照 Modrinth 官方 mrpack 规范（modrinth.index.json + 可选 overrides/）
// 与 HMCL / PCL / PrismLauncher / Modrinth App 四方源码的实际行为，
// 锁住两条容易被改坏的规则：
//
// ① 重打包 mrpack 时，实例文件必须落在 overrides/ 下。
//    四方启动器都只解压 /overrides 与 /client-overrides
//    （HMCL: ModrinthInstallTask 的 subDirectories = ["/client-overrides", "/overrides"]），
//    放在 zip 根目录的文件它们根本看不到；且 files[] 里 downloads 为空的条目
//    会被跳过（HMCL: `if (file.downloads().isEmpty()) continue;`），
//    结果就是装出来是空实例——只有游戏本体和加载器，Mod / config 全丢。
//
// ② 产物不得包含 modrinth.toml。
//    mrpack 规范里没有这个文件，四方源码搜 `modrinth.toml` 全部零命中；
//    同名文件在 Modrinth 生态里指单个 mod 项目的发布清单，与整合包无关。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/modpack.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('mrpack_spec'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  String p(String name) => '${tmp.path}${Platform.pathSeparator}$name';

  /// 造一个「汉化工作目录」形态：overrides 已被提升到根，实例文件在根下。
  Directory makeWorkDir() {
    final root = Directory(p('work'))..createSync(recursive: true);
    Directory('${root.path}${Platform.pathSeparator}mods')
        .createSync(recursive: true);
    Directory('${root.path}${Platform.pathSeparator}config')
        .createSync(recursive: true);
    Directory('${root.path}${Platform.pathSeparator}kubejs')
        .createSync(recursive: true);
    File(
      '${root.path}${Platform.pathSeparator}mods${Platform.pathSeparator}a.jar',
    ).writeAsStringSync('jar-a');
    File(
      '${root.path}${Platform.pathSeparator}config${Platform.pathSeparator}c.toml',
    ).writeAsStringSync('x=1');
    File(
      '${root.path}${Platform.pathSeparator}kubejs${Platform.pathSeparator}s.js',
    ).writeAsStringSync('// k');
    return root;
  }

  test('重打包 mrpack：实例文件必须落在 overrides/ 下', () async {
    final root = makeWorkDir();
    final out = p('out.mrpack');
    final (path, msg) = await packModpack(root.path, out, kind: 'mrpack');
    expect(path, isNotNull, reason: msg);

    final archive = ZipDecoder().decodeBytes(File(out).readAsBytesSync());
    final names = archive.files.map((f) => f.name).toList();

    // 规范要求：Mod / config / kubejs 都在 overrides/ 下。
    expect(names, contains('overrides/mods/a.jar'));
    expect(names, contains('overrides/config/c.toml'));
    expect(names, contains('overrides/kubejs/s.js'));
    // 索引仍在根目录。
    expect(names, contains('modrinth.index.json'));
    // 根目录不能有实例文件——否则第三方启动器解压不到。
    expect(names, isNot(contains('mods/a.jar')));
    expect(names, isNot(contains('config/c.toml')));
  });

  test('重打包 mrpack：索引的 dependencies 必须带 minecraft', () async {
    final root = makeWorkDir();
    final out = p('out2.mrpack');
    final (path, msg) = await packModpack(
      root.path,
      out,
      kind: 'mrpack',
      index: {
        'formatVersion': 1,
        'game': 'minecraft',
        'versionId': '1.0.0',
        'name': '测试',
        'files': <dynamic>[],
        'dependencies': {'minecraft': '1.20.1', 'forge': '47.4.0'},
      },
    );
    expect(path, isNotNull, reason: msg);

    final archive = ZipDecoder().decodeBytes(File(out).readAsBytesSync());
    final f = archive.files.firstWhere((e) => e.name == 'modrinth.index.json');
    final idx =
        jsonDecode(utf8.decode(f.content as List<int>)) as Map<String, dynamic>;
    final deps = idx['dependencies'] as Map<String, dynamic>;
    // HMCL 的 ModrinthManifest.validate() 要求 dependencies.minecraft 非空，
    // 缺了直接抛 JsonParseException，装不上。
    expect(deps['minecraft'], '1.20.1');
    expect(deps['forge'], '47.4.0');
  });

  test('重打包 mrpack：产物不含 modrinth.toml', () async {
    final root = makeWorkDir();
    final out = p('out3.mrpack');
    final (path, msg) = await packModpack(root.path, out, kind: 'mrpack');
    expect(path, isNotNull, reason: msg);

    final archive = ZipDecoder().decodeBytes(File(out).readAsBytesSync());
    final names = archive.files.map((e) => e.name).toList();
    expect(names, isNot(contains('modrinth.toml')));
  });

  test('重打包 zip（完整包 / 汉化包）：仍是扁平根目录结构', () async {
    // kind='zip' 不是 mrpack 规范，走的是「解压即玩」形态，
    // 不能被上面的 overrides 改动带偏。
    final root = makeWorkDir();
    final out = p('out4.zip');
    final (path, msg) = await packModpack(root.path, out, kind: 'zip');
    expect(path, isNotNull, reason: msg);

    final archive = ZipDecoder().decodeBytes(File(out).readAsBytesSync());
    final names = archive.files.map((e) => e.name).toList();
    expect(names, contains('mods/a.jar'));
    expect(names, contains('config/c.toml'));
    expect(names, isNot(contains('overrides/mods/a.jar')));
  });

  test('工坊自身能装回重打包产物（解包时 overrides 提升到根）', () async {
    final root = makeWorkDir();
    final out = p('out5.mrpack');
    final (path, msg) = await packModpack(root.path, out, kind: 'mrpack');
    expect(path, isNotNull, reason: msg);

    final dest = p('installed');
    Directory(dest).createSync(recursive: true);
    final (_, unpackMsg, _) = unpackModpack(out, dest);
    expect(unpackMsg, contains('已解包'));
    // 工坊安装端必须仍能拿到实例文件。
    expect(
      File('$dest${Platform.pathSeparator}mods${Platform.pathSeparator}a.jar')
          .existsSync(),
      isTrue,
    );
    expect(
      File(
        '$dest${Platform.pathSeparator}kubejs${Platform.pathSeparator}s.js',
      ).existsSync(),
      isTrue,
    );
  });
}
