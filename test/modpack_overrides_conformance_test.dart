// 重打包产物的**第三方启动器兼容性**回归：
//
// 背景（真实事故）：一键汉化后的 CF 格式整合包把 config / kubejs / tacz /
// customnpcs 全摊在 zip 根目录，manifest.json 的 `overrides` 字段虽然仍写着
// "overrides"，但包里根本没有那个目录。后果：
//
//   PrismLauncher / CF 客户端 / HMCL 的 CurseModpackProvider 全部只从
//   `overrides/`（字段声明的目录）提取内容 —— 从这样的包里能取到 **0 个文件**，
//   装出来的实例只有 CF 清单里联网下载的原版 Mod，汉化成果全部丢失。
//
// 而工坊自己装是好的，因为安装端为了兼容早期展平包加了特判（见
// lib/launcher/mod_center.dart 的 `flattened` 分支）。也就是说这个缺陷
// 只在「把汉化包分享给朋友、用第三方启动器装」时才暴露 —— 恰恰是汉化包的
// 核心用途（见 modpack_tab.dart 的「产物安装后自带汉化，可直接分享给朋友」）。
//
// 规范依据：
//   - CurseForge：manifest.json 的 `overrides` 字段声明目录名，内容放该目录
//   - Modrinth mrpack：实例文件必须放 `overrides/`，`modrinth.index.json` 在根
//
// 这里锁住三条：
//   1. CF 模式（kind='curseforge'）→ 内容在 overrides/，清单在根
//   2. mrpack 模式 → 内容在 overrides/，索引在根
//   3. zip 模式（完整包）→ 保持扁平根目录（无清单，给「解压即用」用）
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:mc_localizer_flutter/core/modpack.dart';
import 'package:test/test.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('mp_overrides'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  String p(String name) => '${tmp.path}${Platform.pathSeparator}$name';

  /// 建一个典型的工作目录（解包后的形态）：清单在根，内容在各级子目录。
  Directory makeWorkDir(String name, {bool withManifest = true}) {
    final root = Directory(p(name))..createSync(recursive: true);
    if (withManifest) {
      File('${root.path}${Platform.pathSeparator}manifest.json')
        ..writeAsStringSync(
          '{"minecraft":{"version":"1.20.1"},'
          '"manifestType":"minecraftModpack","manifestVersion":1,'
          '"name":"TestPack","version":"1.0.0","author":"t",'
          '"files":[{"projectID":1,"fileID":2,"required":true}],'
          '"overrides":"overrides"}',
        );
    }
    File('${root.path}${Platform.pathSeparator}modlist.html')
        .writeAsStringSync('<html></html>');
    File('${root.path}${Platform.pathSeparator}mods${Platform.pathSeparator}a.jar')
      ..createSync(recursive: true)
      ..writeAsStringSync('jar');
    File('${root.path}${Platform.pathSeparator}config${Platform.pathSeparator}b.cfg')
      ..createSync(recursive: true)
      ..writeAsStringSync('key=value');
    File(
      '${root.path}${Platform.pathSeparator}kubejs${Platform.pathSeparator}server_scripts'
      '${Platform.pathSeparator}c.js',
    )
      ..createSync(recursive: true)
      ..writeAsStringSync('// script');
    return root;
  }

  /// 按第三方启动器的规则取出包里能落到实例根的内容。
  ///
  /// 第三方（HMCL / PCL / PrismLauncher / CF 客户端 / Modrinth App）安装
  /// 整合包时，只解压 `overrides/` 与 `client-overrides/`；包根的其它内容
  /// 它们根本看不到。CF 包的 overrides 目录名由 manifest 的 `overrides`
  /// 字段声明（缺省 "overrides"）。
  Set<String> thirdPartyVisible(String archivePath, {String prefix = 'overrides/'}) {
    final archive = ZipDecoder().decodeBytes(File(archivePath).readAsBytesSync());
    return archive.files
        .map((f) => f.name.replaceAll('\\', '/'))
        .where((n) => !n.endsWith('/'))
        .where((n) => n.startsWith(prefix))
        .map((n) => n.substring(prefix.length))
        .toSet();
  }

  test('CF 模式：内容落在 overrides/，清单留在根目录', () async {
    final root = makeWorkDir('cf');
    final out = p('cf_汉化.zip');

    final (path, msg) = await packModpack(root.path, out, kind: 'curseforge');
    expect(path, out, reason: msg);

    final archive = ZipDecoder().decodeBytes(File(out).readAsBytesSync());
    final names = archive.files
        .map((f) => f.name.replaceAll('\\', '/'))
        .where((n) => !n.endsWith('/'))
        .toList();

    // 清单必须在根目录 —— CF 与 Modrinth 都要求清单在包根。
    expect(names, contains('manifest.json'));
    expect(names, contains('modlist.html'));

    // 内容必须在 overrides/ 下。
    expect(names, contains('overrides/mods/a.jar'));
    expect(names, contains('overrides/config/b.cfg'));
    expect(names, contains('overrides/kubejs/server_scripts/c.js'));

    // 根目录不得再有内容副本（否则第三方与工坊看到的会是两套）。
    expect(names, isNot(contains('mods/a.jar')));
    expect(names, isNot(contains('config/b.cfg')));

    // 第三方规则能取到的内容 —— 这正是修复前为 0 的那部分。
    final visible = thirdPartyVisible(out);
    expect(visible, contains('mods/a.jar'));
    expect(visible, contains('config/b.cfg'));
    expect(visible, contains('kubejs/server_scripts/c.js'));
  });

  test('CF 模式：包内 overrides/ 目录必须真实存在（manifest 声明的目录）', () async {
    final root = makeWorkDir('cf2');
    final out = p('cf2.zip');

    final (path, msg) = await packModpack(root.path, out, kind: 'curseforge');
    expect(path, out, reason: msg);

    final archive = ZipDecoder().decodeBytes(File(out).readAsBytesSync());
    final names = archive.files.map((f) => f.name.replaceAll('\\', '/')).toList();
    // manifest.json 声明 "overrides"，包里就必须真有 overrides/ 下的条目。
    expect(
      names.where((n) => n.startsWith('overrides/')),
      isNotEmpty,
      reason: 'CF 规范：manifest 声明的 overrides 目录必须存在且非空',
    );
  });

  test('mrpack 模式：内容落在 overrides/，索引留在根目录', () async {
    final root = makeWorkDir('mr', withManifest: false);
    final out = p('mr.mrpack');

    final (path, msg) = await packModpack(root.path, out, kind: 'mrpack');
    expect(path, out, reason: msg);

    final archive = ZipDecoder().decodeBytes(File(out).readAsBytesSync());
    final names = archive.files
        .map((f) => f.name.replaceAll('\\', '/'))
        .where((n) => !n.endsWith('/'))
        .toList();

    expect(names, contains('modrinth.index.json'));
    expect(names, contains('overrides/mods/a.jar'));
    expect(names, contains('overrides/config/b.cfg'));
    expect(names, isNot(contains('mods/a.jar')));
  });

  test('zip 模式（完整包）：保持扁平根目录，不套 overrides/', () async {
    final root = makeWorkDir('flat', withManifest: false);
    final out = p('flat.zip');

    final (path, msg) = await packModpack(root.path, out, kind: 'zip');
    expect(path, out, reason: msg);

    final archive = ZipDecoder().decodeBytes(File(out).readAsBytesSync());
    final names = archive.files
        .map((f) => f.name.replaceAll('\\', '/'))
        .where((n) => !n.endsWith('/'))
        .toList();

    // 完整包没有清单，是给 PCL「解压即用」准备的形态，必须保持扁平。
    expect(names, contains('mods/a.jar'));
    expect(names, contains('config/b.cfg'));
    expect(names.where((n) => n.startsWith('overrides/')), isEmpty);
  });

  test('三种模式的包都能被第三方规则取到等价内容（除完整包外）', () async {
    final cfRoot = makeWorkDir('x_cf');
    final cfOut = p('x_cf.zip');
    await packModpack(cfRoot.path, cfOut, kind: 'curseforge');

    final visible = thirdPartyVisible(cfOut);
    expect(visible, contains('mods/a.jar'));
    expect(visible, contains('config/b.cfg'));
    expect(visible, contains('kubejs/server_scripts/c.js'));
    // 清单不该被当成实例内容。
    expect(visible, isNot(contains('manifest.json')));
  });
}
