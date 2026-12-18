/// 启动前「缺失文件 → 自动补全」回归：补全范围必须与 buildLaunchPlan 一致。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/downloader.dart';
import 'package:mc_localizer_flutter/launcher/launch_plan.dart';
import 'package:mc_localizer_flutter/launcher/version_meta.dart';

const _id = '1.20.1-test';

Directory _mcDir() => Directory.systemTemp.createTempSync('mcw_repair_');

Map<String, dynamic> _versionJson({bool assetIndexUrl = true}) => {
  'id': _id,
  'type': 'release',
  'mainClass': 'net.minecraft.client.main.Main',
  'assets': '1.20',
  'assetIndex': {
    'id': '1.20',
    if (assetIndexUrl) 'url': 'https://example.com/1.20.json',
    'size': 100,
    'sha1': '0' * 40,
  },
  'downloads': {
    'client': {
      'url': 'https://example.com/client.jar',
      'size': 200,
      'sha1': '1' * 40,
    },
  },
  'libraries': [
    {
      'name': 'com.example:lib:1.0',
      'downloads': {
        'artifact': {
          'path': 'com/example/lib/1.0/lib-1.0.jar',
          'url': 'https://example.com/lib.jar',
          'size': 10,
          'sha1': '2' * 40,
        },
      },
    },
    // 没有 downloads.url：必须按 Maven 坐标拼地址，不能静默跳过。
    {'name': 'net.fabricmc:fabric-loader:0.15.0'},
    {
      'name': 'org.lwjgl.lwjgl:lwjgl:2.9.3',
      'natives': {'windows': 'natives-windows'},
      'downloads': {
        'classifiers': {
          'natives-windows': {
            'path': 'org/lwjgl/lwjgl/2.9.3/lwjgl-2.9.3-natives-windows.jar',
            'url': 'https://example.com/natives.jar',
          },
        },
      },
    },
  ],
};

void _writeVersion(Directory mc, {bool assetIndexUrl = true}) {
  final dir = Directory('${mc.path}${Platform.pathSeparator}versions$_sep$_id')
    ..createSync(recursive: true);
  File('${dir.path}${Platform.pathSeparator}$_id.json').writeAsStringSync(
    jsonEncode(_versionJson(assetIndexUrl: assetIndexUrl)),
  );
}

String get _sep => Platform.pathSeparator;

void _touch(Directory mc, String rel) {
  final f = File('${mc.path}$_sep${rel.replaceAll('/', _sep)}');
  f.parent.createSync(recursive: true);
  if (!f.existsSync()) f.writeAsBytesSync(const [1]);
}

