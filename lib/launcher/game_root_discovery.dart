import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

/// 本机游戏根自动发现。
///
/// 安装整合包时，如果目标目录与配置里的 `.minecraft` 都没有同版本实例，
/// 安装器会重新下载整套原版资源（约 400–600 MB）。但玩家机器上往往还留着
/// PCL / HMCL / 其它启动器用的 `.minecraft`，里面的 `libraries/` 与
/// `assets/` 完全可以复用，只需要补客户端 jar 和加载器。
///
/// 这里扫描固定盘根下两层的 `.minecraft`（必须含 `versions/`），结果缓存在
/// `dataDir/discovered_game_roots.json`，[cacheTtl] 内直接读缓存，不重复扫盘。
class GameRootDiscovery {
  static const cacheFileName = 'discovered_game_roots.json';
  static const cacheTtl = Duration(hours: 12);

  /// 每层目录最多遍历的条目数，防止在超大目录上卡住。
  static const maxEntriesPerRoot = 2000;

  /// 从 `assetIndexCheckedAt` 的键（`<root>|<versionId>`）还原历史游戏根。
  ///
  /// 这些是玩家用本启动器真的打开过的 `.minecraft`，即使后来没加进游戏库，
  /// 里面的原版资源也还在，安装时应当优先复用。
  static List<String> rootsFromHistory(Iterable<String> keys) {
    final out = <String>{};
    for (final k in keys) {
      final i = k.indexOf('|');
      if (i <= 0) continue;
      final root = k.substring(0, i).trim();
      if (root.isEmpty) continue;
      if (!root.toLowerCase().endsWith('.minecraft')) continue;
      out.add(root);
    }
    return out.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
  }

  /// 返回本机可用的游戏根（绝对路径，正斜杠或反斜杠原样保留）。
  ///
  /// [force] 为 true 时忽略缓存重新扫盘。
  static Future<List<String>> discover({
    required String dataDir,
    bool force = false,
  }) async {
    final sep = Platform.pathSeparator;
    final cacheFile = File('$dataDir$sep$cacheFileName');
    if (!force) {
      final cached = _readCache(cacheFile);
      if (cached != null) return cached;
    }
    List<String> roots;
    try {
      roots = await Isolate.run(_scanAllDrives);
    } catch (_) {
      // 扫描失败（权限 / 隔离环境）不影响安装流程。
      roots = const <String>[];
    }
    try {
      cacheFile.parent.createSync(recursive: true);
      cacheFile.writeAsStringSync(
        jsonEncode({
          'at': DateTime.now().millisecondsSinceEpoch,
          'roots': roots,
        }),
      );
    } catch (_) {
      // 缓存写不进去只影响下次启动速度。
    }
    return roots;
  }

  static List<String>? _readCache(File cacheFile) {
    if (!cacheFile.existsSync()) return null;
    try {
      final j = jsonDecode(cacheFile.readAsStringSync());
      if (j is! Map) return null;
      final at = (j['at'] as num?)?.toInt() ?? 0;
      final age = DateTime.now().millisecondsSinceEpoch - at;
      if (age < 0 || age > cacheTtl.inMilliseconds) return null;
      final raw = j['roots'];
      if (raw is! List) return null;
      final roots = raw.whereType<String>().toList();
      // 缓存里的目录被删掉后要剔除，否则安装时白等一次复制失败。
      final alive = roots.where((p) => Directory(p).existsSync()).toList();
      if (alive.length != roots.length) return null;
      return alive;
    } catch (_) {
      return null;
    }
  }

  /// 扫盘：`<盘>:\`、`<盘>:\*\.minecraft` 与 `<盘>:\*\*\.minecraft`。
  static List<String> _scanAllDrives() {
    final found = <String>{};
    for (final letter in const ['C', 'D', 'E', 'F', 'G', 'H']) {
      final rootPath = '$letter:\\';
      final root = Directory(rootPath);
      if (!root.existsSync()) continue;
      _probe(rootPath, found, depth: 0);
    }
    final list = found.toList()..sort();
    return list;
  }

  static const _skipNames = <String>{
    r'$recycle.bin',
    'system volume information',
    'windows',
    'program files',
    'program files (x86)',
    'programdata',
    'recovery',
    'perflogs',
    'msocache',
    'config.msi',
    'appdata',
    'node_modules',
  };

  static void _probe(String dirPath, Set<String> found, {required int depth}) {
    if (depth > 2) return;
    final dir = Directory(dirPath);
    List<FileSystemEntity> entries;
    try {
      entries = dir.listSync(followLinks: false);
    } catch (_) {
      return;
    }
    var seen = 0;
    for (final e in entries) {
      if (e is! Directory) continue;
      if (seen++ > maxEntriesPerRoot) return;
      final name = e.path.split(RegExp(r'[\\/]')).last;
      final lower = name.toLowerCase();
      if (_skipNames.contains(lower)) continue;
      if (lower == '.minecraft') {
        if (_looksLikeGameRoot(e.path)) found.add(e.path);
        continue;
      }
      // 跳过隐藏目录与系统点目录，避免扫到 .git / .cache 之类。
      if (name.startsWith('.') && lower != '.minecraft') continue;
      _probe(e.path, found, depth: depth + 1);
    }
  }

  /// 有 `versions/` 才可能是游戏根；再要求 `libraries/` 或 `assets/` 之一，
  /// 过滤掉只有空壳版本目录的残留。
  static bool _looksLikeGameRoot(String path) {
    final sep = Platform.pathSeparator;
    if (!Directory('$path${sep}versions').existsSync()) return false;
    return Directory('$path${sep}libraries').existsSync() ||
        Directory('$path${sep}assets').existsSync();
  }
}
