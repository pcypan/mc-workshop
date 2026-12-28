/// 「原版游戏」下载模块：PCL 下载栏风格的版本清单与一键安装。
///
/// 底层复用 [fetchVersionManifest] + [installVanilla]（BMCLAPI 镜像优先），
/// 本模块只负责版本分组展示、目标目录选择、进度与取消。
library;

import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'core/app_config.dart';
import 'launcher/downloader.dart';
import 'launcher/download_manager.dart' show DownloadManager;
import 'launcher/download_registry.dart' show DownloadSession;
import 'launcher/java_runtime.dart';
import 'launcher/launcher_store.dart';
import 'launcher/loader_missing_check.dart';
import 'launcher/loader_version_resolver.dart';
import 'launcher/vanilla_versions.dart';
import 'ui/download_pause_button.dart';
import 'ui/theme.dart';

class VanillaDownloadTab extends StatefulWidget {
  const VanillaDownloadTab({
    super.key,
    required this.cfg,
    required this.onLog,
    required this.onWarn,
    required this.onInstalled,
    this.onLoaderInstalled,
    this.onVersionInstalled,
    this.autoLoad = true,
    this.versionFetcher,
    this.probeLoaders = true,
  });

  final AppConfig cfg;
  final void Function(String) onLog;
  final void Function(String) onWarn;

  /// 安装完成后通知启动器刷新实例列表。
  final VoidCallback onInstalled;

  /// 加载器安装成功后回调新版本 id；宿主切到该版本，
  /// 避免实例仍停原版、启动反复提示缺加载器。
  final ValueChanged<String>? onLoaderInstalled;

  /// 装好一个版本（原版 / 加载器 / OptiFine）后回调（安装目录, 版本 id）：
  /// 宿主把它登记进版本管理，装完就能在左侧列表直接看到并启动。
  /// OptiFine 的版本名由安装器决定，id 传空由宿主按最新目录兜底。
  final void Function(String dir, String versionId)? onVersionInstalled;

  /// 进入页面就自动拉版本清单（PCL 式：点进去就有可装版本可选）。
  /// 离线渲染的 widget 测试传 false，避免发网络请求。
  final bool autoLoad;

  /// 版本清单取数入口，测试可注入；为空走真实 Mojang / BMCLAPI。
  @visibleForTesting
  final Future<List<RemoteVersion>> Function(DownloadSource source)?
  versionFetcher;

  /// 进入加载器页时是否自动解析 Forge/NeoForge 推荐版本。
  /// 离线 widget 测试传 false，免得跑联网。
  final bool probeLoaders;

  @override
  State<VanillaDownloadTab> createState() => _VanillaDownloadTabState();
}

class _VanillaDownloadTabState extends State<VanillaDownloadTab> {
  late LauncherStore _store;
  bool _useMirror = true;
  bool _loading = false;
  bool _busy = false;
  DownloadSession? _activeSession;
  bool _cancelRequested = false;
  String _status = '';

  /// 自动取清单失败的原因；空态据此显示错误与「重试」。
  String _loadError = '';
  List<RemoteVersion> _versions = const [];
  DownloadTaskProgress? _progress;

  bool _loaderBusy = false;

  /// 阶段 B：非空表示正在给这个版本挑加载器（PCL 的「安装加载器」页）。
  RemoteVersion? _picked;

  /// 阶段 B 里选中的加载器与版本（版本空 = 自动选最新）。
  ModLoaderKind? _loaderKind;
  String _loaderVersion = '';

  /// 单页安装卡里选中的 OptiFine（与 _loaderKind 互斥）。
  bool _optifineSelected = false;

  /// 已经发起过推荐版本探测的 MC 版本，避免重复联网。
  String _probedId = '';

  /// Forge/NeoForge 推荐版本解析结果：null = 还没解析，'…' = 解析中，
  /// 空串 = 没查到，其它 = 推荐版本号（直接显示在行尾，PCL 同款）。
  final Map<ModLoaderKind, String> _loaderHints = {};

