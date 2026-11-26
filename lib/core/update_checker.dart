/// 检查更新：读取用户配置的 version.json，比对当前版本并给出提示。
///
/// version.json 约定：
///   { "version": "1.7.0", "url": "https://.../安装包.exe", "notes": "更新说明" }
/// 纯解析/比较函数不联网、不读平台，便于单测；联网部分单独封装。
library;

import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

/// 内置默认检查地址：指向一个返回**纯 JSON** 的 version.json 直链，实现开箱即用的更新提示。
///
/// 配置方法（详见 docs/UPDATE_HOSTING.md）：
/// 1. 在一个长期可用的公开仓库里放 version.json（内容见 docs/version.template.json）；
/// 2. 用「原始文件」直链填入下方常量，例如：
///    `https://raw.githubusercontent.com/<用户>/<仓库>/main/version.json`
///    （GitHub raw 返回 text/plain、无 Referer 校验、无签名过期，适合程序内 GET；
///     不要用夸克/网盘分享页或 Gitee raw——它们返回 HTML 或带 403/签名过期）；
/// 3. 每次发新版只需更新仓库里 version.json 的 version / url / notes。
///
/// 当前已配置自有托管（GitHub 公开仓库 pcypan/mc-workshop-update），开箱即用。
/// 每次发新版只需更新仓库里的 version.json，无需重新打包软件。
/// 用户在设置页可随时覆盖为自定义地址。
const String kDefaultUpdateUrl =
    'https://raw.githubusercontent.com/pcypan/mc-workshop-update/main/version.json';

/// 内置下载页（夸克分享链接）：检查到新版本时作为兜底下载入口展示。
/// 设置页「打开下载页」默认使用此地址，用户可随时覆盖。
const String kDefaultDownloadUrl =
    'https://pan.quark.cn/s/4fd6c99d415d';

/// 便携版下载页。便携 zip 与安装包放在同一个夸克分享目录
/// （/MC模组汉化器/），故默认与 kDefaultDownloadUrl 相同；
/// 若以后便携版单独托管，可在 version.json 里用 portableUrl 字段覆盖。
/// 设置页「下载便携版」按钮优先用 version.json 的 portableUrl，
/// 没有则用本常量。
const String kPortableDownloadUrl =
    'https://pan.quark.cn/s/4fd6c99d415d';

/// 从 version.json 文本解析出的更新信息。
class UpdateInfo {
  final String version; // 形如 1.3.0
  final String url; // 下载/发布页地址
  final String notes; // 更新说明
  final String sha256; // 安装包官方 SHA256（可选，用于校验下载完整性）
  final String portableUrl; // 便携版下载页（可选，缺省回退内置常量）

  const UpdateInfo({
    required this.version,
    this.url = '',
    this.notes = '',
    this.sha256 = '',
    this.portableUrl = '',
  });

  factory UpdateInfo.fromJson(Map<String, dynamic> json) {
    return UpdateInfo(
      version: (json['version'] ?? json['tag'] ?? '').toString().trim(),
      url: (json['url'] ?? json['download'] ?? '').toString().trim(),
      notes: (json['notes'] ?? json['changelog'] ?? json['body'] ?? '')
          .toString()
          .trim(),
      sha256: (json['sha256'] ?? json['hash'] ?? '').toString().trim(),
      portableUrl: (json['portableUrl'] ?? json['portable'] ?? '')
          .toString()
          .trim(),
    );
  }

  /// 解析失败返回 null（不抛异常，交给调用方给友好提示）。
  static UpdateInfo? tryParse(String text) {
    try {
      final decoded = jsonDecode(text);
      if (decoded is! Map<String, dynamic>) return null;
      final info = UpdateInfo.fromJson(decoded);
      if (info.version.isEmpty) return null;
      return info;
    } catch (_) {
      return null;
    }
  }
}

/// 语义化版本比较：a > b 返回正数，a < b 返回负数，相等返回 0。
/// 只比较数字段（忽略 v 前缀、预发布后缀），非数字段按 0 处理。
int compareVersion(String a, String b) {
  List<int> parts(String s) {
    var t = s.trim().toLowerCase();
    if (t.startsWith('v')) t = t.substring(1);
    // 只保留数字与点，预发布（-beta）等后缀忽略。
    final dotPart = t.split(RegExp(r'[-+]')).first;
    return dotPart
        .split('.')
        .map((x) => int.tryParse(x) ?? 0)
        .toList();
  }

  final pa = parts(a);
  final pb = parts(b);
  final n = pa.length > pb.length ? pa.length : pb.length;
  for (var i = 0; i < n; i++) {
    final x = i < pa.length ? pa[i] : 0;
    final y = i < pb.length ? pb[i] : 0;
    if (x != y) return x > y ? 1 : -1;
  }
  return 0;
}

