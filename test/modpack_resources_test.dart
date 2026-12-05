/// 整合包缺失资源分类分析回归测试。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mc_localizer_flutter/core/http_client.dart'
    show resetHttpClientFactory, setHttpClientFactoryForTesting;
import 'package:mc_localizer_flutter/core/modpack.dart';
import 'package:mc_localizer_flutter/core/modpack_resources.dart';

class _FakeClient extends http.BaseClient {
  final http.Response Function(http.BaseRequest) handler;
  _FakeClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final r = handler(request);
    return http.StreamedResponse(
      Stream<List<int>>.fromIterable([r.bodyBytes]),
      r.statusCode,
      headers: r.headers,
    );
  }
}

Directory _tmp() => Directory.systemTemp.createTempSync('resring');

void _writeVersions(
  String root, {
  required String id,
  required String mcVersion,
  String loader = 'forge',
  String loaderVersion = '47.4.6',
}) {
  final dir = Directory('$root${Platform.pathSeparator}versions'
      '${Platform.pathSeparator}$id');
  dir.createSync(recursive: true);
  final inherits = loader == 'vanilla' ? null : mcVersion;
  final doc = <String, dynamic>{
    'id': id,
    'type': 'release',
    'inheritsFrom': inherits,
    'loaderVersion': loaderVersion,
  };
  File('${dir.path}${Platform.pathSeparator}$id.json')
      .writeAsStringSync(jsonEncode(doc));
  File('${dir.path}${Platform.pathSeparator}$id.jar')
      .writeAsBytesSync([1, 2, 3]);
}

void _writeFullPackVersion(
  String packRoot, {
  required String id,
  required String mcVersion,
  required String loaderVersion,
}) {
  // PCL/HMCL 完整包常见形态：版本目录在 `.minecraft/versions` 下，
  // 版本 json 没有 inheritsFrom，MC/加载器版本藏在 libraries 版本串里。
  final dir = Directory(
    '$packRoot${Platform.pathSeparator}.minecraft${Platform.pathSeparator}versions'
    '${Platform.pathSeparator}$id',
  );
  dir.createSync(recursive: true);
  final doc = <String, dynamic>{
    'id': id,
    'type': 'release',
    'mainClass': 'cpw.mods.bootstraplauncher.BootstrapLauncher',
    'libraries': [
      {
        'name': 'net.minecraftforge:forge:$mcVersion-$loaderVersion',
      },
    ],
  };
  File('${dir.path}${Platform.pathSeparator}$id.json')
      .writeAsStringSync(jsonEncode(doc));
  File('${dir.path}${Platform.pathSeparator}$id.jar')
      .writeAsBytesSync([1, 2, 3]);
}

/// 造一个「未解包的完整包 zip」：版本 json 在 .minecraft/versions 下，
/// 没有 inheritsFrom，MC/加载器版本藏在 libraries 串里（真实沉浸战斗包同款）。
String _writeFullPackZip(String dir) {
  final archive = Archive();
  final doc = jsonEncode(<String, dynamic>{
    'id': 'Immersive Fight 4.1',
    'type': 'release',
    'mainClass': 'cpw.mods.bootstraplauncher.BootstrapLauncher',
    'libraries': [
      <String, String>{'name': 'net.minecraftforge:forge:1.20.1-47.4.6'},
    ],
  });
  archive.addFile(ArchiveFile.bytes(
    'immersion/.minecraft/versions/Immersive Fight 4.1/Immersive Fight 4.1.json',
    utf8.encode(doc),
  ));
  final path = '$dir${Platform.pathSeparator}fullpack.zip';
  File(path).writeAsBytesSync(ZipEncoder().encode(archive));
  return path;
}

