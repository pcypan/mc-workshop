// 1.7.32：整合包安装/启动严格按清单——加载器版本比对、清单快照、
// 以及自包含包根里的版本能否被 scanInstances 认出来。
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/instance.dart';
import 'package:mc_localizer_flutter/launcher/selfcontained_modpack.dart';

Directory _tmp(String tag) {
  final d = Directory.systemTemp.createTempSync('mcw_$tag');
  return d;
}

/// 造一个能通过 launchable 体检的原版实例。
void _makeVanilla(String root, String id) {
  final sep = Platform.pathSeparator;
  final v = Directory('$root${sep}versions$sep$id')..createSync(recursive: true);
  File('${v.path}$sep$id.json').writeAsStringSync(
    jsonEncode({
      'id': id,
      'clientVersion': id,
      'assets': '5',
      'jar': id,
      'libraries': <Object>[],
      'type': 'release',
    }),
  );
  File('${v.path}$sep$id.jar').writeAsBytesSync([0, 1, 2, 3]);
  Directory('$root${sep}libraries').createSync(recursive: true);
  final idx = File('$root${sep}assets${sep}indexes${sep}5.json');
  idx.parent.createSync(recursive: true);
  idx.writeAsStringSync('{"objects":{}}');
}

/// 造一个 Forge 实例（库坐标按真实写法带 MC 前缀）。
void _makeForge(String root, String mc, String forgeVer) {
  final sep = Platform.pathSeparator;
  final id = '$mc-forge-$forgeVer';
  final v = Directory('$root${sep}versions$sep$id')..createSync(recursive: true);
  File('${v.path}$sep$id.json').writeAsStringSync(
    jsonEncode({
      'id': id,
      'inheritsFrom': mc,
      'mainClass': 'cpw.mods.bootstraplauncher.BootstrapLauncher',
      'libraries': [
        {'name': 'net.minecraftforge:forge:$mc-$forgeVer'},
      ],
    }),
  );
}

void main() {
  const req = PackRequirement(
    name: 'DeceasedCraft_Beta',
    mcVersion: '1.20.1',
    loader: 'forge',
    loaderVersion: '47.4.0',
    bundled: false,
  );

  test('sameLoaderVersion：库坐标前缀不影响判等，不同小版本必须区分', () {
    expect(sameLoaderVersion('1.20.1-47.4.0', '47.4.0'), isTrue);
    expect(sameLoaderVersion('47.4.0', '47.4.0'), isTrue);
    expect(sameLoaderVersion('1.20.1-47.4.28', '47.4.0'), isFalse);
    expect(sameLoaderVersion('', '47.4.0'), isFalse);
  });

  test('hasManifestLoader：只有原版 1.20.1 时不算就绪', () {
    final base = _tmp('onlyvanilla');
    addTearDown(() => base.deleteSync(recursive: true));
    _makeVanilla(base.path, '1.20.1');
    expect(hasManifestLoader(base.path, req), isFalse);
  });

  test('hasManifestLoader：装了清单要求的 47.4.0 才算就绪', () {
    final base = _tmp('forgeok');
    addTearDown(() => base.deleteSync(recursive: true));
    _makeVanilla(base.path, '1.20.1');
    _makeForge(base.path, '1.20.1', '47.4.0');
    expect(hasManifestLoader(base.path, req), isTrue);
  });

  test('hasManifestLoader：误装的 47.4.28 仍判不一致（继续按清单补装）', () {
    final base = _tmp('forgebad');
    addTearDown(() => base.deleteSync(recursive: true));
    _makeVanilla(base.path, '1.20.1');
    _makeForge(base.path, '1.20.1', '47.4.28');
    expect(hasManifestLoader(base.path, req), isFalse);
  });

  test('writePackRequirement / readPackRequirementFile 往返', () {
    final base = _tmp('packreq');
    addTearDown(() => base.deleteSync(recursive: true));
    final path = writePackRequirement(base.path, req);
    expect(path, isNotNull);
    final back = readPackRequirementFile(base.path);
    expect(back, isNotNull);
    expect(back!.mcVersion, '1.20.1');
    expect(back.loader, 'forge');
    expect(back.loaderVersion, '47.4.0');
  });

  test('readPackRequirementFile：没有快照返回 null，不抛', () {
    final base = _tmp('nopackreq');
    addTearDown(() => base.deleteSync(recursive: true));
    expect(readPackRequirementFile(base.path), isNull);
  });

  test('scanInstances：包根嵌在 versions 下也能扫出实例，并记下真实根', () {
    final base = _tmp('nested');
    addTearDown(() => base.deleteSync(recursive: true));
    final mcRoot = base.path;
    _makeVanilla(mcRoot, '1.21.1');
    final sep = Platform.pathSeparator;
    final pack = '$mcRoot${sep}versions${sep}DeceasedCraft_Beta';
    _makeVanilla(pack, '1.20.1');
    _makeForge(pack, '1.20.1', '47.4.0');

    final all = scanInstances(mcRoot);
    final inside = all.where((e) => e.id == '1.20.1').toList();
    expect(inside, isNotEmpty);
    expect(inside.first.root, pack);
    expect(inside.first.gameRoot, pack);
    // 包根本身的实例不应把 root 错记成外层 .minecraft。
    expect(all.any((e) => e.id == '1.21.1' && e.root == mcRoot), isTrue);
  });

  test('InstanceInfo.gameRoot：未记 root 时从 versions 路径反推', () {
    const inst = InstanceInfo(
      id: '1.20.1',
      dir: r'D:\mc\versions\1.20.1',
      jsonPath: r'D:\mc\versions\1.20.1\1.20.1.json',
      mcVersion: '1.20.1',
      loader: 'vanilla',
      loaderVersion: '',
      type: 'release',
      javaMajor: 17,
      hasClientJar: true,
      hasAssetIndex: true,
      missingLibraries: 0,
      totalLibraries: 0,
      modsEnabled: 0,
      modsDisabled: 0,
      sizeBytes: 0,
      lastModified: null,
      isolatedMods: false,
    );
    expect(inst.gameRoot, Platform.isWindows ? r'D:\mc' : r'D:\mc');
  });
}
