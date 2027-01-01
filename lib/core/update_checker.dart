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
/// 当前主源：**发布仓库自身**的 `docs/version.json`，由 CI 在出包那一步用
/// 安装包真实 SHA256 生成并提交（见 `.github/workflows/release.yml`）。
///
/// 这样做的好处：版本号与哈希同源于同一次构建，不存在「本地打包一份、CI 又
/// 打一份，声明值只对得上其中一份」的历史问题（v1.10.22 就栽在这上面）。
/// 每次发版无需人工回填任何哈希。
///
/// 用户在设置页可随时覆盖为自定义地址。
const String kDefaultUpdateUrl =
    'https://gh-proxy.com/https://raw.githubusercontent.com/'
    'pcypan/mc-workshop/main/docs/version.json';

/// 备用更新地址：主源不可达或报的版本不比当前新时依次尝试。
///
/// 第一项是历史独立更新仓库 `pcypan/mc-workshop-update`：≤1.10.23 的旧客户端
/// 只认它，故过渡期内本地发版脚本仍会同步写入；确认旧版本基本升级完即可移除。
/// 实测国内直连 raw.githubusercontent.com 会超时，故主源走镜像；
/// jsdelivr 有几分钟 CDN 缓存，但作为备源足够可靠；官方 raw 留给海外网络。
const List<String> kFallbackUpdateUrls = [
  'https://gh-proxy.com/https://raw.githubusercontent.com/'
      'pcypan/mc-workshop-update/main/version.json',
  'https://ghfast.top/https://raw.githubusercontent.com/'
      'pcypan/mc-workshop/main/docs/version.json',
  'https://cdn.jsdelivr.net/gh/pcypan/mc-workshop@main/docs/version.json',
  'https://raw.githubusercontent.com/pcypan/mc-workshop/main/docs/version.json',
];

/// 安装包直链可用的 GitHub 加速镜像前缀（按实测速度排序，客户端依次尝试）。
///
/// 只对 `https://github.com/...` 原始资产地址生效：version.json 里只写一条
/// 镜像链接，客户端也能据此展开出多个候选源（见 [UpdateInfo.installerDownloadUrls]）。
/// 2026-12 实测：gh-proxy 3.4–3.9 MB/s、ghfast.top ≈1.1 MB/s，官方直连 ≈0.01 MB/s。
/// 同期 ghproxy.net 只有 ≈0.21 MB/s，故意**不**列进来：竞速会从这两个可用源里
/// 挑快的，多列一个慢源只会多一次探测请求；文档 [UPDATE_HOSTING.md] 的说法已与此对齐。
const List<String> kInstallerMirrorPrefixes = [
  'https://gh-proxy.com/',
  'https://ghfast.top/',
];

/// 永久最新发布页：不包含具体版本号，发新版后无需随客户端改常量。
/// 手动下载入口打开该页面，由 GitHub 展示最新安装包与便携版附件。
const String kLatestReleasesUrl =
    'https://github.com/pcypan/mc-workshop/releases/latest';

/// 设置页「下载安装包」的兜底地址。旧版本曾在这里固化具体 Release 直链，
/// 发新版后本地配置仍停留在旧版本；统一改为永久 Latest 发布页。
const String kDefaultDownloadUrl = kLatestReleasesUrl;

/// 便携版下载入口同样进入最新发布页；检查更新拿到显式便携地址时仍可覆盖。
const String kPortableDownloadUrl = kLatestReleasesUrl;

/// 夸克网盘备用分享页（仅作为备用入口，不参与自动更新下载）。
const String kBackupDownloadUrl = 'https://pan.quark.cn/s/df8e41081cb4';

/// 从 version.json 文本解析出的更新信息。
class UpdateInfo {
  final String version; // 形如 1.3.0
  final String url; // 下载/发布页地址
  final String notes; // 更新说明
  final String sha256; // 安装包官方 SHA256（可选，用于校验下载完整性）
  final String portableUrl; // 便携版下载页（可选，缺省回退内置常量）

  /// 安装包直链（可选）。检查更新发现新版时，自动更新会优先用它下载，
  /// 因为 [url] 通常是夸克分享页这类 HTML 页面，无法直接下载。
  final String directUrl;

  /// 备用直链。主源（通常是国内可达的镜像）失败时自动回退。
  final String directUrlFallback;

  const UpdateInfo({
    required this.version,
    this.url = '',
    this.notes = '',
    this.sha256 = '',
    this.portableUrl = '',
    this.directUrl = '',
    this.directUrlFallback = '',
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
      directUrl: (json['directUrl'] ?? json['installerUrl'] ?? json['exeUrl'] ?? '')
          .toString()
          .trim(),
      directUrlFallback:
          (json['directUrlFallback'] ?? json['fallbackUrl'] ?? '')
              .toString()
              .trim(),
    );
  }

  /// 可用于自动下载的安装包直链。
  ///
  /// 优先级：显式 directUrl > url 本身是 .exe 直链 >
  /// url 指向 GitHub Release 标签页时按本机附件命名规则构造 >
  /// 空串（只能手动打开下载页）。
  String get installerDownloadUrl {
    final direct = directUrl.trim();
    if (direct.isNotEmpty && _isHttpUrl(direct)) return direct;

    final page = url.trim();
    if (page.isEmpty || !_isHttpUrl(page)) return '';
    if (page.toLowerCase().split(RegExp(r'[?#]')).first.endsWith('.exe')) {
      return page;
    }

    // https://github.com/<owner>/<repo>/releases/tag/vX.Y.Z
    final m = RegExp(
      r'^https?://github\.com/([^/]+)/([^/]+)/releases/tag/v?(\d+\.\d+\.\d+)',
      caseSensitive: false,
    ).firstMatch(page);
    if (m != null) {
      final v = m.group(3)!;
      return 'https://github.com/${m.group(1)}/${m.group(2)}/releases/'
          'download/v$v/MCWorkshop_Setup_v$v.exe';
    }
    return '';
  }

