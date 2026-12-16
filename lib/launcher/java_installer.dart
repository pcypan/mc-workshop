/// Java 运行时自动下载：支持 Temurin / Microsoft / Zulu / Mojang 多发行版。
///
/// 下载完解压到 `<安装根>/jdk-<major>`，之后 Java 探测会自动发现它。
/// 安装根默认是 `<数据目录>/java`；该目录被安全软件或 ACL 拒绝写入时，
/// 会自动回退到程序目录 / 本机应用数据 / 临时目录（见 core/java_root.dart）。
/// 目录名保持 `jdk-<major>` 不变，兼容既有配置与探测逻辑。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:http/http.dart' as http;

import '../core/http_client.dart' show newHttpClient;
import '../core/java_root.dart'
    show JavaInstallDirException, JavaRootCandidate, pickWritableJavaRoot;
import 'downloader.dart' show DownloadTaskProgress;

const _ua = {'User-Agent': 'MCModLocalizer/4.0 (launcher module)'};

/// 可下载的 Java 发行版。
enum JavaVendor {
  temurin('Eclipse Temurin', 'eclipse'),
  microsoft('Microsoft Build of OpenJDK', 'microsoft'),
  zulu('Azul Zulu', 'zulu'),
  mojang('Mojang 官方 JRE', 'mojang');

  const JavaVendor(this.label, this.id);
  final String label;
  final String id;

  static JavaVendor fromId(String id) => JavaVendor.values.firstWhere(
        (e) => e.id == id || e.name == id,
        orElse: () => JavaVendor.temurin,
      );
}

/// 一次 Java 下载请求的完整偏好。
class JavaFlavor {
  final JavaVendor vendor;
  /// true = JRE（体积更小），false = JDK。
  final bool jre;
  /// x64 / arm64。
  final String arch;

  const JavaFlavor({
    this.vendor = JavaVendor.temurin,
    this.jre = false,
    this.arch = 'x64',
  });

  JavaFlavor copyWith({
    JavaVendor? vendor,
    bool? jre,
    String? arch,
  }) =>
      JavaFlavor(
        vendor: vendor ?? this.vendor,
        jre: jre ?? this.jre,
        arch: arch ?? this.arch,
      );

  Map<String, dynamic> toJson() => {
        'vendor': vendor.id,
        'jre': jre,
        'arch': arch,
      };

  factory JavaFlavor.fromJson(Map<String, dynamic> j) => JavaFlavor(
        vendor: JavaVendor.fromId('${j['vendor'] ?? 'temurin'}'),
        jre: (j['jre'] as bool?) ?? false,
        arch: (j['arch'] as String?) ?? 'x64',
      );
}

/// 解析出的下载地址（各发行版 API 结构不同，统一成这个模型）。
class JavaAsset {
  final String link;
  final String name;
  final int size;
  final String version;
  final JavaVendor vendor;

  const JavaAsset({
    required this.link,
    required this.name,
    required this.size,
    required this.version,
    required this.vendor,
  });
}

class JavaDownloadResult {
  final String javaExe;
  final String version;

  /// 实际使用的安装根（`<root>/jdk-<major>/...`）。数据目录不可写时会回退到
  /// 别的根，调用方用它把这枚记录持久化，保证下次探测还找得到。
  final String root;
  const JavaDownloadResult(this.javaExe, this.version, {this.root = ''});
}

/// 一条 Java 版本推荐规则：PCL McLaunchJava 经验表的简化版。
class JavaRecommendation {
  /// 推荐安装的 major（null = 不推荐特定版本）。
  final int? preferred;
  /// 允许的最低 major。
  final int min;
  /// 允许的最高 major（null = 不限）。
  final int? max;
  /// 命中原因，给 UI 显示。
  final String reason;

  const JavaRecommendation({
    this.preferred,
    required this.min,
    this.max,
    required this.reason,
  });

  bool matches(int major) => major >= min && (max == null || major <= max!);
}

int _segment(String v, int index) {
  final parts = v.trim().split(RegExp(r'[.\-_]'));
  return parts.length > index ? (int.tryParse(parts[index]) ?? 0) : 0;
}

