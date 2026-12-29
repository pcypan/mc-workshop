// ignore_for_file: invalid_use_of_protected_member
part of 'pack_share_tab.dart';

extension _PackShareInstance on _PackShareTabState {
  String _join(String a, String b) => '$a${Platform.pathSeparator}$b';

  bool _dirExists(String path) =>
      path.isNotEmpty && Directory(path).existsSync();

  String _baseName(String path) {
    final parts = path.split(RegExp(r'[\\/]')).where((e) => e.isNotEmpty);
    return parts.isEmpty ? path : parts.last;
  }

  String _sanitize(String name) {
    final v = name.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_').trim();
    return v.isEmpty ? 'instance' : v;
  }

  Future<void> _loadInstance() async {
    String dir;
    String root;
    int isolation;
    try {
      final store = LauncherStore.load(widget.cfg.dataDir);
      root = store.minecraftDir;
      isolation = store.versionIsolation;
      dir = defaultWorkDirFor(
        store.minecraftDir,
        store.selectedVersion,
        fallback: AppConfig.defaultMinecraftRoot(),
      );
    } catch (_) {
      dir = AppConfig.defaultMinecraftRoot();
      root = dir;
      isolation = 0;
    }
    var name = _baseName(dir);
    var mcVersion = '';
    var loader = '';
    var loaderVersion = '';
    InstanceInfo? matched;
    try {
      final insts = await scanInstancesInIsolate(root, isolation: isolation);
      for (final i in insts) {
        if (i.dir == dir) {
          matched = i;
          break;
        }
      }
      if (matched == null) {
        for (final i in insts) {
          if (i.id == name) {
            matched = i;
            break;
          }
        }
      }
    } catch (_) {}
    if (matched != null) {
      name = matched.id;
      mcVersion = matched.mcVersion;
      loader = matched.loader;
      loaderVersion = matched.loaderVersion;
    } else {
      final m = RegExp(r'1\.\d+(?:\.\d+)?').firstMatch(name);
      if (m != null) mcVersion = m.group(0)!;
      final lower = name.toLowerCase();
      if (lower.contains('neoforge')) {
        loader = 'NeoForge';
      } else if (lower.contains('forge')) {
        loader = 'Forge';
      } else if (lower.contains('fabric')) {
        loader = 'Fabric';
      } else if (lower.contains('quilt')) {
        loader = 'Quilt';
      }
    }
    final count = _countMods(dir, root);
    final safe = _sanitize(name);
    String baseDir;
    try {
      baseDir = _join(File(widget.cfg.dataDir).parent.path, 'exports');
    } catch (_) {
      baseDir = _join(dir, 'exports');
    }
    if (!mounted) return;
    setState(() {
      _initialized = true;
      _mcDir = dir;
      _gameRoot = root;
      _instanceName = name;
      _mcVersion = mcVersion;
      _loader = loader;
      _loaderVersion = loaderVersion;
      _modCount = count;
      _exportPath = _packMode == 'full'
          ? _join(baseDir, '$safe-完整包.zip')
          : _join(baseDir, '$safe-1.0.0.mrpack');
    });
  }

  String _resolveDir(String sub) {
    final own = _join(_mcDir, sub);
    if (_dirExists(own)) return own;
    if (_gameRoot.isNotEmpty && _gameRoot != _mcDir) {
      final shared = _join(_gameRoot, sub);
      if (_dirExists(shared)) return shared;
    }
    return own;
  }

  int _countMods(String dir, String root) {
    var count = 0;
    void countDir(String modsDir) {
      final d = Directory(modsDir);
      if (!d.existsSync()) return;
      try {
        for (final e in d.listSync(recursive: true)) {
          if (e is! File) continue;
          final rel = e.path.substring(d.path.length);
          final segs = rel
              .split(RegExp(r'[\\/]'))
              .where((s) => s.isNotEmpty)
              .toList();
          if (segs.length > 1 &&
              segs.take(segs.length - 1).any((s) => s.startsWith('.'))) {
            continue;
          }
          final lower = e.path.toLowerCase();
          if (!lower.endsWith('.jar') &&
              !lower.endsWith('.jar.disabled') &&
              !lower.endsWith('.zip')) {
            continue;
          }
          if (lower.endsWith('mods.zip')) continue;
          count++;
        }
      } catch (_) {}
    }

    countDir(_join(dir, 'mods'));
    if (count == 0 && root.isNotEmpty && root != dir) {
      countDir(_join(root, 'mods'));
    }
    return count;
  }

  String get _modsDir {
    final own = _join(_mcDir, 'mods');
    if (_dirExists(own)) return own;
    final shared = _join(_gameRoot, 'mods');
    return _dirExists(shared) ? shared : own;
  }

  void _openPath(String path) {
    if (path.isEmpty) return;
    final opener = widget.openDirectory;
    if (opener != null) {
      opener(path);
      return;
    }
    try {
      Process.start('explorer', [path]);
    } catch (_) {}
  }

  String _validDirProblem() {
    if (_mcDir.trim().isEmpty) return '请先设置有效的实例目录';
    if (!Directory(_mcDir).existsSync()) return '实例目录不存在：$_mcDir';
    if (isVersionsDirPath(_mcDir)) {
      return '「$_mcDir」是 versions 目录，不能直接作为实例目录导出。';
    }
    return '';
  }
}