  @override
  void dispose() {
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    _store = LauncherStore.load(widget.cfg.dataDir);
    _useMirror = _store.downloadMirror != 'official';
    // 先吃上次缓存的清单：列表、最新版本、四个分组立刻就是完整的，
    // 不用每次进来都先看一遍「正在获取」。之后再静默刷新一次。
    _versions = _readManifestCache();
    if (_versions.isNotEmpty) {
      _status = '已加载 ${_versions.length} 个版本（本地缓存）';
      _picked = latestReleaseAndSnapshot(_versions).$1 ?? _versions.first;
      if (widget.probeLoaders) {
        _probedId = _picked!.id;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _probeLoaderHints(_picked!);
        });
      }
    }
    // PCL 式体验：点进「原版游戏」就能看到版本列表，不用先点按钮。
    if (widget.autoLoad) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_loading) _loadVersions(silent: true);
      });
    }
  }

  /// 原版安装位置（游戏根）：本页选过的目录优先；否则用软件安装目录。
  /// 安装目录取不到才退回数据目录。
  /// 原版安装目标 = PCL 式游戏根 `<安装目录>/.minecraft`，版本落在其下
  /// `versions/`。整合包也装在这个 `.minecraft/versions` 里，共用同一个
  /// 游戏根，按 PCL 的 `versions/<实例名>` 口径隔离。
  String get _mcDir {
    final saved = _store.vanillaInstallDir.trim();
    if (saved.isNotEmpty) return saved;
    final root = AppConfig.defaultMinecraftRoot();
    if (root.isNotEmpty) return root;
    return '${widget.cfg.dataDir}${Platform.pathSeparator}.minecraft';
  }

  DownloadSource get _source => DownloadSource(useMirror: _useMirror);

  /// 版本清单磁盘缓存：进页面先把上次的列表铺出来（PCL 同款「固定 UI」），
  /// 网络刷新在后台进行，不再让用户对着空白等十几秒。
  String get _manifestCachePath =>
      '${widget.cfg.dataDir}'
      '${Platform.pathSeparator}vanilla_manifest_cache.json';

  List<RemoteVersion> _readManifestCache() {
    try {
      final f = File(_manifestCachePath);
      if (!f.existsSync()) return const [];
      final d = jsonDecode(f.readAsStringSync());
      if (d is! Map) return const [];
      final list = d['versions'];
      if (list is! List) return const [];
      final out = <RemoteVersion>[];
      for (final e in list) {
        if (e is! Map) continue;
        final id = '${e['id'] ?? ''}';
        if (id.isEmpty) continue;
        out.add(
          RemoteVersion(
            id,
            '${e['type'] ?? 'release'}',
            '${e['url'] ?? ''}',
            DateTime.tryParse('${e['releaseTime'] ?? ''}'),
          ),
        );
      }
      return out;
    } catch (_) {
      return const [];
    }
  }

  void _writeManifestCache(List<RemoteVersion> list) {
    if (list.isEmpty) return;
    try {
      final data = {
        'savedAt': DateTime.now().toIso8601String(),
        'versions': [
          for (final v in list)
            {
              'id': v.id,
              'type': v.type,
              'url': v.url,
              'releaseTime': v.releaseTime?.toIso8601String(),
            },
        ],
      };
      File(_manifestCachePath).writeAsStringSync(jsonEncode(data));
    } catch (_) {
      // 缓存写失败不影响主流程（下次仍会走网络）。
    }
  }

  /// 拉版本清单。[silent] 为 true 时不弹警告（进页面自动加载失败不该打断
  /// 用户），错误只留在状态条与空态里；[force] 绕过清单缓存。
  Future<void> _loadVersions({bool silent = false, bool force = false}) async {
    if (_loading) return;
    setState(() {
      _loading = true;
      _cancelRequested = false;
      _loadError = '';
      // 已有列表时只说「后台刷新」，不要把界面打回加载态。
      _status = _versions.isEmpty
          ? '正在获取版本清单（${_useMirror ? 'BMCLAPI 镜像' : 'Mojang 官方'}）…'
          : '正在后台刷新版本清单…';
    });
    try {
      final f = widget.versionFetcher;
      final list = f != null
          ? await f(_source)
          : await fetchVersionManifest(
              _source,
              cancel: () => _cancelRequested,
              force: force,
              // 自动加载只等 12 秒：离线时宁可快速落到「重试」，也别让空态
              // 转圈一分钟；用户手动点重试仍走默认 30 秒。
              timeoutSeconds: silent ? 12 : 30,
            );
      if (!mounted) return;
      setState(() {
        _versions = list;
        _status = list.isEmpty
            ? '没有取到版本清单，检查网络或切换下载源重试'
            : '已加载 ${list.length} 个版本';
        if (list.isNotEmpty &&
            (_picked == null || !list.any((e) => e.id == _picked!.id))) {
          _picked = latestReleaseAndSnapshot(list).$1 ?? list.first;
        }
      });
      if (list.isNotEmpty && mounted) _ensureProbe(_picked!);
      _writeManifestCache(list);
      widget.onLog('原版版本清单：${list.length} 个');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _status = '获取失败：$e';
        _loadError = '$e';
      });
      if (!silent) widget.onWarn('获取版本清单失败：$e');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _chooseDir() async {
    try {
      final picked = await FilePicker.platform.getDirectoryPath(
        dialogTitle: '选择原版游戏目录（版本会装进其下 versions）',
        initialDirectory: Directory(_mcDir).existsSync() ? _mcDir : null,
      );
      if (picked == null || picked.isEmpty || !mounted) return;
      setState(() {
        _store.vanillaInstallDir = picked;
        _store.save();
      });
      widget.onLog('原版下载目标目录：$picked');
    } catch (e) {
      widget.onWarn('选择目录失败：$e');
    }
  }

  void _toggleMirror(bool value) {
    setState(() {
      _useMirror = value;
      _store.downloadMirror = value ? 'bmclapi' : 'official';
      _store.save();
      _status = value ? '已切换到 BMCLAPI 镜像' : '已切换到 Mojang 官方源';
    });
    // 换源后立刻重拉：旧列表来自另一个源，留着容易让人以为已经切好了。
    if (!_busy) _loadVersions(force: true, silent: true);
  }

  /// 安装完成统一出口：宿主能登记版本时交给它（宿主负责登记 + 刷新，
  /// 装完直接出现在版本管理里），否则退回只刷新的老回调。
  void _notifyInstalled(String dir, String versionId) {
    final hook = widget.onVersionInstalled;
    if (hook != null) {
      hook(dir, versionId);
    } else {
      widget.onInstalled();
    }
  }

  /// 安装原版。[thenLoader] 非空时，装完原版自动接着装该加载器
  /// （PCL「开始下载」= 原版 + 已选加载器一次做完）。
  Future<void> _install(RemoteVersion v, {ModLoaderKind? thenLoader}) async {
    if (_busy) return;
    var dir = _mcDir;
    // 目标目录不存在则在这里创建，避免 installVanilla 写到意外位置。
    try {
      Directory(dir).createSync(recursive: true);
    } catch (e) {
      // 默认落在软件安装目录；装在 Program Files 之类不可写位置时，
      // 退回数据目录（.minecraft），别让安装直接报错。
      final install = AppConfig.appInstallDir();
      final fallback =
          '${widget.cfg.dataDir}${Platform.pathSeparator}.minecraft';
      if (install.isEmpty || dir != install) {
        widget.onWarn('无法创建游戏目录 $dir：$e');
        return;
      }
      try {
        Directory(fallback).createSync(recursive: true);
      } catch (e2) {
        widget.onWarn('无法创建游戏目录 $fallback：$e2');
        return;
      }
      widget.onWarn('软件安装目录不可写，原版改为安装到 $fallback');
      dir = fallback;
      _store.vanillaInstallDir = fallback;
      _store.save();
    }
    setState(() {
      _busy = true;
      _cancelRequested = false;
      _progress = null;
      _status = '正在安装 ${v.id}…';
    });
    widget.onLog('开始安装原版 ${v.id} → $dir');
    final tracker = DownloadManager.instance.startStaged(
      '安装原版 ${v.id}',
      stages: const ['版本描述', 'client.jar', '库', '资源'],
    );
    _activeSession = tracker.session;
    try {
      await installVanilla(
        dir,
        v,
        _source,
        cancel: () => _cancelRequested || tracker.cancelled,
        gate: tracker.gate.gate,
        onProgress: (p) {
          tracker.report(p);
          if (!mounted) return;
          setState(() {
            _progress = p;
            _status = '${p.stage}：${p.message}';
          });
        },
      );
      tracker.finish();
      if (!mounted) return;
      setState(() {
        _status = '已安装 ${v.id}，已加入版本管理';
        _progress = null;
      });
      widget.onLog('原版 ${v.id} 安装完成');
      _notifyInstalled(dir, v.id);
      if (thenLoader != null && mounted) {
        await _installLoader(v.id, thenLoader);
      }
    } on DownloadCancelledError {
      tracker.fail('已取消');
      if (!mounted) return;
      setState(() {
        _status = '已取消安装 ${v.id}';
        _progress = null;
      });
      widget.onLog('取消安装 ${v.id}');
    } catch (e) {
      tracker.fail(e);
      if (!mounted) return;
      setState(() {
        _status = '安装失败：$e';
        _progress = null;
      });
      widget.onWarn('安装原版 ${v.id} 失败：$e');
    } finally {
      _activeSession = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  /// OptiFine 官方不提供稳定直链，走「官网下载 installer → 本机选文件」：
  /// 用与 Forge 安装器相同的 --installClient 静默参数安装到当前游戏目录。
  Future<void> _installOptiFine() async {
    final mc = _picked?.id ?? '';
    if (mc.isEmpty) {
      widget.onWarn('先选一个 MC 版本');
      return;
    }
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['jar'],
      dialogTitle: '选择从 optifine.net 下载的 OptiFine installer',
    );
    final installer = picked?.files.singleOrNull?.path;
    if (installer == null) return;
    final javas = await findJavaRuntimes(minecraftDir: _mcDir);
    if (javas.isEmpty) {
      widget.onWarn('未找到 Java，OptiFine 安装需要 Java 8+');
      return;
    }
    final java = javas.firstWhere(
      (j) => j.major >= 17,
      orElse: () => javas.first,
    );
    if (!mounted) return;
    setState(() {
      _loaderBusy = true;
      _status = '正在运行 OptiFine 安装器…';
    });
    try {
      final p = await Process.start(java.path, [
        '-jar',
        installer,
        '--installClient',
        _mcDir,
      ], workingDirectory: _mcDir);
      // 不读输出会撑满管道缓冲区导致安装器卡死；这里直接排空。
      final outDone = p.stdout.drain<void>();
      final errDone = p.stderr.drain<void>();
      final code = await p.exitCode;
      await Future.wait([outDone, errDone]);
      if (code != 0) throw Exception('安装器退出码 $code');
      if (!mounted) return;
      widget.onLog('OptiFine 安装完成（MC $mc）');
      _notifyInstalled(_mcDir, '');
    } catch (e) {
      widget.onWarn('安装 OptiFine 失败：$e');
      if (mounted) setState(() => _status = '安装 OptiFine 失败：$e');
    } finally {
      _activeSession = null;
      if (mounted) setState(() => _loaderBusy = false);
    }
  }

  Future<void> _openOptiFineSite() async {
    try {
      await Process.run('cmd', [
        '/c',
        'start',
        '',
        'https://optifine.net/downloads',
      ]);
    } catch (e) {
      widget.onWarn('打开官网失败：$e，请手动访问 https://optifine.net/downloads');
    }
  }

  Future<void> _installLoader(String mcVersion, ModLoaderKind kind) async {
    final mc = mcVersion.trim();
    if (mc.isEmpty) {
      widget.onWarn('先选一个 MC 版本');
      return;
    }
    final isForgeLike =
        kind == ModLoaderKind.forge || kind == ModLoaderKind.neoForge;
    final label = switch (kind) {
      ModLoaderKind.forge => 'Forge',
      ModLoaderKind.neoForge => 'NeoForge',
      ModLoaderKind.fabric => 'Fabric',
      ModLoaderKind.quilt => 'Quilt',
    };

    setState(() {
      _loaderBusy = true;
      _status = '正在解析 $label 版本…';
    });

    final tracker = DownloadManager.instance.startStaged(
      '安装 $label 加载器',
      stages: const ['加载器', '加载器库', '安装包', '安装'],
    );
    _activeSession = tracker.session;
    try {
      // 自动选版：Forge/NeoForge 联网解析推荐版；Fabric/Quilt 留空由安装函数选。
      var loaderVer = _loaderVersion.trim();
      if (loaderVer.isEmpty && isForgeLike) {
        loaderVer = await resolveLoaderVersion(kind, mc) ?? '';
      }

      String javaPath = '';
      if (isForgeLike) {
        final javas = await findJavaRuntimes(minecraftDir: _mcDir);
        if (javas.isEmpty) {
          throw Exception('未找到 Java，Forge/NeoForge 需要 Java 8+');
        }
        final java = javas.firstWhere(
          (j) => j.major >= 17,
          orElse: () => javas.first,
        );
        javaPath = java.path;
      }

      if (!mounted) {
        // 窗口已在联网解析/Java 查找期间关闭：必须终结阶段会话，
        // 否则下载管理页会留下一条永不结束的「进行中」僵尸会话。
        tracker.fail('窗口已关闭，安装中断');
        return;
      }
      setState(() => _status = '正在安装 $label（MC $mc）…');
      widget.onLog('获取加载器：$label for $mc → $_mcDir');

      void report(DownloadTaskProgress p) {
        tracker.report(p);
        if (!mounted) return;
        setState(() => _status = '${p.stage}：${p.message}');
      }

      final id = isForgeLike
          ? await installForgeLike(
              _mcDir,
              mcVersion: mc,
              loaderVersion: loaderVer,
              javaPath: javaPath,
              neoForge: kind == ModLoaderKind.neoForge,
              source: _source,
              onProgress: report,
              cancel: () => _cancelRequested || tracker.cancelled,
              gate: tracker.gate.gate,
            )
          : await installFabricLike(
              _mcDir,
              mcVersion: mc,
              quilt: kind == ModLoaderKind.quilt,
              loaderVersion: loaderVer,
              source: _source,
              onProgress: report,
              cancel: () => _cancelRequested || tracker.cancelled,
              gate: tracker.gate.gate,
            );
      tracker.finish();
      if (!mounted) return;
      widget.onLog('$label 安装完成：$id');
      _notifyInstalled(_mcDir, id);
      widget.onLoaderInstalled?.call(id);
      if (mounted) {
        setState(() => _status = '✓ 已安装 $id，已加入版本管理');
      }
    } on DownloadCancelledError {
      tracker.fail('已取消');
      if (mounted) setState(() => _status = '已取消安装 $label');
    } catch (e) {
      tracker.fail(e);
      widget.onWarn('安装 $label 失败：$e');
      if (mounted) setState(() => _status = '安装失败：$e');
    } finally {
      _activeSession = null;
      if (mounted) setState(() => _loaderBusy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final picked = _picked;
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(22, 16, 22, 22),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _pageHeader(c),
          if (_progress != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: _progress!.ratio,
                  minHeight: 4,
                ),
              ),
            ),
          const SizedBox(height: 14),
          if (_versions.isEmpty && _loadError.isNotEmpty)
            _errorPanel(c)
          else
            LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= 1040;
                if (!wide) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      _versionGroups(c, crossAxisCount: 1),
                      const SizedBox(height: 12),
                      _installCard(c, picked),
                    ],
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      flex: 7,
                      child: _versionGroups(c, crossAxisCount: 2),
                    ),
                    const SizedBox(width: 14),
                    Expanded(flex: 5, child: _installCard(c, picked)),
                  ],
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _pageHeader(McColors c) {
    final working = _busy || _loaderBusy;
    final label = _status.isNotEmpty
        ? _status
        : _versions.isEmpty
        ? '等待获取版本清单'
        : '版本清单已更新';
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '下载',
                style: TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.w800,
                  color: c.text,
                  height: 1.15,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                '安装原版游戏，再按需要添加 Forge、NeoForge、Fabric 或 OptiFine。',
                style: TextStyle(fontSize: 12.5, color: c.muted),
              ),
            ],
          ),
        ),
        const SizedBox(width: 10),
        Flexible(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              color: c.card,
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: c.line2),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 7,
                  height: 7,
                  decoration: BoxDecoration(
                    color: working || _loading || _loadError.isNotEmpty
                        ? (_loadError.isNotEmpty ? c.red : c.grass)
                        : c.grass,
                    shape: BoxShape.circle,
                  ),
                ),
                const SizedBox(width: 7),
                Flexible(
                  child: Text(
                    label,
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: c.text2,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(width: 8),
        OutlinedButton.icon(
          onPressed: _loading || working
              ? null
              : () => _loadVersions(force: true),
          style: OutlinedButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            minimumSize: const Size(0, 34),
          ),
          icon: Icon(Icons.refresh, size: 15, color: c.text2),
          label: Text('刷新', style: TextStyle(fontSize: 11.5, color: c.text2)),
        ),
      ],
    );
  }

  Widget _errorPanel(McColors c) {
    return Container(
      padding: const EdgeInsets.fromLTRB(20, 26, 20, 26),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        children: [
          Icon(Icons.wifi_off_outlined, size: 30, color: c.muted),
          const SizedBox(height: 10),
          Text(
            '版本清单获取失败：$_loadError\n检查网络，或点下方「重试」重新获取。',
            style: TextStyle(fontSize: 12.5, color: c.text2, height: 1.6),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 14),
          OutlinedButton.icon(
            onPressed: () => _loadVersions(force: true),
            icon: const Icon(Icons.refresh, size: 14),
            label: const Text('重试', style: TextStyle(fontSize: 11.5)),
          ),
        ],
      ),
    );
  }

  Widget _versionGroups(McColors c, {required int crossAxisCount}) {
    final grouped = groupVanillaVersions(_versions);
    final release = grouped[VanillaGroup.release] ?? const <RemoteVersion>[];
    final snapshot = grouped[VanillaGroup.snapshot] ?? const <RemoteVersion>[];
    final ancient = grouped[VanillaGroup.ancient] ?? const <RemoteVersion>[];
    final fools = grouped[VanillaGroup.aprilFools] ?? const <RemoteVersion>[];
    return GridView(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: crossAxisCount,
        mainAxisSpacing: 12,
        crossAxisSpacing: 12,
        mainAxisExtent: crossAxisCount == 1 ? 292 : 282,
      ),
      children: [
        _groupPanel(
          c,
          '最新正式版',
          release,
          previewLimit: 3,
          pendingText: '正在获取最新正式版…',
          tagOf: (i, _) => i == 0 ? '最新发布' : '正式版',
        ),
        _groupPanel(
          c,
          '预览与快照',
          snapshot,
          previewLimit: 3,
          tagOf: (_, v) =>
              (v.id.contains('pre') || v.id.contains('rc')) ? '预览' : '快照',
        ),
        _groupPanel(
          c,
          '经典版本',
          ancient,
          previewLimit: 5,
          tagOf: (i, _) => i < 2 ? '热门' : '经典',
        ),
        _groupPanel(
          c,
          '历史与愚人节',
          fools,
          previewLimit: 3,
          tagOf: (_, _) => '愚人节',
        ),
      ],
    );
  }

  Widget _groupPanel(
    McColors c,
    String title,
    List<RemoteVersion> allItems, {
    required int previewLimit,
    String? pendingText,
    required String Function(int index, RemoteVersion v) tagOf,
  }) {
    final pending = _versions.isEmpty;
    final items = allItems.take(previewLimit).toList();
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Text(
                title,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                  color: c.text,
                ),
              ),
              const SizedBox(width: 8),
              if (pending)
                Text('获取中…', style: TextStyle(fontSize: 10.5, color: c.muted))
              else
                Text(
                  '${allItems.length} 个',
                  style: TextStyle(fontSize: 10.5, color: c.muted),
                ),
              const Spacer(),
              if (!pending && allItems.length > previewLimit)
                InkWell(
                  key: Key('vanilla_group_all_$title'),
                  borderRadius: BorderRadius.circular(6),
                  onTap: () =>
                      _showAllVersionsDialog(title, allItems, tagOf),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 4,
                      vertical: 2,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          '查看全部',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            color: c.grassDeep,
                          ),
                        ),
                        Icon(
                          Icons.chevron_right_rounded,
                          size: 14,
                          color: c.grassDeep,
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 8),
          if (items.isEmpty)
            Expanded(
              child: pending && pendingText != null
                  ? Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Row(
                        children: [
                          SizedBox(
                            width: 12,
                            height: 12,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: c.grass,
                            ),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              pendingText,
                              style: TextStyle(fontSize: 11, color: c.muted),
                            ),
                          ),
                        ],
                      ),
                    )
                  : Center(
                      child: Text(
                        pending ? '正在获取版本清单…' : '暂无该类型版本',
                        style: TextStyle(fontSize: 11, color: c.muted),
                      ),
                    ),
            )
          else
            Expanded(
              child: SingleChildScrollView(
                physics: const NeverScrollableScrollPhysics(),
                child: Column(
                  children: [
                    for (var i = 0; i < items.length; i++)
                      _versionRow(c, items[i], tagOf(i, items[i])),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// 完整版本清单：支持搜索、滚动查看该分组全部版本并点选。
  Future<void> _showAllVersionsDialog(
    String title,
    List<RemoteVersion> allItems,
    String Function(int index, RemoteVersion v) tagOf,
  ) async {
    final chosen = await showDialog<RemoteVersion>(
      context: context,
      builder: (_) => _VersionListDialog(
        title: title,
        allItems: allItems,
        tagOf: tagOf,
        selectedId: _picked?.id,
      ),
    );
    if (chosen != null && mounted) _selectVersion(chosen);
  }

  Widget _miniTag(McColors c, String text, {bool primary = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 3),
      decoration: BoxDecoration(
        color: primary ? c.grassSoft : c.card2,
        borderRadius: BorderRadius.circular(10),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 9,
          fontWeight: FontWeight.w600,
          color: primary ? c.grassDeep : c.text2,
        ),
        maxLines: 1,
        softWrap: false,
      ),
    );
  }

  Widget _versionRow(McColors c, RemoteVersion v, String tag) {
    final selected = _picked?.id == v.id;
    final primary = tag == '最新发布' || tag == '热门';
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: Material(
        color: selected
            ? c.grassSoft.withValues(alpha: 0.55)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          key: Key('vanilla_version_row_${v.id}'),
          borderRadius: BorderRadius.circular(8),
          onTap: _busy || _loaderBusy ? null : () => _selectVersion(v),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    v.id,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                      color: c.text,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (formatReleaseDate(v.releaseTime).isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: c.card2,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      formatReleaseDate(v.releaseTime),
                      style: TextStyle(fontSize: 9.5, color: c.muted),
                    ),
                  ),
                const SizedBox(width: 6),
                SizedBox(
                  width: 58,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: _miniTag(c, tag, primary: primary),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _infoBox(
    McColors c, {
    required String label,
    required String title,
    required String subtitle,
    Widget? trailing,
    VoidCallback? onTap,
  }) {
    final content = Container(
      padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.line2),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: TextStyle(fontSize: 10.5, color: c.muted)),
                const SizedBox(height: 3),
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                    color: c.text,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: TextStyle(fontSize: 10.5, color: c.muted),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          if (trailing != null) ...[const SizedBox(width: 8), trailing],
        ],
      ),
    );
    if (onTap == null) return content;
    return Material(
      color: Colors.transparent,
      borderRadius: BorderRadius.circular(10),
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: content,
      ),
    );
  }

  Widget _loaderChip(
    McColors c,
    String label,
    bool selected,
    VoidCallback? onTap,
  ) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
        decoration: BoxDecoration(
          color: selected ? c.grassSoft : c.card,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: selected ? c.grass : c.line2),
        ),
        child: Text(
          label,
          style: TextStyle(
            fontSize: 11.5,
            fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
            color: selected ? c.grassDeep : c.text2,
          ),
        ),
      ),
    );
  }

  String _versionTypeLabel(RemoteVersion v) {
    final g = vanillaGroupOf(v);
    if (g == VanillaGroup.release) return '正式版';
    if (g == VanillaGroup.aprilFools) return '愚人节版';
    if (g == VanillaGroup.ancient) return '经典版本';
    return (v.id.contains('pre') || v.id.contains('rc')) ? '预览版' : '快照';
  }

  String _selectedVersionLabel(RemoteVersion v) {
    final latest = latestReleaseAndSnapshot(_versions).$1;
    if (latest != null && latest.id == v.id) return '最新正式版';
    return _versionTypeLabel(v);
  }

  Widget _installCard(McColors c, RemoteVersion? picked) {
    final working = _busy || _loaderBusy;
    final kind = _loaderKind;
    final suffix = _optifineSelected
        ? ' · OptiFine'
        : kind != null
        ? ' · ${_loaderLabel(kind)}'
        : '';
    String loaderTitle;
    String loaderSubtitle;
    String? loaderStatus;
    if (_optifineSelected) {
      loaderTitle = 'OptiFine · 本地安装器';
      loaderSubtitle = '安装时选择从 optifine.net 下载的 installer';
    } else if (kind == null) {
      loaderTitle = '纯原版 · 无需加载器';
      loaderSubtitle = '直接下载 Minecraft 原版客户端与资源文件';
    } else {
      final hint = _loaderHints[kind];
      final resolved = _loaderVersion.isNotEmpty
          ? _loaderVersion
          : (hint != null && hint.isNotEmpty && hint != '…' ? hint : '');
      loaderTitle =
          '${_loaderLabel(kind)} Loader ${resolved.isEmpty ? '自动推荐' : resolved}';
      loaderSubtitle = '加载器版本与游戏版本将一起校验';
      loaderStatus = _loaderStatusText(kind);
    }
    final sourceTitle = _useMirror ? 'BMCLAPI 国内镜像' : 'Mojang 官方源';
    final sourceSubtitle = _useMirror
        ? '官方 Mojang 源可随时切换'
        : 'BMCLAPI 国内镜像可随时切换';
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 18),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '安装新游戏',
            style: TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w800,
              color: c.text,
            ),
          ),
          const SizedBox(height: 3),
          Text(
            '选择版本与加载器后一次完成下载。',
            style: TextStyle(fontSize: 11, color: c.muted),
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.fromLTRB(12, 9, 12, 9),
            decoration: BoxDecoration(
              color: c.card,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.line2),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '选中的游戏版本',
                  style: TextStyle(fontSize: 10.5, color: c.muted),
                ),
                const SizedBox(height: 3),
                Text(
                  picked == null
                      ? '正在获取版本清单…'
                      : 'Minecraft ${picked.id} · ${_selectedVersionLabel(picked)}',
                  style: TextStyle(
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                    color: c.text,
                  ),
                ),
                const SizedBox(height: 3),
                Text(
                  '也可以从左侧选择任意正式版、快照或愚人节版本',
                  style: TextStyle(fontSize: 10.5, color: c.muted),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Text(
            '加载器（可不选）',
            style: TextStyle(
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
              color: c.text2,
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 7,
            runSpacing: 7,
            children: [
              _loaderChip(
                c,
                'Fabric',
                kind == ModLoaderKind.fabric && !_optifineSelected,
                working ? null : () => _chooseLoader(ModLoaderKind.fabric),
              ),
              _loaderChip(
                c,
                'Forge',
                kind == ModLoaderKind.forge && !_optifineSelected,
                working ? null : () => _chooseLoader(ModLoaderKind.forge),
              ),
              _loaderChip(
                c,
                'NeoForge',
                kind == ModLoaderKind.neoForge && !_optifineSelected,
                working ? null : () => _chooseLoader(ModLoaderKind.neoForge),
              ),
              _loaderChip(
                c,
                'OptiFine',
                _optifineSelected,
                working ? null : _selectOptiFine,
              ),
              _loaderChip(
                c,
                '纯原版',
                kind == null && !_optifineSelected,
                working ? null : _selectPure,
              ),
            ],
          ),
          if (_optifineSelected)
            Align(
              alignment: Alignment.centerRight,
              child: TextButton.icon(
                onPressed: working ? null : _openOptiFineSite,
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 28),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                ),
                icon: Icon(Icons.open_in_new, size: 13, color: c.diamond),
                label: Text(
                  '打开 OptiFine 官网下载 installer ↗',
                  style: TextStyle(fontSize: 10.5, color: c.diamond),
                ),
              ),
            ),
          const SizedBox(height: 10),
          _infoBox(
            c,
            label: '加载器版本',
            title: loaderTitle,
            subtitle: loaderSubtitle,
            trailing: loaderStatus == null
                ? null
                : Text(
                    loaderStatus,
                    style: TextStyle(
                      fontSize: 10.5,
                      fontWeight: FontWeight.w600,
                      color: c.grassDeep,
                    ),
                  ),
          ),
          const SizedBox(height: 10),
          _infoBox(
            c,
            label: '下载源',
            title: sourceTitle,
            subtitle: sourceSubtitle,
            trailing: Icon(Icons.swap_horiz, size: 17, color: c.text2),
            onTap: working ? null : () => _toggleMirror(!_useMirror),
          ),
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.fromLTRB(12, 7, 4, 7),
            decoration: BoxDecoration(
              color: c.card2,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: c.line2),
            ),
            child: Row(
              children: [
                Icon(Icons.folder_outlined, size: 16, color: c.text2),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    '$_mcDir${Platform.pathSeparator}versions',
                    style: TextStyle(fontSize: 11, color: c.text2),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                TextButton(
                  onPressed: working ? null : _chooseDir,
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 30),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    padding: const EdgeInsets.symmetric(horizontal: 10),
                  ),
                  child: const Text('更改', style: TextStyle(fontSize: 11.5)),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '游戏会直接登记到版本管理；Java 缺失时安装后会给出下载入口。',
            style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.45),
          ),
          const SizedBox(height: 12),
          if (working)
            Row(
              children: [
                TextButton.icon(
                  onPressed: () {
                    final sess = _activeSession;
                    if (sess != null) {
                      DownloadManager.instance.cancelAll(sess);
                    }
                    setState(() => _cancelRequested = true);
                  },
                  icon: const Icon(Icons.cancel_outlined, size: 15),
                  label: const Text('取消安装'),
                ),
                if (_activeSession != null &&
                    DownloadManager.instance.sessionPausable(_activeSession!))
                  DownloadPauseButton(
                    session: _activeSession!,
                    manager: DownloadManager.instance,
                    fontSize: 12,
                  ),
              ],
            ),
          SizedBox(
            height: 46,
            child: FilledButton.icon(
              onPressed: working || picked == null ? null : _startDownload,
              style: FilledButton.styleFrom(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              icon: Icon(
                working
                    ? Icons.hourglass_top_outlined
                    : Icons.download_outlined,
                size: 18,
              ),
              label: Text(
                working
                    ? '下载中…'
                    : picked == null
                    ? '下载并安装'
                    : '下载并安装 ${picked.id}$suffix',
                style: const TextStyle(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  void _selectVersion(RemoteVersion v) {
    if (_busy || _loaderBusy) return;
    final changed = _picked?.id != v.id;
    setState(() {
      _picked = v;
      if (changed) {
        _loaderHints.clear();
        _loaderVersion = '';
        _status = '';
        _progress = null;
      }
    });
    if (changed) _ensureProbe(v);
  }

  void _ensureProbe(RemoteVersion v) {
    if (!widget.probeLoaders || _probedId == v.id) return;
    _probedId = v.id;
    _probeLoaderHints(v);
  }

  /// 进页面就先把 Forge / NeoForge 的推荐版本解析出来；解析失败只把状态
  /// 落回空串，不打扰用户。
  Future<void> _probeLoaderHints(RemoteVersion v) async {
    for (final kind in const [ModLoaderKind.forge, ModLoaderKind.neoForge]) {
      if (!mounted) return;
      setState(() => _loaderHints[kind] = '…');
      try {
        final ver = await resolveLoaderVersion(kind, v.id);
        if (!mounted || _picked?.id != v.id) return;
        setState(() => _loaderHints[kind] = ver ?? '');
      } catch (_) {
        if (!mounted || _picked?.id != v.id) return;
        setState(() => _loaderHints[kind] = '');
      }
    }
  }

  String _loaderLabel(ModLoaderKind k) => switch (k) {
    ModLoaderKind.forge => 'Forge',
    ModLoaderKind.neoForge => 'NeoForge',
    ModLoaderKind.fabric => 'Fabric',
    ModLoaderKind.quilt => 'Quilt',
  };

  /// 行尾状态：解析中 / 生成 / 已选版本（PCL 的灰字状态位）。
  String _loaderStatusText(ModLoaderKind kind) {
    if (_loaderKind == kind) {
      return _loaderVersion.isEmpty ? '已选择（自动最新）' : _loaderVersion;
    }
    final hint = _loaderHints[kind];
    if (hint == '…') return '获取中……';
    if (hint != null && hint.isNotEmpty) return hint;
    return '可以添加';
  }

  /// 点选加载器（再点一次回到纯原版）。
  void _chooseLoader(ModLoaderKind kind) {
    setState(() {
      _optifineSelected = false;
      if (_loaderKind == kind) {
        _loaderKind = null;
        _loaderVersion = '';
        return;
      }
      _loaderKind = kind;
      final hint = _loaderHints[kind];
      _loaderVersion = (hint != null && hint.isNotEmpty && hint != '…')
          ? hint
          : '';
    });
  }

  void _selectOptiFine() {
    setState(() {
      _optifineSelected = !_optifineSelected;
      if (_optifineSelected) {
        _loaderKind = null;
        _loaderVersion = '';
      }
    });
  }

  void _selectPure() {
    setState(() {
      _optifineSelected = false;
      _loaderKind = null;
      _loaderVersion = '';
    });
  }

  Future<void> _startDownload() async {
    final v = _picked;
    if (v == null) return;
    if (_optifineSelected) {
      await _installOptiFine();
      return;
    }
    final kind = _loaderKind;
    if (kind == null) {
      await _install(v);
      return;
    }
    // 有选加载器：先装原版，成功后自动接着装加载器（一次点完）。
    await _install(v, thenLoader: kind);
  }
}

/// 单个分组的全部版本清单弹窗，自管搜索框控制器生命周期。
class _VersionListDialog extends StatefulWidget {
  const _VersionListDialog({
    required this.title,
    required this.allItems,
    required this.tagOf,
    this.selectedId,
  });

  final String title;
  final List<RemoteVersion> allItems;
  final String Function(int index, RemoteVersion v) tagOf;
  final String? selectedId;

  @override
  State<_VersionListDialog> createState() => _VersionListDialogState();
}

class _VersionListDialogState extends State<_VersionListDialog> {
  final TextEditingController _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final q = _search.text.trim().toLowerCase();
    final indexed = [
      for (var i = 0; i < widget.allItems.length; i++) (i, widget.allItems[i]),
    ];
    final shown = q.isEmpty
        ? indexed
        : indexed
            .where((e) => e.$2.id.toLowerCase().contains(q))
            .toList();
    return Dialog(
      key: const Key('vanilla_all_versions_dialog'),
      backgroundColor: c.card,
      insetPadding: const EdgeInsets.all(28),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560, maxHeight: 660),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(18, 14, 12, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${widget.title} · 共 ${widget.allItems.length} 个',
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: c.text,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    icon: Icon(Icons.close, size: 18, color: c.text2),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              TextField(
                key: const Key('vanilla_all_versions_search'),
                controller: _search,
                onChanged: (_) => setState(() {}),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: '搜索版本号，例如 1.20.1 / 24w14a',
                  prefixIcon: const Icon(Icons.search, size: 17),
                  suffixIcon: q.isEmpty
                      ? null
                      : IconButton(
                          tooltip: '清空搜索',
                          icon: const Icon(Icons.clear, size: 16),
                          onPressed: () {
                            _search.clear();
                            setState(() {});
                          },
                        ),
                ),
              ),
              const SizedBox(height: 8),
              Padding(
                padding: const EdgeInsets.only(left: 2, bottom: 4),
                child: Text(
                  q.isEmpty
                      ? '按清单顺序排列，可滚动查看全部'
                      : '匹配 ${shown.length} 个版本',
                  style: TextStyle(fontSize: 10.5, color: c.muted),
                ),
              ),
              Expanded(
                child: shown.isEmpty
                    ? Center(
                        child: Text(
                          '没有匹配的版本',
                          style: TextStyle(fontSize: 12, color: c.muted),
                        ),
                      )
                    : ListView.builder(
                        primary: false,
                        itemCount: shown.length,
                        itemBuilder: (_, i) {
                          final (origIndex, v) = shown[i];
                          return _row(
                            c,
                            v,
                            widget.tagOf(origIndex, v),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _row(McColors c, RemoteVersion v, String tag) {
    final selected = widget.selectedId == v.id;
    final primary = tag == '最新发布' || tag == '热门';
    return Padding(
      padding: const EdgeInsets.only(bottom: 3),
      child: Material(
        color: selected
            ? c.grassSoft.withValues(alpha: 0.55)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(8),
        child: InkWell(
          key: Key('vanilla_dialog_version_row_${v.id}'),
          borderRadius: BorderRadius.circular(8),
          onTap: () => Navigator.of(context).pop(v),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    v.id,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                      color: c.text,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (formatReleaseDate(v.releaseTime).isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 7,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: c.card2,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      formatReleaseDate(v.releaseTime),
                      style: TextStyle(fontSize: 9.5, color: c.muted),
                    ),
                  ),
                const SizedBox(width: 6),
                SizedBox(
                  width: 58,
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 3,
                      ),
                      decoration: BoxDecoration(
                        color: primary ? c.grassSoft : c.card2,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Text(
                        tag,
                        style: TextStyle(
                          fontSize: 9,
                          fontWeight: FontWeight.w600,
                          color: primary ? c.grassDeep : c.text2,
                        ),
                        maxLines: 1,
                        softWrap: false,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