/// 加载器/渲染库叠加特征。UI 可传 `loader: 'forge,optifine'` 这样的组合串。
class JavaFeatures {
  final bool forge;
  final bool neoForge;
  final bool fabric;
  final bool optifine;
  /// NeoForge 1.21.4+ 引入的渲染库，强制 Java 21。
  final bool intersect;

  const JavaFeatures({
    this.forge = false,
    this.neoForge = false,
    this.fabric = false,
    this.optifine = false,
    this.intersect = false,
  });

  factory JavaFeatures.fromLoader(String loader) {
    final l = loader.toLowerCase();
    return JavaFeatures(
      forge: l.contains('forge') && !l.contains('neoforge'),
      neoForge: l.contains('neoforge'),
      fabric: l.contains('fabric') || l.contains('quilt'),
      optifine: l.contains('optifine'),
      intersect: l.contains('intersect'),
    );
  }
}

/// 按 MC 版本 + 加载器推荐 Java 版本。
/// 对齐 PCL 的历史特例：1.7.2 Forge 必须 Java 7；Forge 34.x~36.x 上限 Java 8；
/// 1.18+ 需要 Java 17；1.20.5+ / 1.21 需要 Java 21。
/// 叠加规则：OptiFine（1.13–1.16）推荐 Java 8–11；Intersect（1.21.4+）强制 Java 21。
JavaRecommendation recommendJava(
  String mcVersion, {
  String loader = '',
  JavaFeatures? features,
}) {
  final f = features ?? JavaFeatures.fromLoader(loader);
  final major = _segment(mcVersion, 0);
  final minor = _segment(mcVersion, 1);
  final patch = _segment(mcVersion, 2);

  bool ge(int ma, int mi) => major > ma || (major == ma && minor >= mi);

  JavaRecommendation withOptifine(JavaRecommendation r) {
    if (!f.optifine) return r;
    return JavaRecommendation(
      preferred: r.preferred,
      min: r.min,
      max: r.max,
      reason: '${r.reason}；OptiFine 对 Java 版本敏感，启动失败时优先试 Java 8',
    );
  }

  // Mojang 从 1.26 起把版本 id 写成「26.x.y」（去掉 1. 前缀），
  // 需要 Java 25（json 里 javaVersion.majorVersion=25，且 JVM 参数含
  // --sun-misc-unsafe-memory-access=allow，Java 21 会直接退出码 1）。
  // 必须早于通用 ge(1,21) 规则，否则会被误判成 Java 21。
  if (major >= 26) {
    return const JavaRecommendation(
      preferred: 25,
      min: 25,
      reason: '1.26+ 需要 Java 25',
    );
  }
  // Intersect（NeoForge 1.21.4+ 渲染库）必须 Java 21，优先于所有版本规则。
  if (f.intersect || (f.neoForge && ge(1, 21) && minor >= 4)) {
    return const JavaRecommendation(
      preferred: 21,
      min: 21,
      reason: 'Intersect 渲染库（1.21.4+）需要 Java 21',
    );
  }
  if (ge(1, 21) || (major == 1 && minor == 20 && patch >= 5)) {
    return withOptifine(const JavaRecommendation(
      preferred: 21,
      min: 21,
      reason: '1.20.5+ / 1.21 需要 Java 21',
    ));
  }
  if (ge(1, 18)) {
    return withOptifine(const JavaRecommendation(
      preferred: 17,
      min: 17,
      reason: '1.18+ 需要 Java 17',
    ));
  }
  if (major == 1 && minor == 17) {
    return withOptifine(const JavaRecommendation(
      preferred: 17,
      min: 16,
      reason: '1.17 需要 Java 16+',
    ));
  }
  // Forge 特例必须先于通用版本规则，否则 1.16 会被通用规则提前截住。
  if (mcVersion.trim() == '1.7.2' && f.forge) {
    return const JavaRecommendation(
      preferred: 7,
      min: 7,
      max: 7,
      reason: '1.7.2 Forge 必须 Java 7',
    );
  }
  if (f.forge && major == 1 && minor >= 14 && minor <= 16) {
    return const JavaRecommendation(
      preferred: 8,
      min: 8,
      max: 8,
      reason: 'Forge 34.x~36.x 只能用 Java 8',
    );
  }
  // OptiFine 1.13–1.16：官方推荐 Java 8–11，避免新版 Java 的兼容问题。
  if (f.optifine && major == 1 && minor >= 13 && minor <= 16) {
    return const JavaRecommendation(
      preferred: 8,
      min: 8,
      max: 11,
      reason: 'OptiFine（1.13–1.16）推荐 Java 8–11',
    );
  }
  if (major == 1 && minor == 16) {
    return withOptifine(const JavaRecommendation(
      preferred: 16,
      min: 8,
      max: 16,
      reason: '1.16 推荐 Java 8–16',
    ));
  }
  if (major == 1 && minor == 13) {
    return withOptifine(const JavaRecommendation(
      preferred: 8,
      min: 8,
      max: 11,
      reason: '1.13 推荐 Java 8–11',
    ));
  }
  return withOptifine(const JavaRecommendation(
    preferred: 8,
    min: 8,
    reason: '老版本推荐 Java 8',
  ));
}

