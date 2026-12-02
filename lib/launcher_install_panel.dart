/// split file
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:file_picker/file_picker.dart';

import 'core/app_config.dart';
import 'launcher/downloader.dart';
import 'launcher/download_manager.dart' show DownloadManager;
import 'launcher/download_registry.dart' show DownloadItemStatus;
import 'ui/download_session_cards.dart' show DownloadSessionCards;
import 'launcher/instance.dart';
import 'launcher/java_installer.dart' show downloadJava;
import 'launcher/java_runtime.dart';
import 'launcher/launcher_store.dart';
import 'core/modpack_resources.dart' show CfLinkCache;
import 'launcher/mod_center.dart' show ModpackMissingFile;
import 'launcher/selfcontained_modpack.dart';
import 'ui/launcher_common.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

class InstallPanel extends StatefulWidget {
  final McColors c;
  final LauncherStore store;
  final String dataDir;
  final AppConfig cfg;
  final InstanceInfo? instance;
  final List<JavaInfo> javas;
  final void Function(String) onLog;
  final void Function(String) onWarn;
  final VoidCallback onInstalled;
  final VoidCallback onJavaInstalled;

  /// 加载器安装成功后回调新版本 id；宿主应立即切到该版本，
  /// 否则当前实例仍是原版，启动时反复提示「需要下载加载器」。
  final ValueChanged<String>? onLoaderInstalled;

  /// 整合包安装成功后回调 (安装目录, 包名)，用于登记进版本管理。
  final void Function(String dir, String name)? onModpackInstalled;

  /// 从「整合包汉化 → 去游戏中心安装」带入的重打包产物；
  /// 有值时安装页顶部出现「汉化整合包待安装」卡片。
  final String? pendingModpackPath;

  const InstallPanel({
    super.key,
    required this.c,
    required this.store,
    required this.dataDir,
    required this.cfg,
    required this.instance,
    required this.javas,
    required this.onLog,
    required this.onWarn,
    required this.onInstalled,
    required this.onJavaInstalled,
    this.onLoaderInstalled,
    this.onModpackInstalled,
    this.pendingModpackPath,
  });

  @override
  State<InstallPanel> createState() => _InstallPanelState();
}

class _InstallPanelState extends State<InstallPanel> {
  final _mcVersionCtl = TextEditingController(text: '1.21.1');
  final _loaderVersionCtl = TextEditingController();
  List<RemoteVersion> _versions = [];
  bool _loadingList = false;
  bool _busy = false;
  String _stage = '';
  double _ratio = 0;
  String _message = '';
  String _tail = '';
  bool _cancel = false;

  // 从整合包汉化页带入的安装任务状态（与原版/加载器安装互相独立）。
  bool _modpackBusy = false;
  bool _modpackCancel = false;
  String _modpackMsg = '';
  /// 上次安装缺失的文件清单：安装完明确列出缺了什么，并提供重试入口。
  List<ModpackMissingFile> _lastMissing = const [];
  String _lastPackPath = '';

  /// 当前选中的整合包：本地选择或从「整合包汉化」带入。
  /// 选中后先停在确认卡片，点「安装整合包」才开始装；可点「清除」回到未选择状态。
  String _selectedModpackPath = '';

  /// 用户勾选：连 optional / required=false 的 Mod 一起装（PCL 默认不装）。
  bool _includeOptionalMods = false;

  /// 仅补下完成的中间态：记下包路径与目标目录，重启应用后仍可「继续安装」。
  Map<String, dynamic>? _fetchPending;

  String get _fetchPendingPath =>
      '${widget.dataDir}${Platform.pathSeparator}modpack_fetch_pending.json';

  void _loadFetchPending() {
    try {
      final f = File(_fetchPendingPath);
      if (!f.existsSync()) return;
      final d = jsonDecode(f.readAsStringSync());
      if (d is Map<String, dynamic> &&
          d['packPath'] is String &&
          d['targetDir'] is String) {
        _fetchPending = d;
      }
    } catch (_) {}
  }

