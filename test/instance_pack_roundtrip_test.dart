/// 实例打包 → 第三方启动器安装 的离线全链路。
///
/// 对应 tool/e2e_chain_verify.dart 的阶段 1–4：那边靠真实实例
/// （`D:\MC 模组工坊\.minecraft` + 307 Mod 整合包）跑，只能在开发机手工执行，
/// GitHub runner 上没有这些目录。这里用构造出来的假实例把同一套口径搬进 CI：
///
///   1. 真实代码路径 exportGameInstancePack：假实例 → 标准 mrpack
///   2. 产物结构核对：除两份根文件外全部在 overrides/ 下，无 modrinth.toml
///   3. 按第三方启动器口径安装：只解 overrides/（HMCL / PCL / PrismLauncher /
///      Modrinth App 都是这个口径）
///   4. 装完逐目录与源实例比对：文件数一致、mods 文件名集合一致
///
/// 真实启动（阶段 C）留在手工脚本里——那一步要 Java 17 + 8GB 堆 + 正版资源。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/game_instance_pack.dart';
import 'package:mc_localizer_flutter/core/modpack.dart' show mrpackIndex;
import 'package:mc_localizer_flutter/core/modpack_share.dart'
    show shareManifestName;
import 'package:mc_localizer_flutter/launcher/instance.dart'
    show resourceDirForPacking;

import 'support/temp_cleanup.dart';

const String _instId = 'FakeInst';

