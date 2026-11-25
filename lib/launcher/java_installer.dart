/// Java 运行时自动下载（Adoptium Temurin）。
///
/// 国内访问 Adoptium 不算快但可用；下载完解压到
/// `<数据目录>/java/jdk-<major>`，之后 Java 探测会自动发现它。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:http/http.dart' as http;

import '../core/http_client.dart' show newHttpClient;
import 'downloader.dart' show DownloadTaskProgress;

const _ua = {'User-Agent': 'MCModLocalizer/4.0 (launcher module)'};

class JavaDownloadResult {
  final String javaExe;
  final String version;
  const JavaDownloadResult(this.javaExe, this.version);
}

/// 查询某个大版本最新的 Temurin JDK（Windows x64）。
/// 网络抖动很常见，这里重试 3 次而不是一次失败就报错。
Future<Map<String, dynamic>> _latestAsset(int major) async {
  final url = 'https://api.adoptium.net/v3/assets/latest/$major/hotspot'
      '?architecture=x64&image_type=jdk&os=windows&vendor=eclipse';
  Object? lastError;
  for (var attempt = 1; attempt <= 3; attempt++) {
    final client = newHttpClient();
    try {
      final resp = await client
          .get(Uri.parse(url), headers: _ua)
          .timeout(const Duration(seconds: 25));
      if (resp.statusCode != 200) {
        throw Exception('HTTP ${resp.statusCode}');
      }
      final arr = jsonDecode(utf8.decode(resp.bodyBytes));
      if (arr is! List || arr.isEmpty) {
        throw Exception('没有找到可用的 Java $major 安装包');
      }
      final first = arr.first;
      if (first is! Map) throw Exception('Adoptium 返回格式异常');
      return Map<String, dynamic>.from(first);
    } catch (e) {
      lastError = e;
      if (attempt < 3) {
        await Future<void>.delayed(Duration(seconds: attempt * 2));
      }
    } finally {
      client.close();
    }
  }
  throw Exception('查询 Java $major 失败（已重试 3 次）：$lastError');
}

/// 下载并解压 Java [major]，返回 java.exe 路径。
Future<JavaDownloadResult> downloadJava(
  int major,
  String targetRoot, {
  void Function(DownloadTaskProgress)? onProgress,
  bool Function()? cancel,
}) async {
  final sep = Platform.pathSeparator;
  onProgress?.call(const DownloadTaskProgress('查询', 0, 1, '查询 Adoptium 下载地址'));
  final asset = await _latestAsset(major);
  final binary = asset['binary'];
  final package = binary is Map ? binary['package'] : null;
  if (package is! Map) throw Exception('Adoptium 没有返回安装包信息');
  final pkg = Map<String, dynamic>.from(package);
  final link = '${pkg['link'] ?? ''}';
  final name = '${pkg['name'] ?? 'jdk-$major.zip'}';
  final size = (pkg['size'] as num?)?.toInt() ?? 0;
  final vRaw = asset['version'];
  final version = vRaw is Map
      ? '${vRaw['semver'] ?? vRaw['openjdk_version'] ?? vRaw['major'] ?? ''}'
      : '$vRaw';
  if (link.isEmpty) throw Exception('Adoptium 下载地址为空');

  final dir = Directory('$targetRoot${sep}jdk-$major')
    ..createSync(recursive: true);
  final zipPath = '${dir.path}$sep$name';

  // Adoptium 的 zip 托管在 GitHub Releases，国内直连基本不可用：
  // 按「清华镜像 → gh-proxy → ghfast → 原始地址」依次尝试。
  Object? lastError;
  var ok = false;
  for (final url in _mirrorCandidates(link, major, name)) {
    if (cancel?.call() == true) throw Exception('已取消');
    try {
      onProgress?.call(
        DownloadTaskProgress('下载', 0, size, '下载 $name（${Uri.parse(url).host}）'),
      );
      await _downloadTo(url, zipPath, size, onProgress, cancel, name);
      ok = true;
      break;
    } catch (e) {
      lastError = e;
      onProgress?.call(
        DownloadTaskProgress('下载', 0, size, '该源失败，换下一个：$e'),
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

  // Adoptium 的 zip 里带一层 jdk-21.x.y-z 目录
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
  return JavaDownloadResult(exe, version);
}

/// 依次尝试的下载源。清华镜像按 `<major>/jdk/x64/windows/<原文件名>` 组织。
List<String> _mirrorCandidates(String official, int major, String fileName) {
  final out = <String>[
    'https://mirrors.tuna.tsinghua.edu.cn/Adoptium/$major/jdk/x64/windows/$fileName',
  ];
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
  String name,
) async {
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
