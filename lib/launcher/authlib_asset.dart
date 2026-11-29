/// authlib-injector jar 的下载、校验与缓存。
///
/// 来源：BMCLAPI 镜像（国内快）→ 官方站兜底。用镜像的 latest.json 动态取版本号
/// 与 SHA-256，避免硬编码版本过期；下载后用 SHA-256 校验，不通过则删除不留残文件。
///
/// 合规：authlib-injector 是 AGPL-3.0，本软件仅把它作为外部 jar 调用（不打包进本体），
/// 属于 AGPL 例外允许的场景；需在 THIRD_PARTY_DATA.md 标注来源与协议。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../core/http_client.dart' show newHttpClient;

/// 已知可用版本兜底（BMCLAPI latest.json 拉取失败时使用）。
/// 来源：https://bmclapi2.bangbang93.com/mirrors/authlib-injector/artifact/latest.json
const String kFallbackAuthlibVersion = '1.2.8';
const int kFallbackAuthlibBuild = 56;
const String kFallbackAuthlibSha256 =
    '9c7f4343e6c82034958ffb48c14a2cb0c85928be7283103ce17da00c6d5a7b10';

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

/// 确保 jar 在 [cacheDir] 中可用，返回其绝对路径；失败抛异常。
///
/// 流程：① 缓存中已有且 SHA-256 匹配 → 直接用；② 拉 latest.json（失败用兜底版本）；
/// ③ 多源下载 → 校验 → 命中即返回；④ 全部失败删除临时文件，抛最后一条错误。
Future<String> ensureAuthlibJar(
  String cacheDir, {
  bool Function(String url)? urlFetchDisabled,
}) async {
  final client = newHttpClient();
  Directory? tmpDir;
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

    // 2) 多源下载到临时目录，逐个校验。
    tmpDir = await Directory.systemTemp.createTemp('authlib_dl_');
    final tmpFile = File('${tmpDir.path}${Platform.pathSeparator}${artifact.fileName}');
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
    if (tmpDir != null && tmpDir.existsSync()) {
      try {
        await tmpDir.delete(recursive: true);
      } catch (_) {}
    }
  }
}

/// 构造注入参数。`jarPath` 含空格时用双引号包裹（Java 参数解析要求）。
String buildAuthlibAgentArg(String jarPath, String apiRoot) {
  final quoted = jarPath.contains(' ') ? '"$jarPath"' : jarPath;
  return '-javaagent:$quoted=$apiRoot';
}

/// 构造 client 侧标识参数（HMCL 同款，避免 agent 误判为服务端）。
const String kAuthlibSideArg = '-Dauthlibinjector.side=client';
