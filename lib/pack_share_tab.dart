/// 工具 · 打包与分发（效果图 27）。
///
/// 左侧把当前实例导出为标准 mrpack 或完整包（含 libraries/versions/assets）；
/// 右侧导出好友分享包 / Modrinth 上传包，并与本地 mods 对比后应用增量。
library;

import 'dart:io';

import 'package:crypto/crypto.dart' show sha1;
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'core/app_config.dart';
import 'core/game_instance_pack.dart';
import 'core/modpack_share.dart';
import 'core/modrinth_hash_lookup.dart' show lookupModrinthVersions;
import 'core/modrinth_pack_export.dart';
import 'launcher/instance.dart'
    show
        InstanceInfo,
        defaultWorkDirFor,
        isVersionsDirPath,
        scanInstancesInIsolate;
import 'launcher/launcher_store.dart';
import 'ui/theme.dart';

class PackShareTab extends StatefulWidget {
  const PackShareTab({
    super.key,
    required this.cfg,
    required this.onLog,
    required this.onWarn,
    this.openDirectory,
  });

  final AppConfig cfg;
  final void Function(String) onLog;
  final void Function(String) onWarn;
  final void Function(String path)? openDirectory;

  @override
  State<PackShareTab> createState() => _PackShareTabState();
}

class _PackShareTabState extends State<PackShareTab> {
  String _mcDir = '';
  String _gameRoot = '';
  String _instanceName = '';
  String _mcVersion = '';
  String _loader = '';
  String _loaderVersion = '';
  int _modCount = 0;

  bool _initialized = false;

  /// 打包用途：standard = 标准 mrpack；full = 完整包。
  String _packMode = 'standard';
  bool _includeConfig = true;
  bool _includeResourcepacks = false;
  bool _includeShaderpacks = false;
  bool _includeSaves = false;
  String _exportPath = '';

  bool _busy = false;
  String _status = '';
  double? _progress;
  String _lastExportPath = '';
  bool _lastOk = true;