  void _saveFetchPending(String packPath, String targetDir, String name) {
    _fetchPending = {
      'packPath': packPath,
      'targetDir': targetDir,
      'name': name,
      'at': DateTime.now().toIso8601String(),
    };
    try {
      File(_fetchPendingPath).writeAsStringSync(jsonEncode(_fetchPending));
    } catch (_) {}
  }

  void _clearFetchPending() {
    _fetchPending = null;
    try {
      final f = File(_fetchPendingPath);
      if (f.existsSync()) f.deleteSync();
    } catch (_) {}
  }

  /// 整合包安装目录（面板内自选，空 = 用设置页/默认安装路径）。
  String _modpackInstallDir = '';

  @override
  void initState() {
    super.initState();
    _modpackInstallDir = widget.cfg.modpackInstallDir;
    _selectedModpackPath = widget.pendingModpackPath ?? '';
    _loadFetchPending();
  }

  @override
  void didUpdateWidget(covariant InstallPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.pendingModpackPath != oldWidget.pendingModpackPath &&
        (widget.pendingModpackPath ?? '').isNotEmpty) {
      setState(() => _selectedModpackPath = widget.pendingModpackPath!);
    }
  }

  /// 整合包安装目录：面板自选 > 设置页/默认安装路径 > 游戏目录兜底。
  String get _effectiveModpackInstallDir {
    final custom = _modpackInstallDir.trim();
    if (custom.isNotEmpty) return custom;
    final root = widget.cfg.modpackInstallRoot();
    return root.isNotEmpty ? root : widget.store.minecraftDir;
  }

  Future<void> _pickModpackInstallDir() async {
    try {
      final dir = await FilePicker.platform.getDirectoryPath(
        dialogTitle: '选择整合包安装目录',
      );
      if (dir == null || !mounted) return;
      setState(() => _modpackInstallDir = dir);
      // 与新选路径立即持久化，下次打开仍在。
      widget.cfg.modpackInstallDir = dir;
      widget.cfg.saveConfig();
    } catch (e) {
      widget.onWarn('选择安装目录失败：$e');
    }
  }

  @override
  void dispose() {
    _mcVersionCtl.dispose();
    _loaderVersionCtl.dispose();
    super.dispose();
  }

  DownloadSource get _source =>
      DownloadSource(useMirror: widget.store.downloadMirror == 'bmclapi');

  void _progress(DownloadTaskProgress p) {
    if (!mounted) return;
    setState(() {
      _stage = p.stage;
      _ratio = p.ratio;
      _message = p.message;
    });
  }

  void _append(String s) {
    if (!mounted) return;
    setState(() {
      _tail = '$s\n$_tail';
      if (_tail.length > 6000) _tail = _tail.substring(0, 6000);
    });
  }

  /// 从本地自选整合包文件（.mrpack / CurseForge .zip）。
  Future<void> _pickLocalModpack() async {
    try {
      final r = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['zip', 'mrpack'],
        dialogTitle: '选择整合包（.mrpack / CurseForge .zip）',
      );
      final path = r?.files.singleOrNull?.path;
      if (path == null) return;
      // 只选中，不立刻安装：让玩家能先看清路径，也能一键清除重选。
      if (!mounted) return;
      setState(() {
        _selectedModpackPath = path;
        _modpackMsg = '';
        _lastMissing = const [];
      });
    } catch (e) {
      widget.onWarn('选择整合包失败：$e');
    }
  }

  /// 清除已选整合包，回到「还没选择文件」的安装页。
  void _clearSelectedModpack() {
    if (_modpackBusy) return;
    setState(() {
      _selectedModpackPath = '';
      _modpackMsg = '';
      _lastMissing = const [];
      _lastPackPath = '';
      _modpackCancel = false;
    });
  }

  /// 安装当前选中的整合包（本地选择或从「整合包汉化」带入）。
  Future<void> _installSelectedModpack() async {
    final path = _selectedModpackPath;
    if (path.isNotEmpty) await _installModpackAt(path);
  }

  /// 统一安装入口：确认目标目录后在其中建同名子目录，自动备齐游戏版本，
  /// 再装 mods/overrides，成功后登记到版本管理并刷新实例列表。
  Future<void> _installModpackAt(
    String path, {
    bool fetchOnly = false,
    bool skipConfirm = false,
  }) async {
    final mc = _effectiveModpackInstallDir;
    if (mc.isEmpty) {
      widget.onWarn('请先设置整合包安装目录');
      return;
    }
    if (!Directory(mc).existsSync()) {
      try {
        Directory(mc).createSync(recursive: true);
      } catch (e) {
        widget.onWarn('无法创建安装目录：$mc · $e');
        return;
      }
    }
    if (!skipConfirm) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (d) => StatefulBuilder(
          builder: (ctx, setS) => AlertDialog(
            title: Text(fetchOnly ? '仅补下整合包文件' : '确认安装整合包'),
            content: SizedBox(
              width: 460,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    fetchOnly
                        ? '将只下载\n$path\n\n的 Mod 与配置文件到：\n$mc\\<整合包名>\n\n'
                            '不安装游戏本体与加载器；下载完点「继续安装」复用这些文件。'
                        : '将把\n$path\n\n安装到：\n$mc\\<整合包名>\n\n'
                            '会在该目录下创建与整合包同名的独立文件夹，自动准备对应的游戏版本'
                            '（优先用整合包自带 / 本地同版本，否则下载原版+加载器），'
                            '装完即可在版本管理中启动。请确认目标目录无误。',
                  ),
                  if (!fetchOnly)
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      value: _includeOptionalMods,
                      onChanged: (v) =>
                          setS(() => _includeOptionalMods = v ?? false),
                      title: const Text('同时安装可选 Mod',
                          style: TextStyle(fontSize: 12.5)),
                      subtitle: const Text(
                        '清单标记 optional / required=false 的 Mod，默认不装（PCL 同款）',
                        style: TextStyle(fontSize: 11),
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(d).pop(false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.of(d).pop(true),
                child: Text(fetchOnly ? '开始补下' : '开始安装'),
              ),
            ],
          ),
        ),
      );
      if (ok != true || !mounted) return;
    }
    setState(() {
      _modpackBusy = true;
      _modpackCancel = false;
      _modpackMsg = '正在安装…';
      _lastMissing = const [];
      _lastPackPath = path;
    });
    // PCL 式阶段会话：把「游戏本体 / 加载器 / 整合包文件 / 完成」各阶段
    // 登记成一条独立进度条，下载管理页与本页内嵌卡片都能实时查看。
    // 注：Mod 逐文件下载由 installModpack 内部另登记一个会话。
    final packName = path.split(Platform.pathSeparator).last;
    final tracker = DownloadManager.instance.startStaged(
      '整合包安装 · $packName',
      stages: const ['游戏本体', '加载器', '整合包文件', '完成'],
    );
    try {
      // 本地游戏根：版本管理的 .minecraft + 游戏库里已收录的各 root，用于
      // 「完全相同版本」复制与依赖校验；加载器小版本不同则自动重新下载。
      final roots = <String>{
        widget.store.minecraftDir,
        for (final e in widget.store.gameLibrary) e.root,
      }..removeWhere((r) => r.trim().isEmpty);
      final javaPath = widget.store.javaPath.isNotEmpty
          ? widget.store.javaPath
          : (_pickJava()?.path ?? '');
      final result = await installSelfContainedModpack(
        path,
        mc,
        searchRoots: roots.toList(),
        javaPath: javaPath,
        source: _source,
        onProgress: (p) {
          if (mounted) {
            setState(() =>
                _modpackMsg = '${p.stage} ${(p.ratio * 100).round()}%');
          }
        },
        onStage: (stage, done, total, msg) {
          tracker.report(DownloadTaskProgress(stage, done, total, msg));
        },
        cancel: () => _modpackCancel || tracker.cancelled,
        onFailures: (n) =>
            widget.onWarn('$n 个整合包文件下载失败，内容可能不完整'),
        onMissing: (missing) {
          if (mounted) setState(() => _lastMissing = missing);
        },
        onOptionalMods: (paths) {
          widget.onWarn('已跳过 ${paths.length} 个可选 Mod（optional / required=false），'
              '如需安装请勾选「同时安装可选 Mod」后重新安装');
        },
        // 与一键汉化页共用同一份直链缓存，重复安装不再查 244 次 API。
        linkCache: CfLinkCache(
          '${widget.cfg.dataDir}${Platform.pathSeparator}cf_link_cache.json',
        ),
        includeOptionalMods: _includeOptionalMods,
        fetchOnly: fetchOnly,
      );
      tracker.finish();
      if (!mounted) return;
      final srcLabel = switch (result.source) {
        GameRootSource.bundled => '整合包自带版本',
        GameRootSource.copied => '复制本地同版本',
        GameRootSource.reused => '复用目标目录版本',
        GameRootSource.downloaded => '已下载原版+加载器',
      };
      if (fetchOnly) {
        // 仅补下：不登记版本，停在明确的中间态；已下载文件靠校验复用。
        _saveFetchPending(path, result.targetDir, result.name);
        setState(() {
          _selectedModpackPath = '';
          _modpackMsg = '仅补下完成：${result.name}（${result.fileCount} 个文件）'
              '${_lastMissing.isEmpty ? '' : '，缺 ${_lastMissing.length} 个'}；'
              '点「继续安装」复用已下载文件';
        });
        widget.onLog(
          '整合包 ${result.name} 仅补下 ${result.fileCount} 个文件 → ${result.targetDir}，待继续安装',
        );
      } else {
        _clearFetchPending();
        setState(() {
          // 装完就回到「未选择文件」状态，避免待安装卡片与完成进度条常驻；
          // _lastPackPath 保留，缺文件重试入口仍可用。
          _selectedModpackPath = '';
          _modpackMsg = '已安装 ${result.name}：${result.fileCount} 个文件（$srcLabel）'
              '${_lastMissing.isEmpty ? '' : '，缺 ${_lastMissing.length} 个'}';
        });
        widget.onLog(
          '整合包 ${result.name} 已安装 ${result.fileCount} 个文件 → ${result.targetDir}（$srcLabel）',
        );
        // 登记到版本管理：用带版本的同名子目录，条目才可直接启动。
        widget.onModpackInstalled?.call(result.targetDir, result.name);
        widget.onInstalled();
      }
      if (_lastMissing.isNotEmpty) {
        widget.onWarn('整合包有 ${_lastMissing.length} 个文件缺失，游戏内可能少 mod');
        _showMissingDialog(result.name);
      }
    } catch (e) {
      tracker.fail(e);
      if (!mounted) return;
      setState(() => _modpackMsg = '安装失败：$e');
      widget.onWarn('整合包安装失败：$e');
    } finally {
      if (mounted) setState(() => _modpackBusy = false);
    }
  }

  /// 从「仅补下」中间态继续安装：不再弹确认框，直接复用已下载文件。
  Future<void> _continueFetchInstall() async {
    final pending = _fetchPending;
    if (pending == null) return;
    final path = '${pending['packPath']}';
    if (!File(path).existsSync()) {
      widget.onWarn('补下时的整合包文件已不存在：$path，请重新选择');
      _clearFetchPending();
      if (mounted) setState(() {});
      return;
    }
    await _installModpackAt(path, skipConfirm: true);
  }

  /// 安装完列出缺失文件（PCL 同款：不静默、告诉用户缺了谁），并提供重试入口。
  Future<void> _showMissingDialog(String packName) async {
    final missing = _lastMissing;
    if (missing.isEmpty || !mounted) return;
    final retry = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('整合包缺少文件', style: TextStyle(fontSize: 15)),
        content: SizedBox(
          width: 460,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '$packName 有 ${missing.length} 个文件没装上，游戏内可能少 mod：',
                style: const TextStyle(fontSize: 12.5),
              ),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 240),
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final m in missing.take(40))
                        Padding(
                          padding: const EdgeInsets.only(bottom: 3),
                          child: Text(
                            '· ${m.path} · ${m.reason}',
                            style: const TextStyle(fontSize: 11, height: 1.5),
                          ),
                        ),
                      if (missing.length > 40)
                        Text('… 还有 ${missing.length - 40} 个',
                            style: const TextStyle(fontSize: 11)),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),
              const Text(
                '重试只会补下缺失文件，已装好的不会重复下载。',
                style: TextStyle(fontSize: 11),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('知道了'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('重试安装'),
          ),
        ],
      ),
    );
    if (retry == true && _lastPackPath.isNotEmpty && mounted) {
      await _installModpackAt(_lastPackPath);
    }
  }

  Future<void> _loadVersions() async {
    setState(() {
      _loadingList = true;
      _tail = '';
    });
    try {
      final list = await fetchVersionManifest(_source);
      if (!mounted) return;
      setState(() {
        _versions = list.where((v) => v.isRelease).take(120).toList();
        _loadingList = false;
      });
      widget.onLog('版本清单：${list.length} 个（正式版 ${_versions.length}）');
    } catch (e) {
      if (!mounted) return;
      setState(() => _loadingList = false);
      widget.onWarn('获取版本清单失败：$e');
    }
  }

  Future<void> _guard(Future<void> Function() job, String what) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _cancel = false;
      _stage = what;
      _ratio = 0;
      _message = '';
    });
    try {
      await job();
    } catch (e) {
      widget.onWarn('$what失败：$e');
      _append('✗ $what失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _installVanilla(RemoteVersion v) async {
    await _guard(() async {
      _append('开始安装 ${v.id}');
      final tracker = DownloadManager.instance.startStaged(
        '安装原版 ${v.id}',
        stages: const ['版本描述', 'client.jar', '库', '资源'],
      );
      try {
        await installVanilla(
          widget.store.minecraftDir,
          v,
          _source,
          onProgress: (p) {
            tracker.report(p);
            _progress(p);
          },
          cancel: () => _cancel || tracker.cancelled,
        );
        tracker.finish();
      } catch (e) {
        tracker.fail(e);
        rethrow;
      }
      _append('✓ ${v.id} 安装完成');
      widget.onInstalled();
    }, '安装原版 ${v.id}');
  }

  Future<void> _installLoader({
    required bool quilt,
    required bool forge,
    required bool neo,
  }) async {
    final mc = _mcVersionCtl.text.trim();
    if (mc.isEmpty) {
      widget.onWarn('先填 MC 版本号');
      return;
    }
    final loaderVer = _loaderVersionCtl.text.trim();
    final label = forge || neo
        ? '安装 ${neo ? 'NeoForge' : 'Forge'}'
        : '安装 ${quilt ? 'Quilt' : 'Fabric'}';
    await _guard(
      () async {
        final tracker = DownloadManager.instance.startStaged(
          label,
          stages: const ['加载器', '加载器库', '安装包', '安装'],
        );
        try {
          String id;
          if (forge || neo) {
            final java = _pickJava();
            if (java == null) {
              throw Exception('安装 Forge/NeoForge 需要 Java 8+，先在上面选择或下载 Java');
            }
            id = await installForgeLike(
              widget.store.minecraftDir,
              mcVersion: mc,
              loaderVersion: loaderVer,
              javaPath: java.path,
              neoForge: neo,
              source: _source,
              onProgress: (p) {
                tracker.report(p);
                _progress(p);
              },
              cancel: () => _cancel || tracker.cancelled,
            );
          } else {
            id = await installFabricLike(
              widget.store.minecraftDir,
              mcVersion: mc,
              quilt: quilt,
              loaderVersion: loaderVer,
              source: _source,
              onProgress: (p) {
                tracker.report(p);
                _progress(p);
              },
              cancel: () => _cancel || tracker.cancelled,
            );
          }
          tracker.finish();
          _append('✓ 已安装 $id');
          // 装完就切到新版本：当前实例不能继续停在原版。
          widget.onLoaderInstalled?.call(id);
        } catch (e) {
          tracker.fail(e);
          rethrow;
        }
        widget.onInstalled();
      },
      label,
    );
  }

  JavaInfo? _pickJava() {
    if (widget.javas.isEmpty) return null;
    return widget.javas.firstWhere(
      (j) => j.major >= 17,
      orElse: () => widget.javas.first,
    );
  }

  Future<void> _repair() async {
    final inst = widget.instance;
    if (inst == null) return;
    await _guard(() async {
      final session = await DownloadManager.instance.repair(
        mcDir: widget.store.minecraftDir,
        versionId: inst.id,
        files: collectMissingLaunchFiles(widget.store.minecraftDir, inst.id),
        source: _source,
        onProgress: _progress,
        cancel: () => _cancel,
      );
      final fixed = session.doneFiles;
      final errors = session.items
          .where((e) => e.status == DownloadItemStatus.failed)
          .map((e) => '${e.label}: ${e.error}')
          .toList();
      _append(
        '✓ 补全 $fixed 个依赖${errors.isEmpty ? '' : '，${errors.length} 个失败'}',
      );
      for (final e in errors.take(5)) {
        _append('  · $e');
      }
      if (errors.length > 5) _append('  · …另有 ${errors.length - 5} 条');
      widget.onInstalled();
    }, '补全依赖');
  }

  Future<void> _downloadJava() async {
    final major = widget.instance?.javaMajor ?? 21;
    await _guard(() async {
      final tracker = DownloadManager.instance.startStaged(
        '下载 Java $major',
        stages: const ['查询', '下载', '解压', '完成'],
      );
      try {
        final r = await downloadJava(
          major,
          '${widget.dataDir}${Platform.pathSeparator}java',
          flavor: widget.store.javaFlavor,
          onProgress: (p) {
            tracker.report(p);
            _progress(p);
          },
          cancel: () => _cancel || tracker.cancelled,
        );
        tracker.finish();
        _append('✓ Java ${r.version} 已解压：${r.javaExe}');
      } catch (e) {
        tracker.fail(e);
        rethrow;
      }
      widget.onJavaInstalled();
    }, '下载 Java $major');
  }

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 18),
      children: [
        // 常驻整合包安装区：本地自选文件或从「整合包汉化」带入的产物，
        // 两者共用下方「安装目录」。
        McCardBox(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.inventory_2_outlined, size: 16,
                      color: c.grassDeep),
                  const SizedBox(width: 6),
                  Text(
                    '整合包安装',
                    style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: c.text),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '选择本地整合包（.mrpack / CurseForge .zip）安装到下方目录，'
                '装完自动进入版本管理。默认固定在软件安装目录的 \\installed 下，'
                '每个整合包独立成子目录，方便版本管理与切换；可点「更改」自选其它位置。',
                style: TextStyle(fontSize: 11, color: c.muted),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Icon(Icons.install_desktop_outlined, size: 15,
                      color: c.text2),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '安装目录：$_effectiveModpackInstallDir',
                      style: TextStyle(fontSize: 11, color: c.text),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _modpackBusy ? null : _pickModpackInstallDir,
                    icon: const Icon(Icons.folder_open_outlined, size: 14),
                    label: const Text('更改',
                        style: TextStyle(fontSize: 11)),
                  ),
                ],
              ),
              // 选中文件后停在确认卡片；「清除」回到未选择文件的初始状态。
              if (_selectedModpackPath.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(
                  '待安装：$_selectedModpackPath',
                  style: McColors.mono.copyWith(fontSize: 11, color: c.text2),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
              if (_modpackMsg.isNotEmpty) ...[
                const SizedBox(height: 6),
                Text(_modpackMsg,
                    style: TextStyle(fontSize: 11, color: c.grassDeep)),
              ],
              if (_fetchPending != null && !_modpackBusy) ...[
                const SizedBox(height: 6),
                Text(
                  '待继续安装：${_fetchPending!['name'] ?? ''} '
                  '（已补下到 ${_fetchPending!['targetDir']}）',
                  style: TextStyle(fontSize: 11, color: c.gold),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  OutlinedButton.icon(
                    onPressed: _modpackBusy ? null : _pickLocalModpack,
                    icon: const Icon(Icons.upload_file_outlined, size: 16),
                    label: const Text('选择整合包文件…'),
                  ),
                  if (_selectedModpackPath.isNotEmpty) ...[
                    FilledButton.icon(
                      onPressed: _modpackBusy ? null : _installSelectedModpack,
                      icon: const Icon(Icons.install_desktop, size: 15),
                      label: Text(_modpackBusy ? '安装中…' : '安装整合包'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _modpackBusy
                          ? null
                          : () => _installModpackAt(
                                _selectedModpackPath,
                                fetchOnly: true,
                              ),
                      icon: const Icon(Icons.download_outlined, size: 15),
                      label: const Text('仅补下（不安装）'),
                    ),
                  ],
                  if (_fetchPending != null && !_modpackBusy) ...[
                    FilledButton.icon(
                      onPressed: _continueFetchInstall,
                      icon: const Icon(Icons.play_arrow, size: 15),
                      label: const Text('继续安装（复用已补下）'),
                    ),
                    TextButton(
                      onPressed: () {
                        _clearFetchPending();
                        if (mounted) setState(() {});
                      },
                      child: const Text('放弃补下', style: TextStyle(fontSize: 11)),
                    ),
                  ],
                  // 安装完成后 _selectedModpackPath 已清空，但成功/失败文案仍在；
                  // 让「清除」按钮独立于「待安装文件」显示，用户可手动收起残留提示。
                  if (_selectedModpackPath.isNotEmpty || _modpackMsg.isNotEmpty)
                    OutlinedButton.icon(
                      onPressed: _modpackBusy ? null : _clearSelectedModpack,
                      icon: const Icon(Icons.clear_outlined, size: 15),
                      label: const Text('清除'),
                    ),
                  if (_modpackBusy)
                    TextButton(
                      onPressed: () => setState(() => _modpackCancel = true),
                      child: const Text('取消', style: TextStyle(fontSize: 11)),
                    ),
                ],
              ),
              // PCL 式多进度条：阶段会话 + Mod 逐文件会话就地可见；
              // 完整详情（速度 / 分块 / 暂停 / 重试）在「下载管理」页。
              const SizedBox(height: 8),
              DownloadSessionCards(
                labelContains: '整合包安装',
                limit: 2,
                title: '逐文件下载进度（详情见「下载管理」）',
              ),
            ],
          ),
        ),
        if (_busy || _tail.isNotEmpty)
          McCardBox(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    McPill(
                      _busy ? '进行中：$_stage' : '已完成',
                      tone: _busy ? McTone.run : McTone.ok,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _message,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 11.5, color: c.text2),
                      ),
                    ),
                    if (_busy)
                      smallBtn(
                        context,
                        label: '取消',
                        danger: true,
                        onTap: () => setState(() => _cancel = true),
                      ),
                  ],
                ),
                const SizedBox(height: 8),
                McSegBar(progress: _ratio, segments: 20),
                if (_tail.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(
                    _tail,
                    style: McColors.mono.copyWith(
                      fontSize: 11,
                      color: c.muted,
                      height: 1.5,
                    ),
                  ),
                ],
              ],
            ),
          ),
        if (_busy || _tail.isNotEmpty) const SizedBox(height: 10),
        McCardBox(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  const McSectionLabel('安装游戏版本'),
                  const Spacer(),
                  smallBtn(
                    context,
                    label: _loadingList ? '加载中…' : '获取版本清单',
                    icon: Icons.cloud_download_outlined,
                    onTap: _loadingList ? null : _loadVersions,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              if (_versions.isEmpty)
                McEmpty(
                  '点「获取版本清单」从 '
                  '${widget.store.downloadMirror == 'bmclapi' ? 'BMCLAPI 镜像' : 'Mojang 官方'} '
                  '拉取正式版列表，然后一键下载原版。',
                  icon: Icons.cloud_download_outlined,
                )
              else
                SizedBox(
                  height: 168,
                  child: ListView.separated(
                    itemCount: _versions.length,
                    separatorBuilder: (_, _) =>
                        Divider(height: 1, color: c.line2),
                    itemBuilder: (ctx, i) {
                      final v = _versions[i];
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(
                          children: [
                            Expanded(
                              child: Text(
                                v.id,
                                style: TextStyle(fontSize: 12, color: c.text),
                              ),
                            ),
                            Text(
                              v.releaseTime == null
                                  ? ''
                                  : '${v.releaseTime!.year}-'
                                        '${v.releaseTime!.month.toString().padLeft(2, '0')}-'
                                        '${v.releaseTime!.day.toString().padLeft(2, '0')}',
                              style: TextStyle(fontSize: 10.5, color: c.muted),
                            ),
                            const SizedBox(width: 10),
                            smallBtn(
                              context,
                              label: '安装',
                              onTap: _busy ? null : () => _installVanilla(v),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        McCardBox(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const McSectionLabel('安装加载器'),
              const SizedBox(height: 8),
              Row(
                children: [
                  SizedBox(
                    width: 120,
                    child: TextFormField(
                      controller: _mcVersionCtl,
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText: 'MC 版本',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 150,
                    child: TextFormField(
                      controller: _loaderVersionCtl,
                      decoration: const InputDecoration(
                        isDense: true,
                        labelText: '加载器版本（留空=最新）',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  smallBtn(
                    context,
                    label: 'Fabric',
                    icon: Icons.layers_outlined,
                    onTap: _busy
                        ? null
                        : () => _installLoader(
                            quilt: false,
                            forge: false,
                            neo: false,
                          ),
                  ),
                  smallBtn(
                    context,
                    label: 'Quilt',
                    icon: Icons.layers_outlined,
                    onTap: _busy
                        ? null
                        : () => _installLoader(
                            quilt: true,
                            forge: false,
                            neo: false,
                          ),
                  ),
                  smallBtn(
                    context,
                    label: 'NeoForge',
                    icon: Icons.local_fire_department_outlined,
                    onTap: _busy
                        ? null
                        : () => _installLoader(
                            quilt: false,
                            forge: false,
                            neo: true,
                          ),
                  ),
                  smallBtn(
                    context,
                    label: 'Forge',
                    icon: Icons.local_fire_department_outlined,
                    onTap: _busy
                        ? null
                        : () => _installLoader(
                            quilt: false,
                            forge: true,
                            neo: false,
                          ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                'Fabric/Quilt 需要先装同版本原版；Forge/NeoForge 会调用官方安装器，'
                '耗时 1–3 分钟且需要 Java。安装完回到实例列表刷新即可看到。',
                style: TextStyle(fontSize: 11, color: c.muted, height: 1.7),
              ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        McCardBox(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const McSectionLabel('修复与运行时'),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  smallBtn(
                    context,
                    label: '补全当前实例依赖',
                    icon: Icons.build_outlined,
                    onTap: _busy ? null : _repair,
                  ),
                  smallBtn(
                    context,
                    label: '下载 Java ${widget.instance?.javaMajor ?? 21}',
                    icon: Icons.download,
                    onTap: _busy ? null : _downloadJava,
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                '「补全依赖」只下载缺失的库文件，不动已存在的东西；'
                'Java 会解压到 .minecraft 同级的 launcher_java 目录，探测能自动发现。',
                style: TextStyle(fontSize: 11, color: c.muted, height: 1.7),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
