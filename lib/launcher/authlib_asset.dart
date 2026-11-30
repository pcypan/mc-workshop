/// authlib-injector jar 的内置、下载与缓存。
///
/// 优先级：① 安装包内置的 jar（assets/authlib-injector-*.jar，纯离线首次可用）；
/// ② 内置资源缺失/校验不过时，走 BMCLAPI 镜像下载 → 官方站兜底。
/// 下载用 latest.json 动态取版本号与 SHA-256；所有落盘前都做 SHA-256 校验，
/// 不通过则删除不留残文件。临时文件写在缓存目录内（与目标同盘），避免 Windows
/// 跨盘符 rename 失败。
///
/// 合规：authlib-injector 是 AGPL-3.0，本软件以未经修改的二进制形式随包分发并作为
/// 外部 jar 调用，属于 AGPL 例外允许的场景；来源与协议见 THIRD_PARTY_DATA.md。
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart' show rootBundle;

import '../core/http_client.dart' show newHttpClient;

/// 已知可用版本兜底（BMCLAPI latest.json 拉取失败时使用）。
/// 来源：https://bmclapi2.bangbang93.com/mirrors/authlib-injector/artifact/latest.json
const String kFallbackAuthlibVersion = '1.2.8';
const int kFallbackAuthlibBuild = 56;
const String kFallbackAuthlibSha256 =
    '9c7f4343e6c82034958ffb48c14a2cb0c85928be7283103ce17da00c6d5a7b10';

/// 随安装包分发的 jar（在 pubspec.yaml 声明为 asset，构建时进 flutter_assets）。
/// 版本号与上面的兜底常量保持一致；升级时三处（文件名、version、sha256）同步改。
const String kBundledAuthlibAsset =
    'assets/authlib-injector-$kFallbackAuthlibVersion.jar';

const String _kMirrorBase = 'https://bmclapi2.bangbang93.com/mirrors/authlib-injector';
const String _kOfficialBase = 'https://authlib-injector.yushi.moe';

class AuthlibArtifact {
  final String version;
  final int build;
  final String sha256;
  final List<String> urls;

  const AuthlibArtifact({
    required this.version,
    required this.build,
    required this.sha256,
    required this.urls,
  });

  String get fileName => 'authlib-injector-$version.jar';
}

/// 解析 BMCLAPI latest.json。纯函数便于单测。
AuthlibArtifact parseAuthlibLatest(String body) {
  final j = jsonDecode(body) as Map<String, dynamic>;
  final version = (j['version'] as String?) ?? '';
  final build = j['build_number'] is int ? j['build_number'] as int : 0;
  final checksums = j['checksums'];
  final sha = checksums is Map ? (checksums['sha256'] as String?) ?? '' : '';
  if (version.isEmpty || sha.isEmpty || build <= 0) {
    throw const FormatException('authlib-injector 元数据不完整');
  }
  return AuthlibArtifact(
    version: version,
    build: build,
    sha256: sha,
    urls: [
      '$_kMirrorBase/artifact/$build/authlib-injector-$version.jar',
      '$_kOfficialBase/artifact/$build/authlib-injector-$version.jar',
    ],
  );
}

AuthlibArtifact fallbackArtifact() => const AuthlibArtifact(
      version: kFallbackAuthlibVersion,
      build: kFallbackAuthlibBuild,
      sha256: kFallbackAuthlibSha256,
      urls: [
        '$_kMirrorBase/artifact/$kFallbackAuthlibBuild/authlib-injector-$kFallbackAuthlibVersion.jar',
        '$_kOfficialBase/artifact/$kFallbackAuthlibBuild/authlib-injector-$kFallbackAuthlibVersion.jar',
      ],
    );

/// 把安装包内置的 jar 落到缓存目录（同盘写，纯离线可用）。成功返回绝对路径，
/// 内置资源缺失或校验不过返回 null（调用方降级到网络下载）。
Future<String?> _materializeBundledJar(
  String cacheDir, {
  bool Function(String url)? urlFetchDisabled,
}) async {
  // 测试可通过禁用该 URL 表达「假装没有内置资源」，走网络下载分支。
  if (urlFetchDisabled != null && urlFetchDisabled(kBundledAuthlibAsset)) {
    return null;
  }
  try {
    final data = await rootBundle.load(kBundledAuthlibAsset);
    final bytes = Uint8List.view(
      data.buffer,
      data.offsetInBytes,
      data.lengthInBytes,
    );
    final sha = sha256.convert(bytes).toString();
    if (sha.toLowerCase() != kFallbackAuthlibSha256.toLowerCase()) return null;

    final dir = Directory(cacheDir)..createSync(recursive: true);
    final target = '${dir.path}${Platform.pathSeparator}'
        'authlib-injector-$kFallbackAuthlibVersion.jar';
    final cached = File(target);
    if (cached.existsSync()) {
      final cachedSha = sha256.convert(cached.readAsBytesSync()).toString();
      if (cachedSha.toLowerCase() == kFallbackAuthlibSha256.toLowerCase()) {
        return target;
      }
    }
    // 与网络下载同理：临时文件写在缓存目录内，校验通过再同盘 rename。
    final tmp = File('$target.tmp');
    await tmp.writeAsBytes(bytes);
    if (cached.existsSync()) await cached.delete();
    await tmp.rename(target);
    return target;
  } catch (_) {
    return null;
  }
}