  // 分享 / 增量更新状态。
  ShareManifest? _incomingManifest;
  String? _incomingZipPath;
  ShareDiff? _shareDiff;
  bool _sharingBusy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _loadInstance());
  }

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

  void _switchMode(String mode) {
    if (_packMode == mode || _busy) return;
    setState(() {
      _packMode = mode;
      if (_exportPath.isNotEmpty) {
        final dir = File(_exportPath).parent.path;
        final safe = _sanitize(_instanceName);
        _exportPath = mode == 'full'
            ? _join(dir, '$safe-完整包.zip')
            : _join(dir, '$safe-1.0.0.mrpack');
      }
    });
  }

  Future<void> _pickExportPath() async {
    final isFull = _packMode == 'full';
    final out = await FilePicker.platform.saveFile(
      dialogTitle: isFull ? '保存完整包（解压即玩）' : '保存整合包',
      fileName: _baseName(_exportPath).isEmpty
          ? '${_sanitize(_instanceName)}${isFull ? '-完整包.zip' : '.mrpack'}'
          : _baseName(_exportPath),
      type: FileType.custom,
      allowedExtensions: isFull ? const ['zip'] : const ['mrpack', 'zip'],
    );
    if (out == null || out.isEmpty) return;
    setState(() => _exportPath = out);
  }

  Future<void> _exportPack({bool? full}) async {
    final isFull = full ?? _packMode == 'full';
    final problem = _validDirProblem();
    if (problem.isNotEmpty) {
      widget.onWarn(problem);
      return;
    }
    final out = _exportPath.trim().isEmpty
        ? _join(
            _join(File(widget.cfg.dataDir).parent.path, 'exports'),
            '${_sanitize(_instanceName)}${isFull ? '-完整包.zip' : '-1.0.0.mrpack'}',
          )
        : _exportPath.trim();
    setState(() {
      _busy = true;
      _status = '正在准备打包…';
      _progress = 0;
      _lastExportPath = '';
    });
    InstancePackResult res;
    if (isFull) {
      res = await exportFullInstancePack(
        instanceRoot: _mcDir,
        outputPath: out,
        name: _instanceName,
        includeSaves: _includeSaves,
        readmeText:
            'MC 汉化启动器 · 完整整合包（解压即玩）\n'
            '================================\n'
            '实例：$_instanceName\n'
            'Minecraft $_mcVersion · $_loader\n\n'
            '使用方法：\n'
            '1. 把整个压缩包解压到任意目录（路径建议不含特殊符号）。\n'
            '2. 用 PCL / HMCL / MC 汉化启动器，把「游戏目录」指向解压出来的文件夹。\n'
            '3. 直接启动即可，Mod 与配置都已就位。\n\n'
            '说明：已自动排除日志、崩溃报告、截图、账号凭据与启动器私有配置。\n'
            '${_includeSaves ? '已包含存档（saves）。' : '未包含存档（saves）。'}',
        progressCb: (done, total, phase) {
          if (!mounted) return;
          setState(() {
            _status = '$phase（$done / $total）';
            _progress = total <= 0 ? null : done / total;
          });
        },
      );
    } else {
      final extraDirs = <String, String>{};
      for (final sub in kInstancePackAutoDirs) {
        final p = _resolveDir(sub);
        if (_dirExists(p)) extraDirs[sub] = p;
      }
      res = await exportGameInstancePack(
        modsDir: _resolveDir('mods'),
        outputPath: out,
        name: _instanceName,
        packVersion: '1.0.0',
        mcVersion: _mcVersion,
        loader: _loader,
        loaderVersion: _loaderVersion,
        configDir: _resolveDir('config'),
        resourcePacksDir: _resolveDir('resourcepacks'),
        shaderPacksDir: _resolveDir('shaderpacks'),
        savesDir: _resolveDir('saves'),
        extraDirs: extraDirs,
        options: InstancePackOptions(
          includeConfig: _includeConfig,
          includeResourcePacks: _includeResourcepacks,
          includeShaderPacks: _includeShaderpacks,
          includeSaves: _includeSaves,
        ),
        progressCb: (done, total, phase) {
          if (!mounted) return;
          setState(() {
            _status = '$phase（$done / $total）';
            _progress = total <= 0 ? null : done / total;
          });
        },
      );
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _progress = null;
      _lastOk = res.ok;
      _lastExportPath = res.ok ? res.path : '';
      _status = res.ok
          ? '已导出：${_baseName(res.path)} · ${res.message}'
          : res.message;
    });
    if (res.ok) {
      widget.onLog('整合包已导出：${res.path}（${res.message}）');
    } else {
      widget.onWarn(res.message);
    }
  }

  Future<void> _exportShare() async {
    final problem = _validDirProblem();
    if (problem.isNotEmpty) {
      widget.onWarn(problem);
      return;
    }
    final out = await FilePicker.platform.saveFile(
      dialogTitle: '导出整合包分享文件',
      fileName: 'shared_modpack.mrpack',
      type: FileType.custom,
      allowedExtensions: const ['mrpack', 'zip'],
    );
    if (out == null || out.isEmpty) return;
    setState(() => _sharingBusy = true);
    final res = exportModpack(
      ModpackExportConfig(
        sourceInstanceDir: _mcDir,
        outputPath: out,
        name: _instanceName.isEmpty ? '共享整合包' : _instanceName,
        packVersion: '1.0.0',
        mcVersion: _mcVersion,
        loader: _loader,
        mode: ModpackExportMode.share,
        includeConfig: _includeConfig,
      ),
    );
    if (!mounted) return;
    setState(() {
      _sharingBusy = false;
      _lastOk = res.ok;
      _status = res.ok
          ? '已导出分享包：${_baseName(res.path)} · ${res.message}'
          : res.message;
      if (res.ok) _lastExportPath = res.path;
    });
    if (res.ok) {
      widget.onLog(res.message);
    } else {
      widget.onWarn(res.message);
    }
  }

  Future<void> _exportUpload() async {
    final problem = _validDirProblem();
    if (problem.isNotEmpty) {
      widget.onWarn(problem);
      return;
    }
    final out = await FilePicker.platform.saveFile(
      dialogTitle: '导出 Modrinth 上传包',
      fileName: 'upload_modpack.mrpack',
      type: FileType.custom,
      allowedExtensions: const ['mrpack'],
    );
    if (out == null || out.isEmpty) return;
    setState(() {
      _sharingBusy = true;
      _status = '正在反查 Modrinth 托管信息…';
      _lastOk = true;
    });
    final localSha1 = <String, String>{};
    final modsDir = _modsDir;
    if (_dirExists(modsDir)) {
      for (final e in Directory(modsDir).listSync(recursive: true)) {
        if (e is! File) continue;
        final lower = e.path.toLowerCase();
        if (!lower.endsWith('.jar') && !lower.endsWith('.jar.disabled')) {
          continue;
        }
        final rel = e.path
            .substring(modsDir.length)
            .replaceAll('\\', '/')
            .replaceAll(RegExp(r'^/'), '');
        try {
          localSha1[rel] = sha1.convert(e.readAsBytesSync()).toString();
        } catch (_) {}
      }
    }
    final identities = await lookupModrinthVersions(
      localSha1.values,
      fetchTitles: false,
    );
    final hosted = buildHostedMap(localSha1: localSha1, identities: identities);
    final res = exportModpack(
      ModpackExportConfig(
        sourceInstanceDir: _mcDir,
        outputPath: out,
        name: _instanceName.isEmpty ? '整合包' : _instanceName,
        packVersion: '1.0.0',
        mcVersion: _mcVersion,
        loader: _loader,
        mode: ModpackExportMode.modrinth,
        includeConfig: _includeConfig,
        hosted: hosted,
        description: '由 MC 汉化启动器导出的 Modrinth 整合包',
      ),
    );
    if (!mounted) return;
    setState(() {
      _sharingBusy = false;
      _lastOk = res.ok;
      _status = res.ok
          ? '已导出上传包：${_baseName(res.path)} · ${res.message}'
          : res.message;
      if (res.ok) _lastExportPath = res.path;
    });
    if (res.ok) {
      widget.onLog(res.message);
    } else {
      widget.onWarn(res.message);
    }
  }

  Future<void> _compareShare() async {
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: '选择要对比的整合包分享文件',
      type: FileType.custom,
      allowedExtensions: const ['mrpack', 'zip'],
    );
    final path = result?.files.single.path;
    if (path == null || path.isEmpty) return;
    final manifest = readShareManifest(path);
    if (manifest == null) {
      widget.onWarn('这个文件不是「MC 汉化启动器」导出的分享包，无法增量对比');
      return;
    }
    final modsDir = _modsDir;
    final local = buildShareManifest(
      modsDir,
      name: _instanceName,
      mcVersion: _mcVersion,
      loader: _loader,
    );
    final diff = diffManifests(local, manifest);
    if (!mounted) return;
    setState(() {
      _incomingZipPath = path;
      _incomingManifest = manifest;
      _shareDiff = diff;
    });
    widget.onLog(
      '对比完成：${manifest.files.length} 个远端 mod，'
      '本地 ${local.files.length} 个，差异 ${diff.totalChanges} 项',
    );
  }

  Future<void> _applyIncrement() async {
    final zip = _incomingZipPath;
    final diff = _shareDiff;
    if (zip == null || diff == null || diff.isEmpty) return;
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('应用增量更新'),
        content: Text(
          '将安装 ${diff.added.length} 个新增、${diff.changed.length} 个更新的 mod。\n'
          '本地独有的 ${diff.removed.length} 个 mod 不会被删除（避免误删）。\n\n'
          '确定继续吗？',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('应用'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    setState(() => _sharingBusy = true);
    final modsDir = _modsDir;
    final res = applyShareIncrement(
      zip,
      modsDir,
      diff,
      includeConfig: _includeConfig,
    );
    if (!mounted) return;
    if (res.ok) {
      final local = buildShareManifest(
        modsDir,
        name: _instanceName,
        mcVersion: _mcVersion,
        loader: _loader,
      );
      final incoming = _incomingManifest;
      setState(() {
        _sharingBusy = false;
        _lastOk = true;
        _status = res.message;
        _shareDiff = incoming == null ? null : diffManifests(local, incoming);
        _modCount = _countMods(_mcDir, _gameRoot);
      });
      widget.onLog(res.message);
    } else {
      setState(() {
        _sharingBusy = false;
        _lastOk = false;
        _status = res.message;
      });
      widget.onWarn(res.message);
    }
  }

  void _resetCompare() {
    setState(() {
      _incomingManifest = null;
      _incomingZipPath = null;
      _shareDiff = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final busy = _busy || _sharingBusy;
    final header = Padding(
      padding: const EdgeInsets.fromLTRB(24, 14, 24, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '工具',
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w800,
              color: c.text,
              height: 1.15,
            ),
          ),
          const SizedBox(height: 5),
          Text(
            '从一个实例导出标准整合包、可直接运行的完整包、分享包或 Modrinth 上传包。',
            style: TextStyle(fontSize: 12.5, color: c.muted),
          ),
        ],
      ),
    );
    return LayoutBuilder(
      builder: (context, cons) {
        final wide = cons.maxWidth >= 980;
        if (wide) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              header,
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(24, 14, 24, 20),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(flex: 11, child: _packCard(c, busy)),
                      const SizedBox(width: 14),
                      Expanded(
                        flex: 9,
                        child: _shareCard(c, busy, shrink: false),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        }
        return SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              header,
              Padding(
                padding: const EdgeInsets.fromLTRB(24, 14, 24, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _packCard(c, busy),
                    const SizedBox(height: 14),
                    _shareCard(c, busy, shrink: true),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _packCard(McColors c, bool busy) {
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 16),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line2),
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              '打包当前实例',
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w700,
                color: c.text,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              _initialized
                  ? '来源实例: ${_instanceName.isEmpty ? '未选择' : _instanceName} · $_modCount 个 Mod · 不修改原始实例文件'
                  : '正在读取当前实例…',
              style: TextStyle(fontSize: 11, color: c.muted),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            const SizedBox(height: 14),
            Text(
              '选择打包用途',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                color: c.text2,
              ),
            ),
            const SizedBox(height: 8),
            _modeOption(
              c,
              selected: _packMode == 'standard',
              title: '标准 mrpack',
              desc: '只含 Mod、配置和可选目录；游戏本体由安装器下载，体积小，适合分享。',
              onTap: () => _switchMode('standard'),
            ),
            const SizedBox(height: 8),
            _modeOption(
              c,
              selected: _packMode == 'full',
              title: '完整包',
              desc: '包含 libraries、versions、assets 与必需运行文件，解压或导入即可运行。',
              onTap: () => _switchMode('full'),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                Text(
                  '可选内容',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: c.text2,
                  ),
                ),
                const Spacer(),
                Text(
                  '必需目录会自动包含',
                  style: TextStyle(fontSize: 10.5, color: c.muted),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: _checkOption(
                    c,
                    label: 'config 配置',
                    value: _includeConfig,
                    onChanged: busy
                        ? null
                        : (v) => setState(() => _includeConfig = v),
                  ),
                ),
                Expanded(
                  child: _checkOption(
                    c,
                    label: 'resourcepacks',
                    value: _includeResourcepacks,
                    onChanged: busy
                        ? null
                        : (v) => setState(() => _includeResourcepacks = v),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 4),
            Row(
              children: [
                Expanded(
                  child: _checkOption(
                    c,
                    label: 'shaderpacks',
                    value: _includeShaderpacks,
                    onChanged: busy
                        ? null
                        : (v) => setState(() => _includeShaderpacks = v),
                  ),
                ),
                Expanded(
                  child: _checkOption(
                    c,
                    label: 'saves 存档',
                    value: _includeSaves,
                    onChanged: busy
                        ? null
                        : (v) => setState(() => _includeSaves = v),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Container(
              padding: const EdgeInsets.fromLTRB(12, 7, 8, 7),
              decoration: BoxDecoration(
                color: c.page.withValues(alpha: 0.55),
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: c.line2.withValues(alpha: 0.7)),
              ),
              child: Row(
                children: [
                  Text('保存到', style: TextStyle(fontSize: 10.5, color: c.muted)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      _exportPath.isEmpty ? '尚未设置保存位置' : _exportPath,
                      style: TextStyle(
                        fontSize: 11,
                        color: c.text2,
                        fontFamily: 'Consolas',
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(width: 8),
                  TextButton(
                    onPressed: busy ? null : _pickExportPath,
                    style: TextButton.styleFrom(
                      minimumSize: Size.zero,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 8,
                        vertical: 4,
                      ),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: const Text('更改', style: TextStyle(fontSize: 11)),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                _actionButton(
                  c,
                  icon: Icons.inventory_2_outlined,
                  label: '导出标准 mrpack',
                  primary: true,
                  onTap: busy ? null : () => _exportPack(full: false),
                ),
                const SizedBox(width: 10),
                _actionButton(
                  c,
                  icon: Icons.archive_outlined,
                  label: '导出完整包',
                  onTap: busy ? null : () => _exportPack(full: true),
                ),
              ],
            ),
            if (_busy) ...[
              const SizedBox(height: 14),
              Row(
                children: [
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: _progress,
                        minHeight: 5,
                        backgroundColor: c.line2,
                        color: c.grass,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    _status,
                    style: TextStyle(fontSize: 10.5, color: c.muted),
                  ),
                ],
              ),
            ] else if (_status.isNotEmpty && _lastExportPath.isNotEmpty) ...[
              const SizedBox(height: 12),
              _resultBar(c),
            ],
          ],
        ),
      ),
    );
  }

  Widget _resultBar(McColors c) {
    final col = _lastOk ? c.grass : c.red;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: col.withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: col.withValues(alpha: 0.28)),
      ),
      child: Row(
        children: [
          Icon(
            _lastOk ? Icons.check_circle_outline : Icons.error_outline,
            size: 15,
            color: col,
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Text(
              _status,
              style: TextStyle(fontSize: 11, color: col),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          TextButton(
            onPressed: () => _openPath(File(_lastExportPath).parent.path),
            style: TextButton.styleFrom(
              minimumSize: Size.zero,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: const Text('打开目录', style: TextStyle(fontSize: 11)),
          ),
        ],
      ),
    );
  }

  Widget _modeOption(
    McColors c, {
    required bool selected,
    required String title,
    required String desc,
    required VoidCallback onTap,
  }) {
    return Material(
      color: selected ? c.grass.withValues(alpha: 0.06) : c.card,
      borderRadius: BorderRadius.circular(9),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(9),
        child: Container(
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 11),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(9),
            border: Border.all(
              color: selected ? c.grass : c.line2,
              width: selected ? 1.3 : 1,
            ),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 15,
                height: 15,
                margin: const EdgeInsets.only(top: 1),
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  border: Border.all(
                    color: selected ? c.grass : c.muted,
                    width: 1.5,
                  ),
                ),
                child: selected
                    ? Center(
                        child: Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: c.grass,
                            shape: BoxShape.circle,
                          ),
                        ),
                      )
                    : null,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                        color: selected ? c.grass : c.text,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Text(
                      desc,
                      style: TextStyle(
                        fontSize: 10.5,
                        color: c.muted,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _checkOption(
    McColors c, {
    required String label,
    required bool value,
    required ValueChanged<bool>? onChanged,
  }) {
    return InkWell(
      onTap: onChanged == null ? null : () => onChanged(!value),
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            Container(
              width: 15,
              height: 15,
              decoration: BoxDecoration(
                color: value ? c.grass : Colors.transparent,
                borderRadius: BorderRadius.circular(3),
                border: Border.all(
                  color: value ? c.grass : c.muted.withValues(alpha: 0.6),
                ),
              ),
              child: value
                  ? Icon(Icons.check, size: 11, color: Colors.white)
                  : null,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                label,
                style: TextStyle(fontSize: 11.5, color: c.text2),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _actionButton(
    McColors c, {
    required IconData icon,
    required String label,
    VoidCallback? onTap,
    bool primary = false,
    bool small = false,
  }) {
    final fg = onTap == null
        ? c.muted
        : primary
        ? c.grass
        : c.text2;
    final bg = primary ? c.grass.withValues(alpha: 0.11) : Colors.transparent;
    final borderColor = primary ? c.grass.withValues(alpha: 0.25) : c.line2;
    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(8),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(8),
        child: Container(
          height: small ? 30 : 36,
          padding: EdgeInsets.symmetric(horizontal: small ? 10 : 13),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(8),
            border: Border.all(color: borderColor),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: small ? 14 : 15, color: fg),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  fontSize: small ? 11 : 11.5,
                  fontWeight: FontWeight.w700,
                  color: fg,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _shareCard(McColors c, bool busy, {required bool shrink}) {
    final diff = _shareDiff;
    final incoming = _incomingManifest;
    final zipPath = _incomingZipPath;
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: c.line2),
      ),
      child: shrink
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                _shareBody(c, busy, diff, incoming, zipPath),
                const SizedBox(height: 10),
                _shareFooter(c),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    child: _shareBody(c, busy, diff, incoming, zipPath),
                  ),
                ),
                const SizedBox(height: 10),
                _shareFooter(c),
              ],
            ),
    );
  }

  Widget _shareFooter(McColors c) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          decoration: BoxDecoration(
            color: c.grass.withValues(alpha: 0.07),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.info_outline, size: 15, color: c.grass),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  '增量应用只调整 Mods 清单；是否包含 config 由上方对比选项决定。',
                  style: TextStyle(
                    fontSize: 10.5,
                    color: c.text2,
                    height: 1.45,
                  ),
                ),
              ),
            ],
          ),
        ),
        if (_status.isNotEmpty &&
            !_busy &&
            !_sharingBusy &&
            _lastExportPath.isEmpty &&
            !_lastOk)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              _status,
              style: TextStyle(fontSize: 10.5, color: c.red),
            ),
          ),
      ],
    );
  }

  Widget _shareBody(
    McColors c,
    bool busy,
    ShareDiff? diff,
    ShareManifest? incoming,
    String? zipPath,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          '分享与增量更新',
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w700,
            color: c.text,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          '分享包可导出私有清单，接收方只加入新增和变更项，本地独有 Mod 不会被删除。',
          style: TextStyle(fontSize: 11, color: c.muted, height: 1.4),
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _actionButton(
              c,
              icon: Icons.ios_share,
              label: '导出分享包',
              primary: true,
              small: true,
              onTap: busy ? null : _exportShare,
            ),
            _actionButton(
              c,
              icon: Icons.upload_file,
              label: '导出 Modrinth 上传包',
              primary: true,
              small: true,
              onTap: busy ? null : _exportUpload,
            ),
            _actionButton(
              c,
              icon: Icons.compare_arrows,
              label: '对比分享包',
              small: true,
              onTap: busy ? null : _compareShare,
            ),
          ],
        ),
        const SizedBox(height: 14),
        Divider(height: 1, color: c.line2),
        const SizedBox(height: 12),
        if (incoming == null || diff == null || zipPath == null)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 18),
            decoration: BoxDecoration(
              color: c.page.withValues(alpha: 0.4),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: c.line2.withValues(alpha: 0.7)),
            ),
            child: Column(
              children: [
                Icon(
                  Icons.compare_arrows,
                  size: 26,
                  color: c.muted.withValues(alpha: 0.7),
                ),
                const SizedBox(height: 6),
                Text(
                  '还没有选择分享包',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: c.text2,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '点「对比分享包」选择对方发来的 .mrpack / zip，\n这里会列出新增、更新与本地独有 Mod。',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 10.5,
                    color: c.muted,
                    height: 1.45,
                  ),
                ),
              ],
            ),
          )
        else ...[
          Row(
            children: [
              Expanded(
                child: RichText(
                  text: TextSpan(
                    style: TextStyle(
                      fontSize: 12.5,
                      color: c.text,
                      fontWeight: FontWeight.w700,
                    ),
                    children: [
                      const TextSpan(text: '已选择: '),
                      TextSpan(
                        text: _baseName(zipPath),
                        style: TextStyle(color: c.grass),
                      ),
                    ],
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '仅对比，尚未应用',
                style: TextStyle(fontSize: 10.5, color: c.muted),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
            decoration: BoxDecoration(
              color: c.page.withValues(alpha: 0.4),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: c.line2.withValues(alpha: 0.7)),
            ),
            child: Column(
              children: [
                _diffRow(c, '新增 Mod', '${diff.added.length} 个', color: c.grass),
                _diffRow(c, '有更新', '${diff.changed.length} 个', color: c.grass),
                _diffRow(
                  c,
                  '本地独有（不会删除）',
                  '${diff.removed.length} 个',
                  color: c.text2,
                ),
                _diffRow(
                  c,
                  '无变化',
                  '${diff.unchanged.length} 个',
                  color: c.text2,
                  last: true,
                ),
              ],
            ),
          ),
          const SizedBox(height: 10),
          _sampleRow(
            c,
            '新增示例',
            diff.added.isEmpty
                ? '无'
                : '${diff.added.take(3).map((f) => f.path.split('/').last).join(' · ')}'
                      '${diff.added.length > 3 ? ' · +${diff.added.length - 3}' : ''}',
          ),
          const SizedBox(height: 7),
          Divider(height: 1, color: c.line2),
          const SizedBox(height: 7),
          _sampleRow(
            c,
            '更新示例',
            diff.changed.isEmpty
                ? '无'
                : '${diff.changed.take(3).map((f) => f.path.split('/').last).join(' · ')}'
                      '${diff.changed.length > 3 ? ' · +${diff.changed.length - 3}' : ''}',
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              _actionButton(
                c,
                icon: Icons.download_done_outlined,
                label: '只应用新增和更新',
                primary: true,
                onTap: (busy || diff.isEmpty) ? null : _applyIncrement,
              ),
              const SizedBox(width: 10),
              TextButton(
                onPressed: busy ? null : _resetCompare,
                style: TextButton.styleFrom(
                  minimumSize: Size.zero,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 6,
                  ),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                child: const Text('重新选择分享包', style: TextStyle(fontSize: 11)),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _diffRow(
    McColors c,
    String label,
    String value, {
    Color? color,
    bool last = false,
  }) {
    return Padding(
      padding: EdgeInsets.only(bottom: last ? 0 : 8),
      child: Row(
        children: [
          Text(label, style: TextStyle(fontSize: 11.5, color: c.text2)),
          const Spacer(),
          Text(
            value,
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w700,
              color: color ?? c.text2,
            ),
          ),
        ],
      ),
    );
  }

  Widget _sampleRow(McColors c, String label, String value) {
    return Row(
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: FontWeight.w600,
            color: c.text2,
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Text(
            value,
            textAlign: TextAlign.right,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 10.5, color: c.muted),
          ),
        ),
      ],
    );
  }
}