  /// 自动更新依次尝试的下载地址。
  ///
  /// 顺序：显式 directUrl（清单里写的那条）→ directUrlFallback →
  /// 由 GitHub 原始资产地址展开的其余加速镜像 → 官方直链。
  /// 这样 version.json 只需维护一条镜像链接，客户端也能拿到多个可用源，
  /// 遇到某个镜像限速/挂掉时自动换下一个（见 [AutoUpdater] 的源竞速）。
  List<String> get installerDownloadUrls {
    final primary = installerDownloadUrl;
    if (primary.isEmpty) return const <String>[];
    final urls = <String>[primary];
    void addIfUseful(String u) {
      final s = u.trim();
      if (s.isEmpty || !_isHttpUrl(s)) return;
      if (urls.contains(s)) return;
      urls.add(s);
    }

    // 顺序：显式 directUrl → 其余加速镜像 → directUrlFallback → 官方原始直链。
    // 镜像必须排在官方直链前面：2026-12 实测 github.com 直连只有 0.01 MB/s，
    // 若它因为写在 directUrlFallback 里而排到镜像之前，竞速探测失败退回
    // 清单顺序时就会先卡在几乎不可用的直链上。
    final fallback = directUrlFallback.trim();

    // 把镜像前缀剥掉还原出 github.com 原始地址，再套上其余镜像。
    final raw = _stripGithubMirror(primary) ?? _stripGithubMirror(fallback);
    if (raw != null) {
      for (final p in kInstallerMirrorPrefixes) {
        addIfUseful('$p$raw');
      }
    }
    addIfUseful(fallback);
    if (raw != null) addIfUseful(raw);
    return urls;
  }

  /// 剥掉镜像前缀，得到 `https://github.com/...` 原始地址；非 GitHub 资产返回 null。
  static String? _stripGithubMirror(String u) {
    final s = u.trim();
    if (s.isEmpty || !_isHttpUrl(s)) return null;
    for (final p in kInstallerMirrorPrefixes) {
      if (s.startsWith(p)) {
        final rest = s.substring(p.length);
        return rest.startsWith('https://github.com/') ? rest : null;
      }
    }
    if (s.startsWith('https://github.com/') ||
        s.startsWith('http://github.com/')) {
      return s;
    }
    return null;
  }

  static bool _isHttpUrl(String s) {
    final u = Uri.tryParse(s);
    return u != null && (u.scheme == 'http' || u.scheme == 'https') && u.host.isNotEmpty;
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

/// 判断是否为旧版本自动保存的 GitHub 安装包固定链接。
///
/// 这类 URL 含 `/download/vX.Y.Z/` 和具体安装包文件名，属于程序自动生成、
/// 会随发版过期的地址；迁移到永久 Latest 页面。用户手工填写的其他地址不动。
bool isPinnedOfficialInstallerUrl(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return false;
  final uri = Uri.tryParse(s);
  if (uri == null ||
      uri.scheme != 'https' ||
      uri.host.toLowerCase() != 'github.com') {
    return false;
  }
  final segments = uri.pathSegments;
  if (segments.length < 6) return false;
  return segments[0] == 'pcypan' &&
      segments[1] == 'mc-workshop' &&
      segments[2] == 'releases' &&
      segments[3] == 'download' &&
      segments.last.startsWith('MCWorkshop_Setup_') &&
      segments.last.toLowerCase().endsWith('.exe');
}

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

/// 多源检查：主地址优先，其余地址作为兜底与**交叉校验**。
///
/// 规则：
/// - 任一源报告「有新版」即返回该新版（省掉后续请求）；
/// - 某个源返回的版本不比当前新时**不立即下结论**，继续查备源——主源可能是
///   CDN 旧缓存（GitHub raw 常见），只信它一个会漏掉真正的新版本；
/// - 所有源解析成功但都没有新版，返回 null；全部失败才抛汇总异常。
///
/// [fetch] 可注入以便单测覆盖「主源失败、备源成功」；默认走 fetchVersionJson。
Future<UpdateInfo?> checkForUpdateWithFallback(
  String primaryUrl,
  String currentVersion, {
  List<String> fallbacks = kFallbackUpdateUrls,
  Duration timeout = const Duration(seconds: 20),
  Future<String> Function(String url, {Duration timeout})? fetch,
}) async {
  final getter = fetch ?? fetchVersionJson;
  final urls = <String>[primaryUrl, ...fallbacks]
      .where((u) => u.trim().isNotEmpty)
      .toList();
  final errors = <String>[];
  var parsed = 0;
  for (final url in urls) {
    try {
      final body = await getter(url, timeout: timeout);
      final info = UpdateInfo.tryParse(body);
      if (info == null) {
        throw const FormatException('version.json 格式不对（缺 version 字段）');
      }
      parsed++;
      if (isNewer(currentVersion, info.version)) return info;
    } catch (e) {
      errors.add('$url → $e');
    }
  }
  if (parsed > 0) return null;
  throw Exception('所有更新地址均不可用：${errors.join('；')}');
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
      '❌ $fileName 校验失败：SHA256 与官方不符，文件可能损坏或被替换，'
      '建议不要安装，请重新获取官方安装包。$pageLine$hashLine',
    Sha256CheckResult.noBaseline =>
      '⚠️ version.json 未提供官方 SHA256，无法验证 $fileName 是否完整。'
      '如非来自官方下载页请谨慎安装。$pageLine$hashLine',
  };
}