void main() {
  group('启动依赖补全范围', () {
    test('库 / native / 客户端 jar / 资源索引四类缺失全部列出', () {
      final mc = _mcDir();
      addTearDown(() => mc.deleteSync(recursive: true));
      _writeVersion(mc);

      final missing = collectMissingLaunchFiles(mc.path, _id);
      expect(missing.length, 5, reason: '2 普通库 + 1 native + jar + 索引');
      expect(
        missing.where((f) => f.kind == LaunchFileKind.library).length,
        2,
      );
      expect(missing.where((f) => f.kind == LaunchFileKind.native).length, 1);
      expect(
        missing
            .where((f) => f.kind == LaunchFileKind.clientJar)
            .single
            .label,
        '$_id.jar',
      );
      expect(
        missing
            .where((f) => f.kind == LaunchFileKind.assetIndex)
            .single
            .label,
        '1.20.json',
      );
    });

    test('无 downloads.url 的库按 Maven 坐标拼出可用地址', () {
      final mc = _mcDir();
      addTearDown(() => mc.deleteSync(recursive: true));
      _writeVersion(mc);

      final fabric = collectMissingLaunchFiles(mc.path, _id).singleWhere(
        (f) => f.path.contains('fabric-loader'),
      );
      expect(
        fabric.url,
        'https://maven.fabricmc.net/net/fabricmc/fabric-loader/0.15.0/'
        'fabric-loader-0.15.0.jar',
      );
    });

    test('补全清单覆盖启动侧所有 feature-gated 库（不再补了仍提示缺）', () {
      final mc = _mcDir();
      addTearDown(() => mc.deleteSync(recursive: true));
      _writeVersion(mc);
      // 补一份带 quickPlay feature 门禁的库：真实启动进服时会被加载，
      // 旧补全 features 只有 has_custom_resolution，会把它漏掉。
      final vj = _versionJson();
      (vj['libraries'] as List).add({
        'name': 'com.example:quickplay:1.0',
        'rules': [
          {'action': 'allow', 'features': {'has_quick_plays_support': true}},
        ],
        'downloads': {
          'artifact': {
            'path': 'com/example/quickplay/1.0/quickplay-1.0.jar',
            'url': 'https://example.com/quickplay.jar',
            'size': 10,
            'sha1': '3' * 40,
          },
        },
      });
      File('${mc.path}${_sep}versions$_sep$_id$_sep$_id.json')
          .writeAsStringSync(jsonEncode(vj));

      final missing = collectMissingLaunchFiles(mc.path, _id);
      expect(
        missing.any((f) => f.path.contains('quickplay-1.0.jar')),
        isTrue,
        reason: 'feature-gated 库必须进补全清单，否则体检说缺、补全却不补',
      );
      // 共享的补全 features 必须覆盖启动侧可能开启的全部 feature。
      for (final k in kLaunchFeaturesForRepair.keys) {
        expect(kLaunchFeaturesForRepair[k], isTrue);
      }
    });

    test('恶意 version.json 的相对路径不生成游戏目录外的补全目标', () {
      final mc = _mcDir();
      addTearDown(() => mc.deleteSync(recursive: true));
      _writeVersion(mc);
      final vj = _versionJson();
      (vj['libraries'] as List).add({
        'name': 'evil:traversal:1.0',
        'downloads': {
          'artifact': {
            'path': '../../../../evil.jar',
            'url': 'https://evil.example/evil.jar',
            'size': 10,
            'sha1': '4' * 40,
          },
        },
      });
      File('${mc.path}${_sep}versions$_sep$_id$_sep$_id.json')
          .writeAsStringSync(jsonEncode(vj));

      final missing = collectMissingLaunchFiles(mc.path, _id);
      for (final f in missing) {
        expect(f.path.contains('..'), isFalse,
            reason: '补全目标不能跳出游戏目录');
        expect(f.path.startsWith(mc.path), isTrue);
      }
    });

    test('已存在的库不再列为缺失，补全清单只看磁盘', () {
      final mc = _mcDir();
      addTearDown(() => mc.deleteSync(recursive: true));
      _writeVersion(mc);
      _touch(mc, 'libraries/com/example/lib/1.0/lib-1.0.jar');
      _touch(mc, 'libraries/net/fabricmc/fabric-loader/0.15.0/fabric-loader-0.15.0.jar');

      final missing = collectMissingLaunchFiles(mc.path, _id);
      expect(missing.where((f) => f.kind == LaunchFileKind.library), isEmpty);
      expect(missing.length, 3); // native + jar + 索引
    });

    test('四类文件齐全时不再提示缺失（点下载后不会重复弹窗）', () {
      final mc = _mcDir();
      addTearDown(() => mc.deleteSync(recursive: true));
      _writeVersion(mc);
      for (final rel in [
        'libraries/com/example/lib/1.0/lib-1.0.jar',
        'libraries/net/fabricmc/fabric-loader/0.15.0/fabric-loader-0.15.0.jar',
        'libraries/org/lwjgl/lwjgl/2.9.3/lwjgl-2.9.3-natives-windows.jar',
        'versions/$_id/$_id.jar',
        'assets/indexes/1.20.json',
      ]) {
        _touch(mc, rel);
      }

      expect(collectMissingLaunchFiles(mc.path, _id), isEmpty);
    });

    test('natives jar 已存在但尚未解压时不误报缺失（首次启动自动解压）', () {
      final mc = _mcDir();
      addTearDown(() => mc.deleteSync(recursive: true));
      _writeVersion(mc);
      for (final rel in [
        'libraries/com/example/lib/1.0/lib-1.0.jar',
        'libraries/net/fabricmc/fabric-loader/0.15.0/fabric-loader-0.15.0.jar',
        'libraries/org/lwjgl/lwjgl/2.9.3/lwjgl-2.9.3-natives-windows.jar',
        'versions/$_id/$_id.jar',
        'assets/indexes/1.20.json',
      ]) {
        _touch(mc, rel);
      }
      // 模拟首次启动：jar 都已下载，但 versions/<id>/natives 还没生成。
      final plan = buildLaunchPlan(LaunchSettings(
        minecraftDir: mc.path,
        versionId: _id,
        javaPath: 'java.exe',
      ));
      expect(plan.missingFiles, isEmpty,
          reason: 'natives 目录未解压不算缺 jar，启动前 extractNatives 会生成');
      expect(plan.nativeExtractions, isNotEmpty);
      expect(collectMissingLaunchFiles(mc.path, _id), isEmpty);
    });

    test('残缺 Forge 子版本复用父 jar、按 MC 版本推断资源索引（不再误报缺失）', () {
      final mc = _mcDir();
      addTearDown(() => mc.deleteSync(recursive: true));
      // PCL 懒人包常见：Forge 子版本只有自身 json，父版本目录只有 jar。
      final child =
          Directory('${mc.path}${_sep}versions$_sep$_id')..createSync(recursive: true);
      File('${child.path}$_sep$_id.json').writeAsStringSync(jsonEncode({
        'id': _id,
        'inheritsFrom': '1.18.2',
        'minecraftArguments':
            r'--version ${version_name} --assetsDir ${assets_root} --assetIndex ${assets_index_name}',
        'libraries': [],
      }));
      _touch(mc, 'versions/1.18.2/1.18.2.jar');
      _touch(mc, 'assets/indexes/1.18.json');

      final meta = VersionMeta.load('${mc.path}${_sep}versions', _id);
      expect(resolveJarId(mc.path, meta), '1.18.2');
      expect(resolveAssetIndexId(meta), '1.18');

      final plan = buildLaunchPlan(LaunchSettings(
        minecraftDir: mc.path,
        versionId: _id,
        javaPath: 'java.exe',
      ));
      expect(plan.missingFiles, isEmpty);
      expect(plan.gameArgs, contains('1.18'));
      expect(collectMissingLaunchFiles(mc.path, _id), isEmpty);
    });

    test('checkFiles=false 时不体检缺失（PCL 式直接启动），命令行仍完整', () {
      final mc = _mcDir();
      addTearDown(() => mc.deleteSync(recursive: true));
      _writeVersion(mc);
      // 故意一个依赖文件都不落盘：启动链路用 checkFiles=false，不得因此拦截。
      final plan = buildLaunchPlan(
        LaunchSettings(
          minecraftDir: mc.path,
          versionId: _id,
          javaPath: 'java.exe',
        ),
        checkFiles: false,
      );
      expect(plan.missingFiles, isEmpty);
      expect(plan.commandLine, isNotEmpty);
      expect(plan.mainClass, isNotEmpty);
      // 默认体检仍能查出真实缺失（补全链路继续可用）。
      final checked = buildLaunchPlan(LaunchSettings(
        minecraftDir: mc.path,
        versionId: _id,
        javaPath: 'java.exe',
      ));
      expect(checked.missingFiles, isNotEmpty);
    });

    test('资源索引没有下载地址时计入失败清单，不静默跳过', () async {
      final mc = _mcDir();
      addTearDown(() => mc.deleteSync(recursive: true));
      _writeVersion(mc, assetIndexUrl: false);
      // 除索引外全部补齐，且 meta.assetIndexUrl 为空 → 唯一缺项无下载地址。
      for (final rel in [
        'libraries/com/example/lib/1.0/lib-1.0.jar',
        'libraries/net/fabricmc/fabric-loader/0.15.0/fabric-loader-0.15.0.jar',
        'libraries/org/lwjgl/lwjgl/2.9.3/lwjgl-2.9.3-natives-windows.jar',
        'versions/$_id/$_id.jar',
      ]) {
        _touch(mc, rel);
      }

      final (done, errors) = await repairInstance(
        mc.path,
        _id,
        const DownloadSource(useMirror: false),
      );
      expect(done, 0);
      expect(errors, hasLength(1));
      expect(errors.single, contains('1.20.json'));
      expect(errors.single, contains('没有可下载地址'));
    });
  });

  group('Forge / NeoForge installer 自动匹配', () {
    test('Forge 用 <mc>-<ver> 文件名，NeoForge 版本号自带 MC 版本', () {
      final f = forgeInstallerInfo(
        mcVersion: '1.20.1',
        loaderVersion: '47.3.12',
        neoForge: false,
      );
      expect(f.fileId, '1.20.1-47.3.12');
      expect(f.jarName, 'forge-1.20.1-47.3.12-installer.jar');
      expect(f.url, contains('maven.minecraftforge.net'));
      expect(f.url, contains('forge-1.20.1-47.3.12-installer.jar'));

      final n = forgeInstallerInfo(
        mcVersion: '1.21.1',
        loaderVersion: '21.1.172',
        neoForge: true,
      );
      expect(n.fileId, '21.1.172');
      expect(n.jarName, 'neoforge-21.1.172-installer.jar');
      expect(n.url, contains('maven.neoforged.net'));
    });

    test('镜像源覆盖 Forge / NeoForge Maven 域名', () {
      final forge = DownloadSource(useMirror: true).rewrite(
        'https://maven.minecraftforge.net/net/minecraftforge/forge/x.jar',
      );
      expect(forge, contains('bmclapi2.bangbang93.com/maven'));
      final neo = DownloadSource(useMirror: true).rewrite(
        'https://maven.neoforged.net/releases/net/neoforged/neoforge/x.jar',
      );
      expect(neo, contains('bmclapi2.bangbang93.com/maven'));
      final official = DownloadSource(useMirror: false).rewrite(
        'https://maven.minecraftforge.net/net/minecraftforge/forge/x.jar',
      );
      expect(official, startsWith('https://maven.minecraftforge.net'));
    });
  });

  group('Forge installer launcher profile 与失败诊断', () {
    test('补出 installer 可识别的 launcher_profiles.json 且不覆盖已有文件', () {
      final dir = _mcDir();
      addTearDown(() => dir.deleteSync(recursive: true));

      ensureLauncherProfile(dir.path, '1.20.1');
      final f = File('${dir.path}${Platform.pathSeparator}launcher_profiles.json');
      expect(f.existsSync(), isTrue);
      final json = jsonDecode(f.readAsStringSync()) as Map;
      expect(json['profiles'], isA<Map>());
      expect((json['profiles'] as Map)['1.20.1'], isNotNull);
      expect(json['lastVersionId'], '1.20.1');

      // 用户已有官方 profile 时不覆盖。
      f.writeAsStringSync('{"profiles":{"custom":{}}}');
      ensureLauncherProfile(dir.path, '1.20.1');
      expect(f.readAsStringSync(), '{"profiles":{"custom":{}}}');
    });

    test('失败诊断取真正的错误行而非 Host 诊断头', () {
      // 真实复现：前 7 行 Host 诊断，真正原因在最后。
      final log = [
        'JVM info: Oracle Corporation - 21.0.12',
        'java.net.preferIPv4Stack=true',
        'Current Time: 01/12/2026, 20:38:53',
        'Host: files.minecraftforge.net [172.67.161.211]',
        'Host: libraries.minecraft.net [150.171.110.138]',
        'Host: launcher.meta.mojang.com [150.171.110.137]',
        'Host: piston-data.mojang.com [150.171.110.138]',
        'Target Directory: D:\\mc',
        'Data kindly mirrored by CreeperHost',
        'There is no minecraft launcher profile in "D:\\mc", '
            'you need to run the launcher first!',
        'There was an error during installation',
      ].join('\n');
      final msg = forgeInstallerFailure(log, 1);
      expect(msg, contains('安装器退出码 1'));
      expect(msg, contains('you need to run the launcher first'));
      expect(msg, contains('自动补齐'));
      // 不能再只贴 Host 头。
      expect(msg.contains('172.67.161.211'), isFalse);
    });

    test('网络类错误给出可操作提示', () {
      final msg = forgeInstallerFailure(
        'JVM info: x\nHost: a [1.2.3.4]\n'
        'java.net.SocketTimeoutException: Connect timed out',
        1,
      );
      expect(msg, contains('SocketTimeoutException'));
      expect(msg, contains('网络不通'));
    });
  });
}
