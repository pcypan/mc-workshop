/// 整合包「mod 数量」探测：下载版本文件（.mrpack / CurseForge .zip），
/// 读取包内索引（modrinth.index.json / manifest.json）的 files 数组长度。
///
/// 为什么不从搜索 API 拿：Modrinth / CurseForge 的搜索与版本 API 都不返回
/// 整合包内含的 mod 数量，只能解析包内索引。为避免重复下载，探测结果按
/// 版本 id 缓存在进程内；失败返回 null，UI 显示「—」而不打断浏览。
library;

import 'dart:convert';

import 'package:archive/archive.dart';
import 'package:http/http.dart' as http;

const String _mrIndex = 'modrinth.index.json';
const String _cfManifest = 'manifest.json';

/// 纯函数：从 zip 字节中解析 mod 数量。
/// 兼容 Modrinth mrpack（modrinth.index.json）与 CurseForge zip（manifest.json）。
/// 找不到索引或解析失败返回 null。
int? modCountFromZipBytes(List<int> bytes) {
  try {
    final archive = ZipDecoder().decodeBytes(bytes);
    for (final f in archive.files) {
      if (!f.isFile) continue;
      final name = f.name.replaceAll(r'\', '/').toLowerCase();
      if (name.endsWith(_mrIndex) || name.endsWith(_cfManifest)) {
        final content = f.content as List<int>?;
        if (content == null) continue;
        final json = jsonDecode(utf8.decode(content, allowMalformed: true));
        if (json is Map) {
          final files = json['files'];
          if (files is List) return files.length;
        }
      }
    }
  } catch (_) {}
  return null;
}

/// 整合包内容探测：包内是否**真实存在** mods 文件夹下的文件。
///
/// 关键区分：Modrinth .mrpack 的 `modrinth.index.json` 里虽写着
/// `"path": "mods/xxx.jar"`，但那只是「安装时才联网下载」的清单声明，
/// zip 里并不含这些文件；只有 mod 文件被真实打进包里（普通 zip / 懒人包 /
/// 带 mods 的整合包），这里才会返回 true。UI 据此决定下载完成后提示
/// 「先安装才能汉化」还是「直接去汉化」。
///
/// 返回 (hasModsFolder, entryCount)：
/// - hasModsFolder：zip 内存在 `mods/` 前缀且以 .jar 结尾的真实文件条目；
/// - entryCount：包内文件条目总数（用于识别「只有一份清单」的极简包）。
(bool, int) modpackContentProbe(List<int> bytes) {
  try {
    final archive = ZipDecoder().decodeBytes(bytes);
    var hasMods = false;
    var count = 0;
    for (final f in archive.files) {
      if (!f.isFile) continue;
      count++;
      final name = f.name.replaceAll(r'\', '/').toLowerCase();
      // 允许 mods/xxx.jar 与 overrides/mods/xxx.jar（CF 包把 mod 放进 overrides）。
      if ((name.startsWith('mods/') ||
              name.startsWith('overrides/mods/') ||
              name.contains('/mods/')) &&
          name.endsWith('.jar')) {
        hasMods = true;
      }
    }
    return (hasMods, count);
  } catch (_) {
    return (false, 0);
  }
}

/// 带缓存的整合包 mod 数量探测器。
class ModpackProbe {
  ModpackProbe({Future<List<int>> Function(String url)? fetcher})
      : _fetch = fetcher ?? _defaultFetch;

  final Future<List<int>> Function(String url) _fetch;
  final Map<String, int?> _cache = {};
  final Set<String> _inflight = {};

  static Future<List<int>> _defaultFetch(String url) async {
    // 延迟 import 避免 core 依赖冲突；http 已在依赖中。
    final client = http.Client();
    try {
      final resp = await client.get(Uri.parse(url));
      if (resp.statusCode != 200) {
        throw Exception('HTTP ${resp.statusCode}');
      }
      return resp.bodyBytes;
    } finally {
      client.close();
    }
  }

  /// PCL 镜像：与 mod_center 一致，把 forgecdn 换成国内镜像加速。
  static String mirrorUrl(String url) => url
      .replaceFirst('https://edge.forgecdn.net', 'https://mod.mcimirror.top')
      .replaceFirst('https://media.forgecdn.net', 'https://mod.mcimirror.top')
      .replaceFirst('https://mediafilez.forgecdn.net', 'https://mod.mcimirror.top');

  bool has(String key) => _cache.containsKey(key);
  int? cached(String key) => _cache[key];

  /// 返回缓存值；无缓存时下载并解析。[key] 用版本 id，保证同一版本只下载一次。
  Future<int?> probe(String key, String url) async {
    if (_cache.containsKey(key)) return _cache[key];
    // 并发去重：同一 key 的多次调用共享一次下载。
    if (_inflight.contains(key)) return null;
    _inflight.add(key);
    try {
      final bytes = await _fetch(mirrorUrl(url));
      final count = modCountFromZipBytes(bytes);
      _cache[key] = count;
      return count;
    } catch (_) {
      _cache[key] = null;
      return null;
    } finally {
      _inflight.remove(key);
    }
  }
}