/// 从 Adoptium API 返回的 JSON 解析下载地址。
/// Temurin / Microsoft 都走 Adoptium API，只是 vendor 参数不同。
JavaAsset parseAdoptiumAsset(Object? decoded, JavaVendor vendor) {
  final arr = decoded as List?;
  if (arr == null || arr.isEmpty) {
    throw Exception('${vendor.label} 没有返回可用的 Java 安装包');
  }
  final first = arr.first;
  if (first is! Map) throw Exception('${vendor.label} 返回格式异常');
  final binary = first['binary'];
  final pkg = binary is Map ? binary['package'] : null;
  if (pkg is! Map) throw Exception('${vendor.label} 没有返回安装包信息');
  final vRaw = first['version'];
  final version = vRaw is Map
      ? '${vRaw['semver'] ?? vRaw['openjdk_version'] ?? vRaw['major'] ?? ''}'
      : '$vRaw';
  return JavaAsset(
    link: '${pkg['link'] ?? ''}',
    name: '${pkg['name'] ?? 'java.zip'}',
    size: (pkg['size'] as num?)?.toInt() ?? 0,
    version: version,
    vendor: vendor,
  );
}

/// 从 Azul API 返回的 JSON 解析 Zulu 安装包。
JavaAsset parseZuluAsset(Object? decoded) {
  final arr = decoded as List?;
  if (arr == null || arr.isEmpty) {
    throw Exception('Zulu 没有返回可用的 Java 安装包');
  }
  final first = arr.first;
  if (first is! Map) throw Exception('Zulu 返回格式异常');
  return JavaAsset(
    link: '${first['download_url'] ?? ''}',
    name: '${first['name'] ?? 'zulu.zip'}',
    size: (first['size'] as num?)?.toInt() ?? 0,
    version: '${first['java_version'] ?? ''}',
    vendor: JavaVendor.zulu,
  );
}

/// 从 Mojang java-runtime all.json 里解析指定 major 的 Windows x64 JRE。
JavaAsset parseMojangAsset(Object? decoded, int major) {
  final root = decoded as Map?;
  if (root == null) throw Exception('Mojang 运行时清单格式异常');
  final win = root['windows-x64'];
  if (win is! Map) throw Exception('Mojang 清单里没有 windows-x64');
  String? key;
  for (final k in win.keys) {
    if (k.toString().split('.').last == '$major') {
      key = k.toString();
      break;
    }
  }
  key ??= 'java.$major';
  final group = win[key];
  if (group is! Map) throw Exception('Mojang 清单里没有 Java $major');
  // Mojang 清单同一 major 下分 runtime / manifest，取带 url 的那组。
  Object? list;
  for (final tag in ['runtime', 'manifest']) {
    final candidate = group[tag];
    if (candidate is List &&
        candidate.isNotEmpty &&
        candidate.first is Map &&
        candidate.first['url'] != null) {
      list = candidate;
      break;
    }
  }
  list ??= group['runtime'];
  final item = list is List && list.isNotEmpty ? list.first : null;
  if (item is! Map) throw Exception('Mojang Java $major 没有可用文件');
  final url = '${item['url'] ?? ''}';
  return JavaAsset(
    link: url,
    name: url.split('/').last,
    size: (item['size'] as num?)?.toInt() ?? 0,
    version: '$major',
    vendor: JavaVendor.mojang,
  );
}