/// 远端版本是否比当前版本新。
bool isNewer(String current, String remote) => compareVersion(remote, current) > 0;

/// 联网读取 version.json。失败抛异常，由调用方归类提示。
Future<String> fetchVersionJson(
  String url, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  final uri = Uri.parse(url);
  // 只接受明文 http/https：防止 file:// 读本地文件、data: 注入等。
  // 注意：HTTPS 之外的 http 仍允许（部分用户自建更新源），但不接受其它协议。
  if (uri.scheme != 'http' && uri.scheme != 'https') {
    throw FormatException('更新地址必须使用 http/https 协议：$url');
  }
  final client = HttpClient();
  try {
    final req = await client.getUrl(uri).timeout(timeout);
    final resp = await req.close().timeout(timeout);
    // Body 读取也必须带超时，防止服务端连上后挂起导致永久等待。
    final body = await utf8.decoder.bind(resp).join().timeout(timeout);
    if (resp.statusCode != 200) {
      throw Exception('HTTP ${resp.statusCode}');
    }
    return body;
  } finally {
    client.close();
  }
}

/// 一次完整检查：拉取 → 解析 → 比较。
/// 返回 UpdateInfo 表示有更新；返回 null 表示已是最新；失败抛异常。
Future<UpdateInfo?> checkForUpdate(
  String url,
  String currentVersion, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  final body = await fetchVersionJson(url, timeout: timeout);
  final info = UpdateInfo.tryParse(body);
  if (info == null) throw const FormatException('version.json 格式不对（缺 version 字段）');
  return isNewer(currentVersion, info.version) ? info : null;
}

/// 收集 chunked 转换最终产出的 Digest（crypto 未公开导出 DigestSink）。
class _DigestCapture implements Sink<Digest> {
  Digest? _value;
  Digest? get value => _value;
  @override
  void add(Digest data) => _value = data;
  @override
  void close() {}
}

/// 流式计算文件 SHA256（小写十六进制）。
/// 分块读取，安装包 15MB 也不会一次性读进内存阻塞 UI。
Future<String> sha256File(String path) async {
  final capture = _DigestCapture();
  final sink = sha256.startChunkedConversion(capture);
  final stream = File(path).openRead();
  await for (final chunk in stream) {
    sink.add(chunk);
  }
  sink.close();
  final digest = capture.value;
  if (digest == null) throw const FileSystemException('SHA256 计算未完成');
  return digest.toString();
}

/// 校验结果：_ok 一致、_mismatch 不一致、_noBaseline 未提供官方哈希。
enum Sha256CheckResult { ok, mismatch, noBaseline }

/// 比对本地文件与官方 SHA256。expected 为空时返回 noBaseline。
/// 比较时忽略大小写与首尾空白。
Future<Sha256CheckResult> verifyInstallerSha256(
  String path,
  String expected,
) async {
  final want = expected.trim().toLowerCase();
  if (want.isEmpty) return Sha256CheckResult.noBaseline;
  final actual = await sha256File(path);
  return actual.toLowerCase() == want
      ? Sha256CheckResult.ok
      : Sha256CheckResult.mismatch;
}

/// 校验结果 → 用户可操作的提示文案（纯函数，便于单测）。
///
/// 失败时不再只说「请重新下载」：给出官方哈希供手动比对，并明确告知
/// UI 提供了「打开下载页」入口可重新获取安装包。
String formatSha256CheckMessage(
  Sha256CheckResult result, {
  required String fileName,
  required String officialSha256,
  required String downloadUrl,
}) {
  final hashLine = officialSha256.isEmpty
      ? ''
      : '\n官方 SHA256：$officialSha256';
  final pageLine = downloadUrl.trim().isEmpty
      ? ''
      : '\n可用下方「打开下载页」重新获取安装包。';
  return switch (result) {
    Sha256CheckResult.ok =>
      '✅ $fileName 校验通过：与官方 SHA256 一致，文件完整可信。',
    Sha256CheckResult.mismatch =>
      '❌ $fileName 校验失败：SHA256 与官方不符。'
      '若安装包来自 GitHub Releases，因云端构建环境与官方发布包不同，哈希不一致属正常现象，可放心安装；'
      '完整性校验请以夸克网盘下载的安装包为准。若来自其它渠道，文件可能损坏或被替换，建议不要安装。'
      '$pageLine$hashLine',
    Sha256CheckResult.noBaseline =>
      '⚠️ version.json 未提供官方 SHA256，无法验证 $fileName 是否完整。'
      '如非来自官方下载页请谨慎安装。$pageLine$hashLine',
  };
}
