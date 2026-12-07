import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mc_localizer_flutter/core/http_client.dart';
import 'package:mc_localizer_flutter/launcher/authlib_asset.dart';

/// Windows 下找一个与系统临时目录不同盘符的可写目录，用于复现跨盘 rename。
/// 找不到（单盘机器 / 无权限）时返回 null，测试降级到系统临时目录仍能跑。
Future<Directory?> _crossDriveTempDir() async {
  final sysDrive = Directory.systemTemp.path.substring(0, 1).toUpperCase();
  for (final letter in 'DEFGHIJKLMNOPQRSTUVWXYZ'.split('')) {
    if (letter == sysDrive) continue;
    final root = Directory('$letter:\\');
    try {
      if (!root.existsSync()) continue;
      final d = await root.createTemp('authlib_cache_');
      return d;
    } catch (_) {
      continue;
    }
  }
  return null;
}

void main() {
  // rootBundle 读内置 asset 需要先初始化 binding。不初始化时 `load` 会抛异常，
  // 被 _materializeBundledJar 吞掉后降级去联网——测试就变成依赖外网可达，
  // 网络不畅时会卡到超时（曾出现 90 秒 TimeoutException）。
  TestWidgetsFlutterBinding.ensureInitialized();

  test('parseAuthlibLatest 解析 BMCLAPI 元数据', () {
    final body = jsonEncode({
      'build_number': 56,
      'version': '1.2.8',
      'checksums': {'sha256': 'abc123'},
    });
    final a = parseAuthlibLatest(body);
    expect(a.version, '1.2.8');
    expect(a.build, 56);
    expect(a.sha256, 'abc123');
    expect(a.fileName, 'authlib-injector-1.2.8.jar');
    expect(a.urls.first, contains('bmclapi2.bangbang93.com'));
  });

  test('parseAuthlibLatest 拒绝不完整元数据', () {
    expect(() => parseAuthlibLatest('{}'), throwsFormatException);
  });

  test('buildAuthlibAgentArg 含 apiRoot，空格路径不加内嵌引号', () {
    expect(
      buildAuthlibAgentArg(r'C:\tools\authlib.jar', 'http://127.0.0.1:1234'),
      '-javaagent:C:\\tools\\authlib.jar=http://127.0.0.1:1234',
    );
    // 内嵌引号会被 JVM 当成路径字符导致 agent 加载失败、游戏崩溃。
    expect(
      buildAuthlibAgentArg(r'C:\my tools\authlib.jar', 'http://localhost:1'),
      '-javaagent:C:\\my tools\\authlib.jar=http://localhost:1',
    );
  });

  test('fallbackArtifact 哈希是 64 位十六进制', () {
    final a = fallbackArtifact();
    expect(a.sha256.length, 64);
    expect(RegExp(r'^[0-9a-f]{64}$').hasMatch(a.sha256), true);
  });

  test('ensureAuthlibJar 把临时文件写在缓存目录内（跨盘可落盘）', () async {
    // 历史上下载到 systemTemp（C 盘）再 rename 到便携版 userdata（D 盘）会抛
    // errno 17「无法移到不同磁盘驱动器」。修复后临时文件与目标同目录，同盘 rename。
    // 这里用假字节 + MockClient，不碰真实网络；断言 tmp 落在 cacheDir 内。
    final fakeBytes = Uint8List.fromList(utf8.encode('fake-authlib-jar-bytes'));
    final fakeSha = sha256.convert(fakeBytes).toString();
    // Windows 下尽量把缓存目录放到与 systemTemp 不同的盘符，真正复现跨盘 rename。
    // 旧实现先下到 systemTemp（通常 C 盘）再 rename 到 D 盘会抛 errno 17。
    Directory cacheDir;
    if (Platform.isWindows) {
      cacheDir = await _crossDriveTempDir() ??
          await Directory.systemTemp.createTemp('authlib_cache_');
    } else {
      cacheDir = await Directory.systemTemp.createTemp('authlib_cache_');
    }

    final mock = MockClient((http.Request req) async {
      if (req.url.path.endsWith('latest.json')) {
        return http.Response(
          jsonEncode({
            'build_number': 56,
            'version': '1.2.8',
            'checksums': {'sha256': fakeSha},
          }),
          200,
        );
      }
      return http.Response.bytes(fakeBytes, 200);
    });
    setHttpClientFactoryForTesting(() => mock);
    addTearDown(resetHttpClientFactory);
    addTearDown(() async {
      // 本机 D 盘根的 ACL 只给 Authenticated Users Modify（没有删除子项权限），
      // 普通权限删这个跨盘缓存目录会抛「目录不是空的」；清理失败属于环境
      // 限制，不该把用例判红，重试几次后放行。
      for (var i = 0; i < 3; i++) {
        if (!cacheDir.existsSync()) return;
        try {
          cacheDir.deleteSync(recursive: true);
          return;
        } catch (_) {
          await Future<void>.delayed(const Duration(milliseconds: 150));
        }
      }
    });

    // 禁用内置资源，强制走网络下载分支；断言结果落盘 + 无 .tmp 残留。
    final jar = await ensureAuthlibJar(
      cacheDir.path,
      urlFetchDisabled: (url) => url == kBundledAuthlibAsset,
    );
    expect(File(jar).existsSync(), true);
    expect(File(jar).readAsBytesSync(), equals(fakeBytes));
    expect(
      cacheDir.listSync().where((f) => f.path.endsWith('.tmp')),
      isEmpty,
      reason: '校验通过后 .tmp 应被 rename 掉，不留残文件',
    );
  });

  test('内置 jar 优先落地，纯离线无需网络', () async {
    // 不注入任何 MockClient：若走到网络会失败/超时。内置 jar 应直接落盘。
    final cacheDir = await Directory.systemTemp.createTemp('authlib_bundled_');
    addTearDown(() async {
      if (cacheDir.existsSync()) cacheDir.deleteSync(recursive: true);
    });
    final jar = await ensureAuthlibJar(cacheDir.path);
    expect(File(jar).existsSync(), true);
    expect(
      sha256.convert(File(jar).readAsBytesSync()).toString(),
      kFallbackAuthlibSha256,
    );
    // 全量并发跑时这里要读整包 + 算 sha256，磁盘忙时偶发超默认 30 秒。
  }, timeout: const Timeout(Duration(seconds: 90)));
}