/// 查询指定发行版的 Java 下载地址。网络抖动常见，重试 3 次。
Future<JavaAsset> fetchJavaAsset(
  int major,
  JavaFlavor flavor, {
  bool Function()? cancel,
}) async {
  final image = flavor.jre ? 'jre' : 'jdk';
  late final String url;
  late final JavaAsset Function(Object?) parse;
  switch (flavor.vendor) {
    case JavaVendor.temurin:
    case JavaVendor.microsoft:
      url = 'https://api.adoptium.net/v3/assets/latest/$major/hotspot'
          '?architecture=${flavor.arch}&image_type=$image&os=windows'
          '&vendor=${flavor.vendor.id}';
      parse = (d) => parseAdoptiumAsset(d, flavor.vendor);
    case JavaVendor.zulu:
      url = 'https://api.azul.com/metadata/v1/zulu/packages/'
          '?java_version=$major&os=windows&arch=x86_64'
          '&archive_type=zip&java_package_type=$image&latest=true';
      parse = parseZuluAsset;
    case JavaVendor.mojang:
      url = 'https://launchermeta.mojang.com/v1/products/java-runtime/'
          '2ec0cc96c44e5a76b9c8b7c39df7210883d12871/all.json';
      parse = (d) => parseMojangAsset(d, major);
  }

  Object? lastError;
  for (var attempt = 1; attempt <= 3; attempt++) {
    if (cancel?.call() == true) throw Exception('已取消');
    final client = newHttpClient();
    try {
      final resp = await client
          .get(Uri.parse(url), headers: _ua)
          .timeout(const Duration(seconds: 25));
      if (resp.statusCode != 200) throw Exception('HTTP ${resp.statusCode}');
      final asset = parse(jsonDecode(utf8.decode(resp.bodyBytes)));
      if (asset.link.isEmpty) {
        throw Exception('${flavor.vendor.label} 下载地址为空');
      }
      return asset;
    } catch (e) {
      lastError = e;
      if (attempt < 3) {
        await Future<void>.delayed(Duration(seconds: attempt * 2));
      }
    } finally {
      client.close();
    }
  }
  throw Exception(
    '查询 Java $major（${flavor.vendor.label}）失败（已重试 3 次）：$lastError',
  );
}

/// 下载并解压 Java [major]，返回 java.exe 路径。
/// [flavor] 不传时沿用旧行为（Temurin JDK x64）。
Future<JavaDownloadResult> downloadJava(
  int major,
  String targetRoot, {
  List<JavaRootCandidate> fallbackRoots = const [],
  void Function(DownloadTaskProgress)? onProgress,
  bool Function()? cancel,
  /// 协作式暂停门：暂停时在分块写入前挂起，恢复或取消后继续。
  Future<void> Function()? gate,
  JavaFlavor? flavor,
}) async {
  final sep = Platform.pathSeparator;
  final f = flavor ?? const JavaFlavor();

  // 先把安装根定下来：目录建不出来就没必要白跑一次元数据请求。
  final jdkDirName = 'jdk-$major';
  final candidates = <JavaRootCandidate>[
    JavaRootCandidate(targetRoot, '应用数据目录'),
    ...fallbackRoots.where((e) => e.path.trim().isNotEmpty),
  ];
  final pick = pickWritableJavaRoot(candidates, subDir: jdkDirName);
  if (pick.chosen == null) throw JavaInstallDirException(pick.rejected);
  final root = pick.chosen!.path;

  onProgress?.call(
    DownloadTaskProgress('查询', 0, 1, '查询 ${f.vendor.label} 下载地址'),
  );
  final asset = await fetchJavaAsset(major, f, cancel: cancel);

  final dir = Directory('$root$sep$jdkDirName')
    ..createSync(recursive: true);
  final zipPath = '${dir.path}$sep${asset.name}';

  Object? lastError;
  var ok = false;
  for (final url in _mirrorCandidates(asset.link, major, asset.name, f.vendor)) {
    if (cancel?.call() == true) throw Exception('已取消');
    try {
      onProgress?.call(
        DownloadTaskProgress(
          '下载',
          0,
          asset.size,
          '下载 ${asset.name}（${Uri.parse(url).host}）',
        ),
      );
      await _downloadTo(
        url,
        zipPath,
        asset.size,
        onProgress,
        cancel,
        asset.name,
        gate: gate,
      );
      ok = true;
      break;
    } catch (e) {
      lastError = e;
      onProgress?.call(
        DownloadTaskProgress('下载', 0, asset.size, '该源失败，换下一个：$e'),
      );
    }
  }
  if (!ok) throw Exception('所有下载源都失败：$lastError');

  onProgress?.call(
    DownloadTaskProgress('解压', 0, 1, '解压 Java（约 300 MB，需要一会儿）'),
  );
  // 清理上次解压残留：重新下载同一 major 的新版本时 listSync 顺序不保证，
  // 留着旧目录可能让下面的探测选到旧版 java.exe。
  for (final e in dir.listSync()) {
    if (e is! Directory) continue;
    try {
      e.deleteSync(recursive: true);
    } catch (_) {}
  }
  await extractFileToDisk(zipPath, dir.path);
  try {
    File(zipPath).deleteSync();
  } catch (_) {}

  String? exe;
  for (final e in dir.listSync()) {
    if (e is! Directory) continue;
    final candidate = '${e.path}${sep}bin${sep}java.exe';
    if (File(candidate).existsSync()) {
      exe = candidate;
      break;
    }
  }
  exe ??= '${dir.path}${sep}bin${sep}java.exe';
  if (!File(exe).existsSync()) {
    throw Exception('解压完成但没有找到 java.exe');
  }
  onProgress?.call(DownloadTaskProgress('完成', 1, 1, 'Java $major 已就绪'));
  return JavaDownloadResult(exe, asset.version, root: root);
}