/// 确保 jar 在 [cacheDir] 中可用，返回其绝对路径；失败抛异常。
///
/// 流程：① 内置资源（离线可用）→ ② 缓存中已有且 SHA-256 匹配 → 直接用；
/// ③ 拉 latest.json（失败用兜底版本）→ ④ 多源下载 → 校验 → 命中即返回；
/// ⑤ 全部失败删除临时文件，抛最后一条错误。
Future<String> ensureAuthlibJar(
  String cacheDir, {
  bool Function(String url)? urlFetchDisabled,
}) async {
  // 优先用安装包内置 jar：纯离线、无网络请求、启动更快。
  final bundled = await _materializeBundledJar(
    cacheDir,
    urlFetchDisabled: urlFetchDisabled,
  );
  if (bundled != null) return bundled;

  final client = newHttpClient();
  try {
    // 1) 先扫缓存：任何 authlib-injector-*.jar 只要哈希与 latest 匹配就能用。
    //    为避免每次都联网，先尝试解析 latest（失败再退回遍历已知版本）。
    AuthlibArtifact artifact;
    try {
      final resp = await client.get(Uri.parse('$_kMirrorBase/artifact/latest.json'));
      if (resp.statusCode != 200) throw StateError('HTTP ${resp.statusCode}');
      artifact = parseAuthlibLatest(resp.body);
    } catch (_) {
      artifact = fallbackArtifact();
    }

    final dir = Directory(cacheDir)..createSync(recursive: true);
    final target = '${dir.path}${Platform.pathSeparator}${artifact.fileName}';
    final cached = File(target);
    if (cached.existsSync()) {
      final sha = sha256.convert(cached.readAsBytesSync()).toString();
      if (sha.toLowerCase() == artifact.sha256.toLowerCase()) return target;
    }

    // 2) 多源下载、逐个校验。
    //    临时文件必须落在「缓存目录内」：Windows 下 File.rename 不支持跨盘符，
    //    过去先下到 systemTemp（C 盘）再 rename 到便携版 userdata（如 D 盘）会抛
    //    "系统无法将文件移到不同的磁盘驱动器 (errno 17)"，导致离线皮肤注入失败。
    //    下载到同盘的同名 .tmp 文件，校验通过后再同盘 rename（原子替换）。
    final tmpFile = File('$target.tmp');
    Object? lastError;
    for (final url in artifact.urls) {
      if (urlFetchDisabled != null && urlFetchDisabled(url)) continue;
      try {
        final resp = await client.get(Uri.parse(url));
        if (resp.statusCode != 200) {
          lastError = StateError('下载失败 HTTP ${resp.statusCode}: $url');
          continue;
        }
        await tmpFile.writeAsBytes(resp.bodyBytes);
        final sha = sha256.convert(resp.bodyBytes).toString();
        if (sha.toLowerCase() != artifact.sha256.toLowerCase()) {
          lastError = StateError('SHA-256 校验不符: $url');
          await tmpFile.delete();
          continue;
        }
        // 校验通过再原子替换到缓存目录（旧的同名文件先删）。
        if (cached.existsSync()) await cached.delete();
        await tmpFile.rename(target);
        return target;
      } catch (e) {
        lastError = e;
        if (tmpFile.existsSync()) {
          try {
            await tmpFile.delete();
          } catch (_) {}
        }
      }
    }
    throw lastError ?? StateError('没有可用的 authlib-injector 下载源');
  } finally {
    client.close();
  }
}

/// 构造注入参数。
///
/// 注意：`jarPath` 含空格时「不能」在这里加双引号——Dart 的 Process.start 在
/// Windows 下会自动为含空格的 argv 整体加引号，参数内再嵌一层会被 JVM 当成路径
/// 字符，导致 "Error opening zip file or JAR manifest missing" 并崩溃。传原始路径。
String buildAuthlibAgentArg(String jarPath, String apiRoot) =>
    '-javaagent:$jarPath=$apiRoot';

/// 构造 client 侧标识参数（HMCL 同款，避免 agent 误判为服务端）。
const String kAuthlibSideArg = '-Dauthlibinjector.side=client';