void main() {
  tearDown(() => resetHttpClientFactory());

  group('归一化与版本提取', () {
    test('加载器名归一化覆盖 Forge/NeoForge/Fabric/Quilt', () {
      expect(normalizeLoaderKind('forge-47.4.6'), 'forge');
      expect(normalizeLoaderKind('Forge 47.4.6'), 'forge');
      expect(normalizeLoaderKind('neoforge-20.4.100'), 'neoforge');
      expect(normalizeLoaderKind('fabric-loader 0.14.21'), 'fabric');
      expect(normalizeLoaderKind('quilt-loader 0.20.1'), 'quilt');
      expect(normalizeLoaderKind(''), 'vanilla');
    });

    test('版本号从复合文本里取最后一段 x.y', () {
      expect(extractLoaderVersion('Forge 47.4.6'), '47.4.6');
      expect(extractLoaderVersion('forge-47.4.6'), '47.4.6');
      expect(extractLoaderVersion('fabric-loader 0.14.21'), '0.14.21');
    });
  });

  group('必要依赖判定', () {
    test('目标目录无实例时 MC 与加载器都报缺失', () {
      final tmp = _tmp();
      addTearDown(() => tmp.deleteSync(recursive: true));
      final info = ModpackInfo(
        ok: true,
        kind: ModpackKind.curseforge,
        path: 'x.zip',
        name: 'X',
        mcVersion: '1.20.1',
        loader: 'forge-47.4.6',
        modCount: 0,
      );
      final res = analyzeModpackResources(
        info: info,
        gameRoot: '${tmp.path}${Platform.pathSeparator}missing',
      );
      expect(res.dependencies.length, 2);
      expect(res.hasMissingDependency, isTrue);
      expect(res.missingDependencies.map((d) => d.kind), containsAll(['minecraft', 'forge']));
    });

    test('目标目录有匹配的可启动实例时依赖判为已安装', () {
      final tmp = _tmp();
      addTearDown(() => tmp.deleteSync(recursive: true));
      _writeVersions(tmp.path, id: 'forge-1.20.1-47.4.6', mcVersion: '1.20.1');
      final info = ModpackInfo(
        ok: true,
        kind: ModpackKind.curseforge,
        path: 'x.zip',
        name: 'X',
        mcVersion: '1.20.1',
        loader: 'forge-47.4.6',
        modCount: 0,
      );
      final res = analyzeModpackResources(info: info, gameRoot: tmp.path);
      expect(res.dependencies.length, 2);
      expect(res.hasMissingDependency, isFalse);
    });

    test('PCL/HMCL 完整包自带版本环境时不再报缺必要依赖', () {
      final tmp = _tmp();
      addTearDown(() => tmp.deleteSync(recursive: true));
      final unpack = '${tmp.path}${Platform.pathSeparator}unpacked';
      _writeFullPackVersion(
        unpack,
        id: 'Immersive Fight 4.1',
        mcVersion: '1.20.1',
        loaderVersion: '47.4.6',
      );
      final info = ModpackInfo(
        ok: true,
        kind: ModpackKind.zip,
        path: 'x.zip',
        name: '沉浸战斗',
        mcVersion: '1.20.1',
        loader: 'forge-47.4.6',
        modCount: 0,
      );
      // 安装目录是空的，但包内自带完整环境：汉化不需要再下载原版资源。
      final res = analyzeModpackResources(
        info: info,
        unpackDir: unpack,
        gameRoot: '${tmp.path}${Platform.pathSeparator}empty-game-root',
      );
      expect(res.hasMissingDependency, isFalse);
    });

    test('完整包解包后多一层顶层目录仍能识别自带环境', () {
      final tmp = _tmp();
      addTearDown(() => tmp.deleteSync(recursive: true));
      // 真实工作目录是 modpack_work/<包名>/<包名>/.minecraft/versions：
      // _unpackDir 是外层，版本 json 在内层同名文件夹里。
      final inner = '${tmp.path}${Platform.pathSeparator}沉浸战斗v4.1完整包';
      _writeFullPackVersion(
        inner,
        id: 'Immersive Fight 4.1',
        mcVersion: '1.20.1',
        loaderVersion: '47.4.6',
      );
      expect(
        packRootHasEnvironment(tmp.path, '1.20.1', 'forge', '47.4.6'),
        isTrue,
        reason: '解包目录多一层顶层文件夹时也要识别到包内 forge 环境',
      );
      final info = ModpackInfo(
        ok: true,
        kind: ModpackKind.zip,
        path: 'x.zip',
        name: '沉浸战斗v4.1完整包',
        mcVersion: '1.20.1',
        loader: 'forge-47.4.6',
        modCount: 292,
      );
      final res = analyzeModpackResources(
        info: info,
        unpackDir: tmp.path,
        gameRoot: '${tmp.path}${Platform.pathSeparator}empty-game-root',
      );
      expect(res.hasMissingDependency, isFalse);
    });

    test('未解包的完整包 zip：选中文件后不误报缺 Forge', () {
      final tmp = _tmp();
      addTearDown(() => tmp.deleteSync(recursive: true));
      final zipPath = _writeFullPackZip(tmp.path);
      final info = ModpackInfo(
        ok: true,
        kind: ModpackKind.zip,
        path: zipPath,
        name: '沉浸战斗v4.1完整包',
        mcVersion: '1.20.1',
        loader: 'forge-47.4.6',
        modCount: 292,
      );
      final gameRoot = '${tmp.path}${Platform.pathSeparator}empty-game-root';
      // 旧行为（只看解包目录/安装目录）确实会误报，证明这是修复点。
      final before = analyzeModpackResources(info: info, gameRoot: gameRoot);
      expect(before.hasMissingDependency, isTrue);
      final after = analyzeModpackResources(
        info: info,
        gameRoot: gameRoot,
        archivePath: zipPath,
      );
      expect(after.dependencies.length, 2);
      expect(after.hasMissingDependency, isFalse);
    });

    test('普通 zip 没有版本 json 时不误判为自带环境', () {
      final tmp = _tmp();
      addTearDown(() => tmp.deleteSync(recursive: true));
      final archive = Archive()
        ..addFile(ArchiveFile.bytes('mods/a.jar', <int>[1, 2, 3]));
      final zipPath = '${tmp.path}${Platform.pathSeparator}plain.zip';
      File(zipPath).writeAsBytesSync(ZipEncoder().encode(archive));
      expect(
        zipPackHasEnvironment(zipPath, '1.20.1', 'forge', '47.4.6'),
        isFalse,
      );
    });

    test('MC 版本不同即使有实例也算缺失', () {
      final tmp = _tmp();
      addTearDown(() => tmp.deleteSync(recursive: true));
      _writeVersions(tmp.path, id: 'forge-1.20.1-47.4.6', mcVersion: '1.20.1');
      final info = ModpackInfo(
        ok: true,
        kind: ModpackKind.mrpack,
        path: 'x.mrpack',
        name: 'X',
        mcVersion: '1.19.2',
        loader: 'forge-43.2.0',
        modCount: 0,
      );
      final res = analyzeModpackResources(info: info, gameRoot: tmp.path);
      expect(res.hasMissingDependency, isTrue);
    });
  });

  group('Mod 文件分类', () {
    test('mrpack：解包后本地已有的 jar 不再列为缺失', () {
      final tmp = _tmp();
      addTearDown(() => tmp.deleteSync(recursive: true));
      final modsDir = Directory('${tmp.path}${Platform.pathSeparator}mods');
      modsDir.createSync(recursive: true);
      File('${modsDir.path}${Platform.pathSeparator}jei.jar')
          .writeAsBytesSync([1]);
      final info = ModpackInfo(
        ok: true,
        kind: ModpackKind.mrpack,
        path: 'x.mrpack',
        name: 'X',
        mcVersion: '1.20.1',
        loader: 'forge',
        modCount: 2,
        index: {
          'files': [
            {
              'path': 'mods/jei.jar',
              'downloads': ['https://cdn.example/jei.jar'],
              'fileSize': 10,
              'hashes': {'sha1': 'a' * 40},
            },
            {
              'path': 'mods/other.jar',
              'downloads': ['https://cdn.example/other.jar'],
              'fileSize': 20,
            },
          ],
        },
      );
      final res = analyzeModpackResources(info: info, unpackDir: tmp.path);
      expect(res.localModCount, 1);
      expect(res.mods.length, 1);
      expect(res.mods.first.label, 'other.jar');
      expect(res.mods.first.hasUrl, isTrue);
      expect(res.needResolveCount, 0);
    });

    test('CurseForge：无直链项标记为需解析', () {
      final info = ModpackInfo(
        ok: true,
        kind: ModpackKind.curseforge,
        path: 'x.zip',
        name: 'X',
        mcVersion: '1.20.1',
        loader: 'forge-47.4.6',
        modCount: 2,
        index: {
          'files': [
            {'projectID': 924854, 'fileID': 5848216, 'required': true},
            {'projectID': 11111, 'fileID': 22222, 'required': false},
          ],
        },
      );
      final res = analyzeModpackResources(info: info);
      // required:false 的项按 PCL 逻辑不自动下载，单列到 optionalMods。
      expect(res.mods.length, 1);
      expect(res.mods.every((m) => m.needsResolve), isTrue);
      expect(res.needResolveCount, 1);
      expect(res.mods.first.key, 'cf:924854:5848216');
      expect(res.optionalMods.length, 1);
      expect(res.optionalMods.first.key, 'cf:11111:22222');
      expect(res.optionalMods.first.isRequired, isFalse);
    });

    test('无清单时不报 Mod 缺失', () {
      final info = ModpackInfo(
        ok: true,
        kind: ModpackKind.zip,
        path: 'x.zip',
        name: 'X',
        modCount: 0,
      );
      final res = analyzeModpackResources(info: info);
      expect(res.hasMissingMod, isFalse);
    });
  });

  group('CurseForge 直链解析', () {
    tearDown(() {
      resetHttpClientFactory();
      configureCurseForgeApiKey('');
    });

    test('API 返回 downloadUrl 时直接用', () async {
      setHttpClientFactoryForTesting(() => _FakeClient((req) => http.Response(
            jsonEncode({
              'data': {
                'downloadUrl': 'https://edge.forgecdn.net/files/1/2/jei.jar',
                'fileName': 'jei.jar',
                'fileLength': 1234,
              },
            }),
            200,
          )));
      final link = await resolveCfModLink(924854, 5848216);
      expect(link, isNotNull);
      expect(link!.url, 'https://edge.forgecdn.net/files/1/2/jei.jar');
      expect(link.fileName, 'jei.jar');
      expect(link.size, 1234);
    });

    test('API 无 downloadUrl 时用 fileID 拼 CDN 兜底', () async {
      setHttpClientFactoryForTesting(() => _FakeClient((req) => http.Response(
            jsonEncode({
              'data': {'downloadUrl': '', 'fileName': 'mod.jar'},
            }),
            200,
          )));
      final link = await resolveCfModLink(123, 5848216);
      expect(link, isNotNull);
      expect(link!.url, contains('edge.forgecdn.net/files/5848/216/mod.jar'));
    });

    test('HTTP 失败返回 null（调用方如实计入失败）', () async {
      setHttpClientFactoryForTesting(
          () => _FakeClient((req) => http.Response('oops', 500)));
      expect(await resolveCfModLink(1, 2), isNull);
    });

    test('镜像 404 时用官方 API + Key 回退成功', () async {
      final seen = <String>[];
      setHttpClientFactoryForTesting(() => _FakeClient((req) {
        final url = req.url.toString();
        seen.add(url);
        if (url.contains('mod.mcimirror.top')) {
          return http.Response('file not found', 404);
        }
        expect(req.headers['x-api-key'], 'test-cf-key');
        return http.Response(
          jsonEncode({
            'data': {
              'downloadUrl': 'https://edge.forgecdn.net/files/7125/700/x.jar',
              'fileName': 'x.jar',
              'fileLength': 42,
            },
          }),
          200,
        );
      }));
      final link = await resolveCfModLink(915201, 7125700, apiKey: 'test-cf-key');
      expect(link, isNotNull);
      expect(link!.url, contains('7125/700'));
      expect(seen, hasLength(2));
      expect(seen[1], contains('api.curseforge.com'));
    });

    test('未配置 Key 时用社区公开 Key 回退官方 API', () async {
      final seen = <String>[];
      configureCurseForgeApiKey('');
      setHttpClientFactoryForTesting(() => _FakeClient((req) {
        final url = req.url.toString();
        seen.add(url);
        if (url.contains('mod.mcimirror.top')) {
          return http.Response('file not found', 404);
        }
        expect(req.headers['x-api-key'], kCommunityCfApiKey);
        return http.Response(
          jsonEncode({
            'data': {
              'downloadUrl': 'https://edge.forgecdn.net/files/1/2/fallback.jar',
              'fileName': 'fallback.jar',
              'fileLength': 7,
            },
          }),
          200,
        );
      }));
      final link = await resolveCfModLink(1, 2);
      expect(link, isNotNull);
      expect(link!.url, contains('fallback.jar'));
      expect(seen, hasLength(2));
    });

    test('用户配置的 Key 优先于社区 Key', () async {
      configureCurseForgeApiKey('my-own-key');
      setHttpClientFactoryForTesting(() => _FakeClient((req) {
        if (req.url.toString().contains('mod.mcimirror.top')) {
          return http.Response('file not found', 404);
        }
        expect(req.headers['x-api-key'], 'my-own-key');
        return http.Response(
          jsonEncode({
            'data': {
              'downloadUrl': 'https://edge.forgecdn.net/files/3/4/own.jar',
              'fileName': 'own.jar',
            },
          }),
          200,
        );
      }));
      expect(await resolveCfModLink(3, 4), isNotNull);
      configureCurseForgeApiKey('');
    });

    test('多枚 Key：第一枚 429 自动换第二枚成功，不白等冷却', () async {
      configureCurseForgeApiKey('key-one-aaaa\nkey-two-bbbb');
      final usedKeys = <String>[];
      setHttpClientFactoryForTesting(() => _FakeClient((req) {
        if (req.url.toString().contains('mod.mcimirror.top')) {
          return http.Response('file not found', 404);
        }
        final key = req.headers['x-api-key'] ?? '';
        usedKeys.add(key);
        if (key == 'key-one-aaaa') {
          // Retry-After 给 60s：如果实现是「傻等再重试同一枚」，这条测试会超时。
          return http.Response('slow down', 429, headers: {
            'retry-after': '60',
          });
        }
        return http.Response(
          jsonEncode({
            'data': {
              'downloadUrl': 'https://edge.forgecdn.net/files/5/6/rotated.jar',
              'fileName': 'rotated.jar',
            },
          }),
          200,
        );
      }));
      final link = await resolveCfModLink(11, 22);
      expect(link, isNotNull);
      expect(link!.url, contains('rotated.jar'));
      expect(usedKeys, ['key-one-aaaa', 'key-two-bbbb'],
          reason: '第一枚 429 后应立刻换第二枚，而不是等 60 秒重试同一枚');
      configureCurseForgeApiKey('');
    });

    test('多枚 Key 全部 429 时给出「均限流」原因', () async {
      configureCurseForgeApiKey('key-a-1111\nkey-b-2222');
      var reason = '';
      setHttpClientFactoryForTesting(() => _FakeClient((req) {
        if (req.url.toString().contains('mod.mcimirror.top')) {
          return http.Response('file not found', 404);
        }
        // 不带 Retry-After，避免测试真的等几秒。
        return http.Response('slow down', 429);
      }));
      final link = await resolveCfModLink(
        33,
        44,
        onFail: (r) => reason = r,
      );
      expect(link, isNull);
      expect(reason, contains('429'));
      expect(reason, contains('3 枚'), reason: '两枚自定义 + 一枚内置兜底');
      configureCurseForgeApiKey('');
    });

    test('resolveCfSlug 取 slug 并生成可点的手动下载页', () async {
      setHttpClientFactoryForTesting(() => _FakeClient((req) => http.Response(
            jsonEncode({'data': {'slug': 'epic-fight-indestructible'}}),
            200,
          )));
      final dir = _tmp();
      final cache = CfLinkCache('${dir.path}${Platform.pathSeparator}cf.json');
      final slug = await resolveCfSlug(915201, cache: cache);
      expect(slug, 'epic-fight-indestructible');
      expect(cache.getSlug(915201), 'epic-fight-indestructible');
      expect(
        cfFilePageUrl(915201, 7125700, slug: slug),
        'https://www.curseforge.com/minecraft/mc-mods/'
        'epic-fight-indestructible/files/7125700',
      );
      expect(cfFilePageUrl(915201, 7125700), contains('search=915201'));
      dir.deleteSync(recursive: true);
    });
  });

  group('包内自带的 Mod 不应被判缺失', () {
    ModpackInfo mrpackInfo(List<Map<String, dynamic>> files) => ModpackInfo(
          ok: true,
          kind: ModpackKind.mrpack,
          path: 'x.mrpack',
          name: 'P',
          mcVersion: '1.20.1',
          loader: 'forge-47.4.6',
          modCount: files.length,
          index: {'files': files},
        );

    Map<String, dynamic> mrFile(String path) => {
          'path': path,
          'env': {'client': 'required'},
          'downloads': ['https://example.com/x.jar'],
          'fileSize': 3,
        };

    test('未解包时按 zip 中央目录认出 overrides 里已有的 Mod', () {
      final tmp = _tmp();
      addTearDown(() => tmp.deleteSync(recursive: true));
      final index = jsonEncode({
        'files': [mrFile('mods/jei-1.20.1.jar')],
        'dependencies': {'minecraft': '1.20.1', 'forge': '47.4.6'},
      });
      final zip = Archive()
        ..addFile(ArchiveFile.bytes('modrinth.index.json', utf8.encode(index)))
        ..addFile(ArchiveFile.bytes('overrides/mods/jei-1.20.1.jar', [1, 2, 3]));
      final p = '${tmp.path}${Platform.pathSeparator}p.mrpack';
      File(p).writeAsBytesSync(ZipEncoder().encode(zip)!);

      final info = detectModpack(p);
      expect(info.archiveJars, contains('overrides/mods/jei-1.20.1.jar'));
      final res = analyzeModpackResources(info: info, archivePath: p);
      expect(res.mods, isEmpty, reason: '包内已自带，不该再列成待下载');
      expect(res.localModCount, 1);
    });

    test('解包后带一层顶层文件夹也能认出已有 Mod，下载落点跟着走', () {
      final tmp = _tmp();
      addTearDown(() => tmp.deleteSync(recursive: true));
      final inner = '${tmp.path}${Platform.pathSeparator}P${Platform.pathSeparator}mods';
      Directory(inner).createSync(recursive: true);
      File('$inner${Platform.pathSeparator}jei-1.20.1.jar')
          .writeAsBytesSync([1, 2, 3]);

      final res = analyzeModpackResources(
        info: mrpackInfo([mrFile('mods/jei-1.20.1.jar')]),
        unpackDir: tmp.path,
      );
      expect(res.mods, isEmpty);
      expect(res.localModCount, 1);
      expect(
        resolvePackModPath(tmp.path, 'mods/new.jar'),
        '$inner${Platform.pathSeparator}new.jar',
        reason: '新下载要落到实际的 mods 目录，不能再造一份 <root>/mods',
      );
    });

    test('mrpack 真的缺 Mod 时仍然列出（不能把判定放宽成永不缺）', () {
      final tmp = _tmp();
      addTearDown(() => tmp.deleteSync(recursive: true));
      final res = analyzeModpackResources(
        info: mrpackInfo([mrFile('mods/other-1.0.jar')]),
        unpackDir: tmp.path,
      );
      expect(res.mods.map((m) => m.label), ['other-1.0.jar']);
    });

    test('CurseForge：modlist.html 的 slug 对上 zip 内 jar 时不报缺失', () {
      final tmp = _tmp();
      addTearDown(() => tmp.deleteSync(recursive: true));
      final manifest = jsonEncode({
        'minecraft': {
          'version': '1.20.1',
          'modLoaders': [
            {'id': 'forge-47.4.6', 'primary': true},
          ],
        },
        'manifestType': 'minecraftModpack',
        'manifestVersion': 1,
        'name': 'CFPack',
        'files': [
          {'projectID': 238222, 'fileID': 4593542, 'required': true},
        ],
      });
      final zip = Archive()
        ..addFile(ArchiveFile.bytes('manifest.json', utf8.encode(manifest)))
        ..addFile(ArchiveFile.bytes(
          'modlist.html',
          utf8.encode('<a href="https://www.curseforge.com/minecraft/'
              'mc-mods/jei/files/4593542">Just Enough Items</a>'),
        ))
        ..addFile(ArchiveFile.bytes('overrides/mods/jei-1.20.1.jar', [1, 2, 3]));
      final p = '${tmp.path}${Platform.pathSeparator}cf.zip';
      File(p).writeAsBytesSync(ZipEncoder().encode(zip)!);

      final info = detectModpack(p);
      expect(info.cfFileSlugs[4593542], 'jei');
      final res = analyzeModpackResources(info: info, archivePath: p);
      expect(res.mods, isEmpty, reason: '包内已有 jei，不该再联网解析并下载');
    });

    test('CurseForge：直链缓存里的真实文件名命中本地文件时不报缺失', () {
      final tmp = _tmp();
      addTearDown(() => tmp.deleteSync(recursive: true));
      final mods = '${tmp.path}${Platform.pathSeparator}mods';
      Directory(mods).createSync(recursive: true);
      File('$mods${Platform.pathSeparator}jei-1.20.1-15.2.0.27.jar')
          .writeAsBytesSync([1, 2, 3]);
      final info = ModpackInfo(
        ok: true,
        kind: ModpackKind.curseforge,
        path: 'x.zip',
        name: 'CFPack',
        mcVersion: '1.20.1',
        loader: 'forge-47.4.6',
        modCount: 1,
        index: {
          'files': [
            {'projectID': 238222, 'fileID': 4593542, 'required': true},
          ],
        },
      );
      final res = analyzeModpackResources(
        info: info,
        unpackDir: tmp.path,
        cfFileNames: const {'238222:4593542': 'jei-1.20.1-15.2.0.27.jar'},
      );
      expect(res.mods, isEmpty);
    });

    test('findModsDirs 兼容 .minecraft/mods 与顶层文件夹两种结构', () {
      final tmp = _tmp();
      addTearDown(() => tmp.deleteSync(recursive: true));
      final mcMods = '${tmp.path}${Platform.pathSeparator}.minecraft'
          '${Platform.pathSeparator}mods';
      Directory(mcMods).createSync(recursive: true);
      expect(findModsDirs(tmp.path).map((d) => d.path), contains(mcMods));

      final inner = '${tmp.path}${Platform.pathSeparator}Pack${Platform.pathSeparator}mods';
      Directory(inner).createSync(recursive: true);
      expect(findModsDirs(tmp.path).map((d) => d.path), contains(inner));
    });

    test('文件名身份键去掉加载器段，但不合并不同版本', () {
      expect(
        modNameKey('jei-1.20.1-forge-15.2.0.27.jar'),
        modNameKey('jei-1.20.1-15.2.0.27.jar'),
      );
      expect(
        modNameKey('jei-1.20.1-15.2.0.27.jar'),
        isNot(modNameKey('jei-1.20.1-15.2.0.28.jar')),
      );
    });

    test('readSelfModId 能读 fabric.mod.json 与 mods.toml', () {
      final tmp = _tmp();
      addTearDown(() => tmp.deleteSync(recursive: true));
      final fabric = Archive()
        ..addFile(ArchiveFile.bytes(
          'fabric.mod.json',
          utf8.encode('{"id":"jei","version":"1.0"}'),
        ));
      final p1 = '${tmp.path}${Platform.pathSeparator}f.jar';
      File(p1).writeAsBytesSync(ZipEncoder().encode(fabric)!);
      expect(readSelfModId(p1), 'jei');

      final forge = Archive()
        ..addFile(ArchiveFile.bytes(
          'META-INF/mods.toml',
          utf8.encode('modLoader="javafml"\n[[mods]]\nmodId="create"\n'),
        ));
      final p2 = '${tmp.path}${Platform.pathSeparator}g.jar';
      File(p2).writeAsBytesSync(ZipEncoder().encode(forge)!);
      expect(readSelfModId(p2), 'create');
    });
  });
}