/// 依次尝试的下载源。清华镜像仅对 Adoptium 系列有效。
List<String> _mirrorCandidates(
  String official,
  int major,
  String fileName,
  JavaVendor vendor,
) {
  final out = <String>[];
  if (vendor == JavaVendor.temurin || vendor == JavaVendor.microsoft) {
    final type = fileName.toLowerCase().contains('jre') ? 'jre' : 'jdk';
    final arch = fileName.toLowerCase().contains('arm') ? 'aarch64' : 'x64';
    out.add('https://mirrors.tuna.tsinghua.edu.cn/Adoptium/$major/'
        '$type/$arch/windows/$fileName');
  }
  if (official.contains('github.com')) {
    out.add('https://gh-proxy.com/$official');
    out.add('https://ghfast.top/$official');
  }
  out.add(official);
  return out;
}

/// 流式下载单个源；失败抛异常，由调用方切换下一个源。
Future<void> _downloadTo(
  String url,
  String outPath,
  int size,
  void Function(DownloadTaskProgress)? onProgress,
  bool Function()? cancel,
  String name, {
  Future<void> Function()? gate,
}) async {
  if (gate != null) await gate();
  if (cancel?.call() == true) throw Exception('已取消');
  final client = newHttpClient();
  try {
    final req = http.Request('GET', Uri.parse(url));
    req.headers.addAll(_ua);
    final resp = await client.send(req).timeout(const Duration(seconds: 60));
    if (resp.statusCode != 200 && resp.statusCode != 206) {
      throw Exception('HTTP ${resp.statusCode}');
    }
    final total =
        (resp.contentLength != null && resp.contentLength! > 0)
            ? resp.contentLength!
            : size;
    final sink = File(outPath).openWrite();
    var done = 0;
    try {
      await for (final chunk in resp.stream.timeout(
        const Duration(seconds: 90),
        onTimeout: (s) => s.addError(Exception('下载超时')),
      )) {
        if (gate != null) await gate();
        if (cancel?.call() == true) throw Exception('已取消');
        sink.add(chunk);
        done += chunk.length;
        if (done % (256 * 1024) < chunk.length) {
          onProgress?.call(
            DownloadTaskProgress('下载', done, total, '下载 $name'),
          );
        }
      }
      await sink.flush();
    } finally {
      await sink.close();
    }
    if (total > 0 && done < total * 0.98) {
      throw Exception('下载不完整（$done/$total）');
    }
  } finally {
    client.close();
  }
}
