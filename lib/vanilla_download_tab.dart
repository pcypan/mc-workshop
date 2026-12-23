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
import 'ui/widgets.dart';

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

  /// Forge/NeoForge 推荐版本解析结果：null = 还没解析，'…' = 解析中，
  /// 空串 = 没查到，其它 = 推荐版本号（直接显示在行尾，PCL 同款）。
  final Map<ModLoaderKind, String> _loaderHints = {};

  @override
  void dispose() {
    super.dispose();
  }

  /// 四组展开状态：默认展开正式版与预览版。
  final Map<VanillaGroup, bool> _expanded = {
    VanillaGroup.release: true,
    VanillaGroup.snapshot: true,
    VanillaGroup.ancient: false,
    VanillaGroup.aprilFools: false,
  };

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
      });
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
      if (mounted && context.mounted) Navigator.pop(context);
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
      if (mounted && context.mounted) {
        Navigator.pop(context);
      }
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
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 18, 24, 18),
      child: picked == null
          ? _buildVersionList(c)
          : _buildLoaderPage(c, picked),
    );
  }

  // ===== 阶段 A：版本列表（PCL「下载 → 游戏」） =====

  Widget _buildVersionList(McColors c) {
    final grouped = groupVanillaVersions(_versions);
    final (latestRelease, latestSnapshot) = latestReleaseAndSnapshot(_versions);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const McSectionLabel('原版游戏'),
            const Spacer(),
            Tooltip(
              message: '切换下载源后会自动重新获取清单',
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.swap_horiz_outlined, size: 14, color: c.muted),
                  const SizedBox(width: 4),
                  Text('镜像', style: TextStyle(fontSize: 11.5, color: c.text2)),
                  SizedBox(
                    width: 40,
                    height: 28,
                    child: Switch(
                      value: _useMirror,
                      onChanged: _busy ? null : _toggleMirror,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            OutlinedButton.icon(
              onPressed: _loading || _busy
                  ? null
                  : () => _loadVersions(force: true),
              icon: const Icon(Icons.refresh, size: 16),
              label: Text(_loading ? '获取中…' : '刷新列表'),
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(
          children: [
            Expanded(
              child: Text(
                '游戏目录：$_mcDir',
                style: TextStyle(fontSize: 11, color: c.muted),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            TextButton.icon(
              onPressed: _busy ? null : _chooseDir,
              icon: const Icon(Icons.folder_open_outlined, size: 14),
              label: const Text('更改', style: TextStyle(fontSize: 11.5)),
            ),
          ],
        ),
        if (_status.isNotEmpty) ...[
          Text(_status, style: TextStyle(fontSize: 11.5, color: c.text2)),
          if (_progress != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: LinearProgressIndicator(
                value: _progress!.ratio,
                minHeight: 4,
              ),
            ),
          const SizedBox(height: 6),
        ],
        if (_busy)
          Align(
            alignment: Alignment.centerLeft,
            child: Row(
              mainAxisSize: MainAxisSize.min,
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
          ),
        const SizedBox(height: 8),
        Expanded(
          child: _versions.isEmpty && _loadError.isNotEmpty
              ? McEmpty(
                  '版本清单获取失败：$_loadError\n'
                  '检查网络，或到设置里换下载源后点「重试」。',
                  icon: Icons.wifi_off_outlined,
                  child: OutlinedButton.icon(
                    onPressed: () => _loadVersions(force: true),
                    icon: const Icon(Icons.refresh, size: 14),
                    label: const Text('重试', style: TextStyle(fontSize: 11)),
                  ),
                )
              : ListView(
                  children: [
                    // 固定结构：最新版本卡 + 四个分组卡始终在，
                    // 数据没到就用占位行，版面不跳、不出现整屏转圈。
                    _latestCard(
                      c,
                      latestRelease,
                      latestSnapshot,
                      pending: _versions.isEmpty,
                    ),
                    const SizedBox(height: 10),
                    for (final g in VanillaGroup.values)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: _groupCard(c, g, grouped[g] ?? const []),
                      ),
                  ],
                ),
        ),
      ],
    );
  }

  /// 方块图标：正式版用草方块色，预览版用命令方块色（PCL 列表左侧同款位）。
  Widget _mcIconBox(McColors c, {bool snapshot = false, double size = 34}) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: snapshot ? c.gold.withValues(alpha: 0.16) : c.grassSoft,
        borderRadius: BorderRadius.circular(6),
      ),
      child: Icon(
        snapshot ? Icons.auto_awesome_mosaic_outlined : Icons.terrain_outlined,
        size: size * 0.6,
        color: snapshot ? c.gold : c.grass,
      ),
    );
  }

  Widget _latestCard(
    McColors c,
    RemoteVersion? release,
    RemoteVersion? snapshot, {
    bool pending = false,
  }) {
    return McCardBox(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '最新版本',
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: c.text,
            ),
          ),
          const SizedBox(height: 6),
          if (release != null)
            _latestRow(c, release, '最新正式版', false)
          else if (pending)
            _placeholderRow(c, '正在获取最新正式版…'),
          if (snapshot != null)
            _latestRow(c, snapshot, '最新预览版', true)
          else if (pending)
            _placeholderRow(c, '正在获取最新预览版…'),
        ],
      ),
    );
  }

  /// 数据未到时的占位行：保持行高与真实行一致，列表不会因为数据到了就跳动。
  Widget _placeholderRow(McColors c, String text) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: c.card2,
              borderRadius: BorderRadius.circular(6),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(text, style: TextStyle(fontSize: 11.5, color: c.muted)),
          ),
          const SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ],
      ),
    );
  }

  Widget _latestRow(McColors c, RemoteVersion v, String tag, bool snapshot) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: _busy ? null : () => _openLoaderPage(v),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          children: [
            _mcIconBox(c, snapshot: snapshot),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    v.id,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: c.text,
                    ),
                  ),
                  Text(
                    '$tag，发布于 ${formatReleaseDate(v.releaseTime)}',
                    style: TextStyle(fontSize: 10.5, color: c.muted),
                  ),
                ],
              ),
            ),
            Icon(Icons.chevron_right, size: 18, color: c.muted),
          ],
        ),
      ),
    );
  }

  /// 分组折叠卡：整行可点，右侧箭头指示展开状态（PCL 下载页同款）。
  Widget _groupCard(McColors c, VanillaGroup g, List<RemoteVersion> list) {
    final open = _expanded[g] ?? false;
    return McCardBox(
      padding: const EdgeInsets.fromLTRB(14, 2, 10, 2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () => setState(() => _expanded[g] = !open),
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Row(
                children: [
                  Text(
                    g.label,
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: c.text,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _versions.isEmpty ? '获取中…' : '${list.length} 个版本',
                    style: TextStyle(fontSize: 10.5, color: c.muted),
                  ),
                  const Spacer(),
                  Icon(
                    open ? Icons.expand_less : Icons.expand_more,
                    size: 20,
                    color: c.muted,
                  ),
                ],
              ),
            ),
          ),
          if (open)
            if (list.isEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 12, left: 2),
                child: Text(
                  _versions.isEmpty ? '正在获取版本清单…' : '暂无该类型版本',
                  style: TextStyle(fontSize: 11, color: c.muted),
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Column(
                  children: [for (final v in list) _versionRow(c, v)],
                ),
              ),
        ],
      ),
    );
  }

  Widget _versionRow(McColors c, RemoteVersion v) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: _busy ? null : () => _openLoaderPage(v),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(2, 7, 2, 7),
        child: Row(
          children: [
            Expanded(
              child: Text(
                v.id,
                style: TextStyle(fontSize: 12, color: c.text2),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Text(
              formatReleaseDate(v.releaseTime),
              style: TextStyle(fontSize: 10.5, color: c.muted),
            ),
            const SizedBox(width: 4),
            Icon(Icons.chevron_right, size: 16, color: c.muted),
          ],
        ),
      ),
    );
  }

  // ===== 阶段 B：给选中版本挑加载器（PCL「安装加载器」页） =====

  void _openLoaderPage(RemoteVersion v) {
    setState(() {
      _picked = v;
      _loaderKind = null;
      _loaderVersion = '';
      _loaderHints.clear();
      _status = '';
      _progress = null;
    });
    if (widget.probeLoaders) _probeLoaderHints(v);
  }

  void _closeLoaderPage() {
    setState(() {
      _picked = null;
      _loaderKind = null;
      _loaderVersion = '';
      _loaderHints.clear();
    });
  }

  /// 进页面就先把 Forge / NeoForge 的推荐版本解析出来，行尾直接显示版本号；
  /// 解析失败只把状态落回「可以添加」，不打扰用户。
  Future<void> _probeLoaderHints(RemoteVersion v) async {
    for (final kind in const [ModLoaderKind.forge, ModLoaderKind.neoForge]) {
      if (!mounted) return;
      setState(() => _loaderHints[kind] = '…');
      try {
        final ver = await resolveLoaderVersion(kind, v.id);
        if (!mounted) return;
        setState(() => _loaderHints[kind] = ver ?? '');
      } catch (_) {
        if (!mounted) return;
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

  Widget _buildLoaderPage(McColors c, RemoteVersion v) {
    final snapshot = v.type != 'release';
    final working = _busy || _loaderBusy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            IconButton(
              tooltip: '返回版本列表',
              onPressed: working ? null : _closeLoaderPage,
              icon: const Icon(Icons.arrow_back, size: 20),
            ),
            const SizedBox(width: 2),
            _mcIconBox(c, snapshot: snapshot, size: 38),
            const SizedBox(width: 10),
            Expanded(
              child: Container(
                height: 42,
                alignment: Alignment.centerLeft,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: c.card,
                  border: Border.all(color: c.line),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  v.id,
                  style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: c.text,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '安装到 ${_mcDir.split(Platform.pathSeparator).last}'
              '${Platform.pathSeparator}versions',
              style: TextStyle(fontSize: 11, color: c.muted),
            ),
          ],
        ),
        const SizedBox(height: 14),
        if (_status.isNotEmpty) ...[
          Text(_status, style: TextStyle(fontSize: 11.5, color: c.text2)),
          if (_progress != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: LinearProgressIndicator(
                value: _progress!.ratio,
                minHeight: 4,
              ),
            ),
          const SizedBox(height: 8),
        ],
        for (final kind in const [
          ModLoaderKind.forge,
          ModLoaderKind.neoForge,
          ModLoaderKind.fabric,
        ])
          _loaderRow(c, kind),
        _optifineRow(c),
        const SizedBox(height: 4),
        Text(
          '加载器可不选，直接「开始下载」装纯原版；Forge/NeoForge 需要本机 Java 8+，'
          '安装耗时 1–3 分钟。',
          style: TextStyle(fontSize: 11, color: c.muted, height: 1.6),
        ),
        const Spacer(),
        Center(
          child: SizedBox(
            width: 220,
            height: 44,
            child: FilledButton.icon(
              onPressed: working ? null : _startDownload,
              icon: Icon(
                working
                    ? Icons.hourglass_top_outlined
                    : Icons.download_outlined,
                size: 18,
              ),
              label: Text(
                working ? '下载中…' : '开始下载',
                style: const TextStyle(fontSize: 13.5),
              ),
              style: FilledButton.styleFrom(shape: const StadiumBorder()),
            ),
          ),
        ),
        if (working &&
            _activeSession != null &&
            DownloadManager.instance.sessionPausable(_activeSession!))
          Center(
            child: DownloadPauseButton(
              session: _activeSession!,
              manager: DownloadManager.instance,
              fontSize: 12,
            ),
          ),
        const SizedBox(height: 10),
      ],
    );
  }

  /// 行尾状态：解析中 / 可添加 / 已选版本（PCL 的灰字状态位）。
  String _loaderStatusText(ModLoaderKind kind) {
    if (_loaderKind == kind) {
      return _loaderVersion.isEmpty ? '已选择（自动最新）' : _loaderVersion;
    }
    final hint = _loaderHints[kind];
    if (hint == '…') return '获取中……';
    if (hint != null && hint.isNotEmpty) return hint;
    return '可以添加';
  }

  Widget _loaderRow(McColors c, ModLoaderKind kind) {
    final selected = _loaderKind == kind;
    final working = _busy || _loaderBusy;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: McCardBox(
        padding: EdgeInsets.zero,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: working ? null : () => _chooseLoader(kind),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
            child: Row(
              children: [
                Text(
                  _loaderLabel(kind),
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: c.text,
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Text(
                    _loaderStatusText(kind),
                    style: TextStyle(
                      fontSize: 11.5,
                      color: selected ? c.grassDeep : c.muted,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                Icon(
                  selected ? Icons.check_circle : Icons.chevron_right,
                  size: 18,
                  color: selected ? c.grass : c.muted,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// OptiFine 与其它加载器不同：官方不提供稳定直链，点行直接选本地 installer。
  Widget _optifineRow(McColors c) {
    final working = _busy || _loaderBusy;
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: McCardBox(
        padding: EdgeInsets.zero,
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: working ? null : _installOptiFine,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 15),
            child: Row(
              children: [
                Text(
                  'OptiFine',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: c.text,
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Text(
                    '可选，点这里选本地 installer',
                    style: TextStyle(fontSize: 11.5, color: c.muted),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  tooltip: '打开 OptiFine 官网下载 installer',
                  onPressed: working ? null : _openOptiFineSite,
                  icon: const Icon(Icons.open_in_new, size: 15),
                  visualDensity: VisualDensity.compact,
                ),
                Icon(Icons.chevron_right, size: 18, color: c.muted),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 点行 = 选中该加载器（再点一次取消）。Forge/NeoForge 用已解析的推荐版本，
  /// 没解析出来就留空，交给安装函数自己挑最新。
  void _chooseLoader(ModLoaderKind kind) {
    setState(() {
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

  Future<void> _startDownload() async {
    final v = _picked;
    if (v == null) return;
    final kind = _loaderKind;
    if (kind == null) {
      await _install(v);
      return;
    }
    // 有选加载器：先装原版，成功后自动接着装加载器（一次点完）。
    await _install(v, thenLoader: kind);
  }
}