void main() {
  late Directory mc;
  late Directory tmp;

  String p(String rel) => '${mc.path}${Platform.pathSeparator}'
      '${rel.replaceAll('/', Platform.pathSeparator)}';

  void write(String rel, String content) {
    final f = File(p(rel));
    f.parent.createSync(recursive: true);
    f.writeAsStringSync(content);
  }

  setUp(() {
    mc = Directory.systemTemp.createTempSync('pack_rt_mc_');
    tmp = Directory.systemTemp.createTempSync('pack_rt_out_');

    // mods 放在包根（自包含整合包的常见形态），config 在版本目录里，
    // 两种布局同时出现，验证 resourceDirForPacking 的按子目录判定。
    write('mods/jei.jar', 'jar-jei');
    write('mods/sub/inner.jar', 'jar-inner');
    write('mods/off.jar.disabled', 'jar-off');
    write('mods/资源包.zip', 'zip-in-mods');
    // 运行时缓存与重复备份：都不该进包。
    write('mods/.connector/runtime.jar', 'sinytra-cache');
    write('mods/mods.zip', 'old-backup');
    write('versions/$_instId/config/options.txt', 'cfg-root');
    write('versions/$_instId/config/sub/forge.toml', 'cfg-sub');
    write('kubejs/client_scripts/tip.js', 'js-tip');
    write('defaultconfigs/forge.toml', 'default-cfg');
    write('resourcepacks/整合包汉化.zip', 'zh-pack');
  });

  tearDown(() {
    deleteTempDirQuietly(mc);
    deleteTempDirQuietly(tmp);
  });

  /// 与 tool/e2e_chain_verify.dart 阶段 1 相同的调用方式。
  Future<InstancePackResult> exportPack({
    String loaderVersion = '47.4.0',
    String name = 'chain.mrpack',
  }) {
    final extraDirs = <String, String>{};
    for (final sub in kInstancePackAutoDirs) {
      final dir = resourceDirForPacking(mc.path, _instId, sub);
      if (dir.isEmpty || !Directory(dir).existsSync()) continue;
      extraDirs[sub] = dir;
    }
    return exportGameInstancePack(
      modsDir: resourceDirForPacking(mc.path, _instId, 'mods'),
      outputPath: '${tmp.path}${Platform.pathSeparator}$name',
      name: _instId,
      packVersion: '1.0.0',
      mcVersion: '1.20.1',
      loader: 'forge',
      loaderVersion: loaderVersion,
      configDir: resourceDirForPacking(mc.path, _instId, 'config'),
      resourcePacksDir: resourceDirForPacking(mc.path, _instId, 'resourcepacks'),
      extraDirs: extraDirs,
      options: const InstancePackOptions(
        includeConfig: true,
        includeResourcePacks: true,
      ),
    );
  }

  List<String> zipNames(String packPath) {
    final zip = ZipDecoder().decodeBytes(File(packPath).readAsBytesSync());
    return zip.files
        .where((f) => f.isFile)
        .map((f) => f.name.replaceAll('\\', '/'))
        .toList();
  }

  Map<String, dynamic> zipIndex(String packPath) {
    final zip = ZipDecoder().decodeBytes(File(packPath).readAsBytesSync());
    final entry = zip.files.firstWhere(
      (f) => f.name.replaceAll('\\', '/') == mrpackIndex,
    );
    return jsonDecode(utf8.decode(entry.content as List<int>))
        as Map<String, dynamic>;
  }

  /// 第三方启动器口径：只解 overrides/，其余条目（索引、清单）一律忽略。
  int installLikeThirdParty(String packPath, String outDir) {
    final zip = ZipDecoder().decodeBytes(File(packPath).readAsBytesSync());
    var n = 0;
    for (final f in zip.files) {
      if (!f.isFile) continue;
      final rel = f.name.replaceAll('\\', '/');
      if (!rel.toLowerCase().startsWith('overrides/')) continue;
      final sub = rel.substring('overrides/'.length);
      if (sub.isEmpty) continue;
      final target = File(
        '$outDir${Platform.pathSeparator}'
        '${sub.replaceAll('/', Platform.pathSeparator)}',
      );
      target.parent.createSync(recursive: true);
      target.writeAsBytesSync(f.content as List<int>);
      n++;
    }
    return n;
  }

  int countAll(String dir) {
    final d = Directory(dir);
    if (!d.existsSync()) return 0;
    return d
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => !f.path.contains(
              '${Platform.pathSeparator}.connector${Platform.pathSeparator}',
            ))
        .length;
  }

  /// 目录内相对路径集合（跳过 .connector 运行时缓存）。
  Set<String> relFiles(String dir) {
    final d = Directory(dir);
    if (!d.existsSync()) return <String>{};
    return d
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => !f.path.contains(
              '${Platform.pathSeparator}.connector${Platform.pathSeparator}',
            ))
        .map((f) => f.path
            .substring(d.path.length)
            .replaceAll('\\', '/')
            .replaceAll(RegExp(r'^/+'), ''))
        .toSet();
  }

  Set<String> jarNames(String dir) {
    final d = Directory(dir);
    if (!d.existsSync()) return <String>{};
    return d
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) =>
            !f.path.contains(
              '${Platform.pathSeparator}.connector${Platform.pathSeparator}',
            ) &&
            f.path.toLowerCase().endsWith('.jar'))
        .map((f) => f.path.split(Platform.pathSeparator).last.toLowerCase())
        .toSet();
  }

  group('实例打包 → 第三方安装 链路', () {
    test('产物只允许两份根文件，其余全在 overrides/ 下', () async {
      final out = '${tmp.path}${Platform.pathSeparator}a.mrpack';
      final res = await exportPack(name: 'a.mrpack');
      expect(res.ok, isTrue, reason: res.message);

      final names = zipNames(out);
      final atRoot =
          names.where((n) => !n.contains('/')).toSet();
      expect(atRoot, {mrpackIndex, shareManifestName},
          reason: '根目录只能有索引与分享清单，多一个第三方启动器就会当成未知条目');
      expect(names.where((n) => n.contains('modrinth.toml')), isEmpty,
          reason: 'modrinth.toml 是 Modrinth App 私有文件，写进包会被判违规');
    });

    test('索引依赖写明 MC 与加载器版本', () async {
      final out = '${tmp.path}${Platform.pathSeparator}b.mrpack';
      await exportPack(name: 'b.mrpack');
      final idx = zipIndex(out);
      final deps = idx['dependencies'] as Map<String, dynamic>;
      expect(deps['minecraft'], '1.20.1');
      expect(deps['forge'], '47.4.0');
      expect(idx['files'], isEmpty,
          reason: '实例导出的文件已实体化进 overrides/，清单里不该再让启动器联网重下');
    });

    test('拿不到加载器版本时不写 forge 键，避免装成空壳', () async {
      final out = '${tmp.path}${Platform.pathSeparator}c.mrpack';
      await exportPack(name: 'c.mrpack', loaderVersion: '');
      final deps = zipIndex(out)['dependencies'] as Map<String, dynamic>;
      expect(deps['minecraft'], '1.20.1');
      expect(deps.containsKey('forge'), isFalse);
    });

    test('运行时缓存与重复备份不进包，mods 下的资源包照常保留', () async {
      final out = '${tmp.path}${Platform.pathSeparator}d.mrpack';
      await exportPack(name: 'd.mrpack');
      final names = zipNames(out);
      expect(names.any((n) => n.contains('.connector')), isFalse,
          reason: '.connector 是 Sinytra 运行时转换缓存，进了包接收方会拿到别人的中间产物');
      expect(names.contains('overrides/mods/mods.zip'), isFalse,
          reason: 'mods.zip 是重复备份');
      expect(names.contains('overrides/mods/资源包.zip'), isTrue,
          reason: '整合包常把资源包直接放 mods/ 下，必须一并收进包');
      expect(names.contains('overrides/kubejs/client_scripts/tip.js'), isTrue,
          reason: 'kubejs 属于自动携带目录，漏了整合包玩法就残缺');
      expect(names.contains('overrides/defaultconfigs/forge.toml'), isTrue);
    });

    test('按第三方口径装完，各目录与源实例逐项一致', () async {
      final out = '${tmp.path}${Platform.pathSeparator}e.mrpack';
      final res = await exportPack(name: 'e.mrpack');
      expect(res.ok, isTrue, reason: res.message);

      final installed = '${tmp.path}${Platform.pathSeparator}installed';
      final n = installLikeThirdParty(out, installed);
      expect(n, greaterThan(0), reason: '只解 overrides/ 也要能解出文件');

      for (final sub in const ['config', 'kubejs', 'resourcepacks']) {
        final src = resourceDirForPacking(mc.path, _instId, sub);
        expect(
          countAll('$installed${Platform.pathSeparator}$sub'),
          countAll(src),
          reason: '$sub 目录装完数量必须与源实例一致',
        );
      }
      // mods 不能逐文件比：导出端有意剔除 mods.zip 备份与 .connector 缓存，
      // 所以这里比对「应当入包」的集合。
      expect(
        relFiles('$installed${Platform.pathSeparator}mods'),
        {'jei.jar', 'sub/inner.jar', 'off.jar.disabled', '资源包.zip'},
        reason: 'mods 里该进包的文件一个都不能少、不该进的一个都不能多',
      );
      expect(
        jarNames('$installed${Platform.pathSeparator}mods'),
        jarNames(resourceDirForPacking(mc.path, _instId, 'mods')),
        reason: 'mods 文件名集合必须一致，否则接收方会缺 Mod',
      );
      expect(
        File('$installed${Platform.pathSeparator}resourcepacks'
                '${Platform.pathSeparator}整合包汉化.zip')
            .existsSync(),
        isTrue,
        reason: '汉化资源包要随包落到 resourcepacks/',
      );
    });

    test('mods 目录为空时明确报错，不产出空包', () async {
      Directory(p('mods')).deleteSync(recursive: true);
      Directory(p('mods')).createSync(recursive: true);
      final res = await exportPack(name: 'f.mrpack');
      expect(res.ok, isFalse);
      expect(res.message, contains('mods'));
    });
  });
}
