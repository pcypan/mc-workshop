/// 整合包安装卡片：本地选包 / 汉化产物带入 → 选安装目录 → 装 mods+overrides。
///
/// 现在由主界面以**弹窗**承载（游戏中心「安装整合包」、资源下载里选中的
/// mrpack、汉化页「去安装」三处共用），不再常驻「资源下载 → 整合包」页，
/// 免得每次点安装都要先等那一页的搜索/热门列表加载。
library;

import 'dart:convert';
import 'dart:io';

import 'package:desktop_drop/desktop_drop.dart';
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import 'core/app_config.dart';
import 'core/modpack.dart' show safeModpackTarget;
import 'core/modpack_resources.dart' show CfLinkCache;
import 'core/workshop_apply.dart'
    show applyWorkshopPackAsFolderInIsolate, kOwnPackPrefixes;
import 'launcher/download_manager.dart' show DownloadManager;
import 'launcher/download_registry.dart' show DownloadSession;
import 'launcher/downloader.dart' show DownloadSource, DownloadTaskProgress;
import 'launcher/game_root_discovery.dart';
import 'launcher/java_runtime.dart';
import 'launcher/launcher_store.dart';
import 'launcher/mod_center.dart' show ModpackMissingFile;
import 'launcher/modpack_saves_probe.dart';
import 'launcher/selfcontained_modpack.dart';
import 'ui/download_session_cards.dart' show DownloadSessionCards;
import 'ui/theme.dart';
import 'ui/widgets.dart';

class ModpackInstallCard extends StatefulWidget {
  final McColors c;
  final LauncherStore store;
  final String dataDir;
  final AppConfig cfg;

  /// 本机 Java 列表，仅用于给整包安装挑一个可跑安装器的 Java；
  /// 为空时退回 store 里配置的路径。
  final List<JavaInfo> javas;

  final void Function(String) onLog;
  final void Function(String) onWarn;
  final VoidCallback onInstalled;

  /// 安装成功回调 (安装目录, 包名)，宿主负责登记进版本管理。
  final void Function(String dir, String name)? onModpackInstalled;

  /// 外部带入的待安装包（整合包汉化产物、资源下载里选中的 mrpack）；
  /// 变化时自动填进待安装区。
  final String? pendingModpackPath;

  /// 打开「汉化工具 → 整合包汉化」的入口，可为空。
  final VoidCallback? onOpenModpackCenter;

  /// 安装/补下开始与结束时通知宿主（弹窗用它在忙时拦截关闭，避免后台
  /// 孤儿安装和重复点安装并发写同一目录）。
  final ValueChanged<bool>? onBusyChanged;

  const ModpackInstallCard({
    super.key,
    required this.c,
    required this.store,
    required this.dataDir,
    required this.cfg,
    required this.onLog,
    required this.onWarn,
    required this.onInstalled,
    this.javas = const <JavaInfo>[],
    this.onModpackInstalled,
    this.pendingModpackPath,
    this.onOpenModpackCenter,
    this.onBusyChanged,
  });

  @override
  State<ModpackInstallCard> createState() => _ModpackInstallCardState();
}

class _ModpackInstallCardState extends State<ModpackInstallCard> {
  bool _modpackBusy = false;
  DownloadSession? _modpackSession;
  bool _modpackCancel = false;
  String _modpackMsg = '';

  /// 上次安装缺失的文件清单：装完明确列出缺了什么，并提供重试入口。
  List<ModpackMissingFile> _lastMissing = const [];
  String _lastPackPath = '';

  /// 当前选中的整合包（本地选择或外部带入）。选中后先停在确认卡片，
  /// 点「安装整合包」才开始装；可点「清除」回到未选择状态。
  String _selectedModpackPath = '';

  /// 用户勾选：连 optional / required=false 的 Mod 一起装（PCL 默认不装）。
  bool _includeOptionalMods = false;

  /// 仅补下完成的中间态：记下包路径与目标目录，重启应用后仍可「继续安装」。
  Map<String, dynamic>? _fetchPending;

  /// 整合包安装目录（卡片内自选，空 = 用设置页/默认安装路径）。
  String _modpackInstallDir = '';

  /// 拖拽悬停中：整张卡片描边高亮，提示「松手即选中」。
  bool _over = false;

  /// 安装前探测到的「已有游戏根存档」。非空时弹三选一，记住用户选择；
  /// 真正的复制等安装完成、包根存在后由用户点提示里的按钮触发（B 版）。
  ExistingGameData? _pendingSaves;

  /// 装前探测到存档时用户的选择：'copy'（带上存档）/ 'skip'（跳过，默认）。
  /// 默认跳过：上级 .minecraft 的存档可能属于别的 MC 版本，默认搬入有崩档风险。
  String _savesChoice = 'skip';

  /// 上次安装完成的包根，供「复制存档到包内」按钮使用。
  String _lastInstalledPackRoot = '';
  bool _copyingSaves = false;

  String get _fetchPendingPath =>
      '${widget.dataDir}${Platform.pathSeparator}modpack_fetch_pending.json';

  @override
  void initState() {
    super.initState();
    _modpackInstallDir = widget.cfg.modpackInstallRoot();
    _selectedModpackPath = widget.pendingModpackPath ?? '';
    _loadFetchPending();
  }

  @override
  void didUpdateWidget(covariant ModpackInstallCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = widget.pendingModpackPath ?? '';
    if (next.isNotEmpty && next != oldWidget.pendingModpackPath) {
      setState(() {
        _selectedModpackPath = next;
        _modpackMsg = '';
        _lastMissing = const [];
      });
    }
  }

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

  /// 整合包安装目录：卡片自选 > 设置页/默认安装路径 > 游戏目录兜底。
  String get _effectiveModpackInstallDir {
    final custom = _modpackInstallDir.trim();
    if (custom.isNotEmpty) return custom;
    final root = widget.cfg.modpackInstallRoot();
    return root.isNotEmpty ? root : widget.store.minecraftDir;
  }

  DownloadSource get _source =>
      DownloadSource(useMirror: widget.store.downloadMirror == 'bmclapi');

  JavaInfo? _pickJava() {
    if (widget.javas.isEmpty) return null;
    return widget.javas.firstWhere(
      (j) => j.major >= 17,
      orElse: () => widget.javas.first,
    );
  }

  Future<void> _pickModpackInstallDir() async {
    try {
      final dir = await FilePicker.platform.getDirectoryPath(
        dialogTitle: '选择整合包安装目录',
      );
      if (dir == null || !mounted) return;
      setState(() => _modpackInstallDir = dir);
      // 与新选路径立即持久化，下次打开仍在；选回默认值时存空串，
      // 继续跟随安装目录而不是钉死在这台机器的绝对路径上。
      widget.cfg.modpackInstallDir =
          AppConfig.samePath(dir, AppConfig.modpackInstallDefault()) ? '' : dir;
      widget.cfg.saveConfig();
    } catch (e) {
      widget.onWarn('选择安装目录失败：$e');
    }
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

  /// 接收拖入的整合包。与「选择整合包文件…」同口径：只选中、不自动开装，
  /// 玩家仍可在确认框里核对目标目录，误拖了也能直接清除。
  void _acceptDroppedPack(List<String?> rawPaths) {
    if (_modpackBusy) return;
    final paths = rawPaths
        .whereType<String>()
        .where((p) => p.trim().isNotEmpty)
        .toList();
    if (paths.isEmpty) return;
    final pack = paths.firstWhere((p) {
      final lower = p.toLowerCase();
      return lower.endsWith('.zip') || lower.endsWith('.mrpack');
    }, orElse: () => '');
    if (pack.isEmpty) {
      widget.onWarn('只能拖入 .mrpack 或整合包 .zip（支持单文件，不支持直接拖文件夹）');
      return;
    }
    setState(() {
      _selectedModpackPath = pack;
      _modpackMsg = '';
      _lastMissing = const [];
      _lastPackPath = '';
      _modpackCancel = false;
      _over = false;
    });
    widget.onLog('已接收拖入的整合包：${pack.split(Platform.pathSeparator).last}');
  }

  /// 清除已选整合包，回到「还没选择文件」的状态。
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
    // 安装前探测：installRoot 的父目录（.minecraft）是否已有存档/配置。
    // 只探测、不打扰；三项都空就静默放行。非空在确认框里给用户说明。
    final savesInfo = fetchOnly ? null : probeExistingGameData(mc);
    if (!fetchOnly && savesInfo != null && savesInfo.isEmpty) {
      // 静默放行：不设 _pendingSaves，不弹额外提示。
      _pendingSaves = null;
    } else if (savesInfo != null) {
      // 探测到非空：记住结果给确认框展示，默认跳过（版本不兼容风险）。
      // 用户可在确认框选「带上存档」让装完自动复制。
      _pendingSaves = savesInfo;
      _savesChoice = 'skip';
    }

    // 只有「汉化包 + 同名原版实例已存在」才提示覆盖关系：只装汉化版或目标
    // 实例本来就是汉化版时不打扰。
    var willOverwriteOriginal = false;
    if (!fetchOnly && path.split(Platform.pathSeparator).last.contains('汉化')) {
      try {
        final req = await readPackRequirementInIsolate(path);
        final target = safeModpackTarget(mc, safePackFolderName(req.name));
        if (target != null && Directory(target).existsSync()) {
          final sep = Platform.pathSeparator;
          final localizedMarker =
              '$target${sep}resourcepacks${sep}mcworkshop_zh';
          willOverwriteOriginal = !Directory(localizedMarker).existsSync();
        }
      } catch (_) {
        // 读取失败时宁可不提示，不阻塞安装流程。
      }
    }
    if (!mounted) return;

    if (!skipConfirm) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (d) => StatefulBuilder(
          builder: (ctx, setS) => AlertDialog(
            title: Text(fetchOnly ? '仅补下整合包文件' : '确认安装整合包'),
            content: SizedBox(
              width: 460,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      fetchOnly
                          ? '将只下载\n$path\n\n的 Mod 与配置文件到：\n'
                                '$mc${Platform.pathSeparator}<整合包名>\n\n'
                                '不安装游戏本体与加载器；下载完点「继续安装」复用这些文件。'
                          : '将把\n$path\n\n安装到：\n'
                                '$mc${Platform.pathSeparator}<整合包名>\n\n'
                                '会在该目录下创建与整合包同名的独立文件夹，自动准备对应的游戏版本'
                                '（优先用整合包自带 / 本地同版本，否则下载原版+加载器），'
                                '装完即可在版本管理中启动。请确认目标目录无误。',
                    ),
                    // 汉化重打包产物（默认文件名带 `_汉化`）内部 manifest 的 name
                    // 仍是原整合包名；仅当同名原版实例已经存在、会被原地覆盖时
                    // 提示一次，避免用户以为「没生成汉化实例」。
                    if (willOverwriteOriginal) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(9),
                        decoration: BoxDecoration(
                          color: widget.c.gold.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: widget.c.gold.withValues(alpha: 0.35),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  Icons.info_outline,
                                  size: 14,
                                  color: widget.c.gold,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  '将把原版覆盖成汉化版',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: widget.c.gold,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '检测到已安装同名原版实例：直接安装汉化版会复用原版实例目录，'
                              '把原版覆盖成汉化版（体验上不影响）。\n\n'
                              '想保留原版、单独使用汉化版：请先修改包内 manifest.json 里的 '
                              'name（整合包名称）字段后再安装，否则仍会复用原版实例目录。',
                              style: TextStyle(
                                fontSize: 11,
                                color: widget.c.text2,
                                height: 1.5,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    // 已有存档：三选一（A 版）。默认跳过——上级存档可能属于
                    // 别的 MC 版本，默认搬入有崩档风险。
                    if (!fetchOnly &&
                        _pendingSaves != null &&
                        !_pendingSaves!.isEmpty) ...[
                      const SizedBox(height: 12),
                      Container(
                        padding: const EdgeInsets.all(9),
                        decoration: BoxDecoration(
                          color: widget.c.gold.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(6),
                          border: Border.all(
                            color: widget.c.gold.withValues(alpha: 0.35),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  Icons.info_outline,
                                  size: 14,
                                  color: widget.c.gold,
                                ),
                                const SizedBox(width: 6),
                                Text(
                                  '检测到已有的游戏数据',
                                  style: TextStyle(
                                    fontSize: 12,
                                    color: widget.c.gold,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Text(
                              '${_pendingSaves!.gameRoot} 下有：${_pendingSaves!.summary}。'
                              '自包含包以包内目录为游戏根，装完启动后默认看不到它们。',
                              style: TextStyle(
                                fontSize: 11,
                                color: widget.c.text2,
                              ),
                            ),
                            const SizedBox(height: 2),
                            RadioGroup<String>(
                              groupValue: _savesChoice,
                              onChanged: (v) =>
                                  setS(() => _savesChoice = v ?? 'skip'),
                              child: Column(
                                children: [
                                  const RadioListTile<String>(
                                    dense: true,
                                    contentPadding: EdgeInsets.zero,
                                    value: 'copy',
                                    title: Text(
                                      '装进包内并带上存档',
                                      style: TextStyle(fontSize: 12),
                                    ),
                                    subtitle: Text(
                                      '装完自动把存档复制进包根，原件保留；可能不兼容其它 MC 版本',
                                      style: TextStyle(fontSize: 10.5),
                                    ),
                                  ),
                                  const RadioListTile<String>(
                                    dense: true,
                                    contentPadding: EdgeInsets.zero,
                                    value: 'skip',
                                    title: Text(
                                      '跳过（默认）',
                                      style: TextStyle(fontSize: 12),
                                    ),
                                    subtitle: Text(
                                      '不动存档；装完仍可点「复制存档到包内」手动搬入',
                                      style: TextStyle(fontSize: 10.5),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.only(left: 4, top: 2),
                              child: Text(
                                '注：直接把包解到游戏根（PCL 式）会改动整套包根约定，本版不支持。',
                                style: TextStyle(
                                  fontSize: 10,
                                  color: widget.c.muted,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                    if (!fetchOnly)
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        value: _includeOptionalMods,
                        onChanged: (v) =>
                            setS(() => _includeOptionalMods = v ?? false),
                        title: const Text(
                          '同时安装可选 Mod',
                          style: TextStyle(fontSize: 12.5),
                        ),
                        subtitle: const Text(
                          '清单标记 optional / required=false 的 Mod，默认不装（PCL 同款）',
                          style: TextStyle(fontSize: 11),
                        ),
                      ),
                  ],
                ),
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
    widget.onBusyChanged?.call(true);
    // PCL 式阶段会话：把「游戏本体 / 加载器 / 整合包文件 / 完成」各阶段
    // 登记成一条独立进度条，下载管理页与卡片内都能实时查看。
    final packName = path.split(Platform.pathSeparator).last;
    final tracker = DownloadManager.instance.startStaged(
      '整合包安装 · $packName',
      stages: const ['游戏本体', '加载器', '整合包文件', '完成'],
    );
    _modpackSession = tracker.session;
    try {
      // 本地游戏根：版本管理的 .minecraft + 游戏库里已收录的各 root，用于
      // 「完全相同版本」复制与依赖校验；加载器小版本不同则自动重新下载。
      //
      // 必须把安装根（mc）自己也列进去：同一页上一键汉化刚把 Minecraft 本体
      // 补下到安装根下（`<安装根>/versions/1.20.1`），安装目标却是
      // `<安装根>/<包名>/`。不把安装根当搜索源的话，刚下好的版本会被判定
      // 「本地没有」，于是整套原版资源再下一遍。
      final roots = <String>{
        mc,
        widget.cfg.modpackInstallRoot(),
        widget.store.minecraftDir,
        for (final e in widget.store.gameLibrary) e.root,
        // 本启动器历史上打开过的 .minecraft（含 PCL / HMCL 迁移来的），
        // 里面的 libraries / assets 可以直接复用。
        ...GameRootDiscovery.rootsFromHistory(
          widget.store.assetIndexCheckedAt.keys,
        ),
      }..removeWhere((r) => r.trim().isEmpty);
      // 再补上扫盘发现的其它启动器游戏根（如 E:\MC\.minecraft）。
      // 命中同 MC 版本时只需补客户端与加载器，不再重下整套原版资源。
      try {
        roots.addAll(
          await GameRootDiscovery.discover(dataDir: widget.cfg.dataDir),
        );
      } catch (_) {
        // 扫盘失败不影响安装，继续按原有搜索根走。
      }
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
            setState(() {
              _modpackMsg = '${p.stage} ${(p.ratio * 100).round()}%';
            });
          }
        },
        onStage: (stage, done, total, msg) {
          tracker.report(DownloadTaskProgress(stage, done, total, msg));
        },
        gate: tracker.gate.gate,
        cancel: () => _modpackCancel || tracker.cancelled,
        onFailures: (n) => widget.onWarn('$n 个整合包文件下载失败，内容可能不完整'),
        onMissing: (missing) {
          if (mounted) setState(() => _lastMissing = missing);
        },
        onOptionalMods: (paths) {
          widget.onWarn(
            '已跳过 ${paths.length} 个可选 Mod（optional / required=false），'
            '如需安装请勾选「同时安装可选 Mod」后重新安装',
          );
        },
        // 与一键汉化页共用同一份直链缓存，重复安装不再查 244 次 API。
        linkCache: CfLinkCache(
          '${widget.cfg.dataDir}${Platform.pathSeparator}cf_link_cache.json',
        ),
        includeOptionalMods: _includeOptionalMods,
        fetchOnly: fetchOnly,
        // 汉化工作目录也加入 Mod 复用来源：一键汉化先下好的整套 Mod
        // 在安装时直接复制，不再重下一遍，也不会覆盖已汉化的 jar。
        dataDir: widget.cfg.dataDir,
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
          _modpackMsg =
              '仅补下完成：${result.name}（${result.fileCount} 个文件）'
              '${_lastMissing.isEmpty ? '' : '，缺 ${_lastMissing.length} 个'}；'
              '点「继续安装」复用已下载文件';
        });
        widget.onLog(
          '整合包 ${result.name} 仅补下 ${result.fileCount} 个文件 → ${result.targetDir}，待继续安装',
        );
      } else {
        _clearFetchPending();
        final hadSaves = _pendingSaves != null && !_pendingSaves!.isEmpty;
        _lastInstalledPackRoot = result.targetDir;
        // 安装收口：包里自带的汉化资源包（本工具产出的 zip）换成文件夹形态
        // 并启用。收益是幂等 + 不再依赖 options.txt 里的 zip 条目；失败只记
        // 日志，不回滚安装，玩家仍可在汉化工坊手动应用。
        final zhNote = await _takeOverBundledLocalizePack(result.targetDir);
        // A 版：用户在确认框选了「带上存档」→ 装完自动复制（幂等：来源一致则不重复搬）。
        var autoCopyNote = '';
        if (hadSaves && _savesChoice == 'copy') {
          final prev = readSavesImportedFrom(result.targetDir);
          if (prev != null && prev == _pendingSaves!.gameRoot) {
            autoCopyNote = '\n存档此前已从该来源搬入，本次跳过重复复制';
          } else {
            final report = await copyGameDataToPack(
              _pendingSaves!.gameRoot,
              result.targetDir,
            );
            if (report.copiedFiles > 0 || report.skippedFiles > 0) {
              markSavesImportedFrom(result.targetDir, _pendingSaves!.gameRoot);
            }
            final mb = (report.copiedBytes / 1024 / 1024).toStringAsFixed(1);
            autoCopyNote = report.ok
                ? '\n已自动带上存档：$mb MB（${report.copiedFiles} 个文件）'
                : '\n存档自动复制有 ${report.errors.length} 项失败（安装不受影响）';
          }
        }
        setState(() {
          // 装完就回到「未选择文件」状态，避免待安装卡片与完成进度条常驻；
          // _lastPackPath 保留，缺文件重试入口仍可用。
          _selectedModpackPath = '';
          _modpackMsg =
              '已安装 ${result.name}：${result.fileCount} 个文件（$srcLabel）'
              '${_lastMissing.isEmpty ? '' : '，缺 ${_lastMissing.length} 个'}'
              '$zhNote'
              '$autoCopyNote'
              '${hadSaves && _savesChoice != 'copy' ? '\n存档在 ${_pendingSaves!.gameRoot}${Platform.pathSeparator}saves，本程序启动看不到，需要的话点下方按钮搬入' : ''}';
        });
        widget.onLog(
          '整合包 ${result.name} 已安装 ${result.fileCount} 个文件 → ${result.targetDir}（$srcLabel）',
        );
        // 登记到版本管理：用带版本的同名子目录，条目才可直接启动。
        widget.onModpackInstalled?.call(result.targetDir, result.name);
        widget.onInstalled();
        // 跳过或未探测到存档：提示可手动搬（手动入口始终保留，作为兜底）。
        if (hadSaves && _savesChoice != 'copy') {
          widget.onWarn(
            '已有存档在 ${_pendingSaves!.gameRoot}${Platform.pathSeparator}saves，'
            '整合包以包内目录为游戏根，启动后看不到。可在安装结果里点「复制存档到包内」手动搬入。',
          );
        }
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
      _modpackSession = null;
      widget.onBusyChanged?.call(false);
      if (mounted) setState(() => _modpackBusy = false);
    }
  }

  /// 安装收口：把包里自带的汉化资源包从 zip 形态换成文件夹形态并启用。
  ///
  /// 只认本工具产出的包（[kOwnPackPrefixes] 前缀），第三方汉化包一律不动；
  /// 只解压 + 改 options.txt，从不碰 `mods/*.jar`，所以不会触发启动器的
  /// 哈希校验（校验清单里没有 `resourcepacks/`）。
  ///
  /// 返回给状态行的一句话；没找到包或失败时返回空串/提示，都不影响安装。
  Future<String> _takeOverBundledLocalizePack(String packRoot) async {
    try {
      final sep = Platform.pathSeparator;
      final rp = Directory('$packRoot${sep}resourcepacks');
      if (!rp.existsSync()) return '';
      File? newest;
      DateTime? newestAt;
      for (final e in rp.listSync(followLinks: false)) {
        if (e is! File) continue;
        final name = e.uri.pathSegments.last;
        final lower = name.toLowerCase();
        if (!lower.endsWith('.zip') || lower.contains('.before_')) continue;
        if (!kOwnPackPrefixes.any(name.startsWith)) continue;
        final at = e.lastModifiedSync();
        if (newestAt == null || at.isAfter(newestAt)) {
          newest = e;
          newestAt = at;
        }
      }
      if (newest == null) return '';
      // 解压 + 整目录重建放后台 isolate，安装收口时不冻结界面。
      final r = await applyWorkshopPackAsFolderInIsolate(
        sourceZip: newest.path,
        instanceDir: packRoot,
      );
      widget.onLog('安装收口：汉化资源包已解压为文件夹并启用（${r.packId}）');
      for (final w in r.warnings) {
        widget.onWarn(w);
      }
      return '\n汉化资源包已解压为文件夹并启用（${r.packId}）';
    } catch (e) {
      widget.onWarn('安装后接管汉化资源包失败（不影响游戏，可在汉化工坊手动应用）：$e');
      return '';
    }
  }

  /// 手动把探测到的已有存档复制进刚装好的包根。
  ///
  /// B 版：只提供按钮，不自动复制。复制失败只提示，不回滚安装——
  /// 存档是附加价值，不该因为搬档失败把已装好的整合包判成失败。
  Future<void> _copySavesNow() async {
    final info = _pendingSaves;
    final packRoot = _lastInstalledPackRoot;
    if (info == null || info.isEmpty || packRoot.trim().isEmpty) return;
    if (!Directory(packRoot).existsSync()) {
      widget.onWarn('目标包目录不存在，无法复制存档：$packRoot');
      return;
    }
    setState(() => _copyingSaves = true);
    try {
      final report = await copyGameDataToPack(info.gameRoot, packRoot);
      if (!mounted) return;
      final mb = (report.copiedBytes / 1024 / 1024).toStringAsFixed(1);
      final skip = report.skippedFiles > 0
          ? '，跳过 ${report.skippedFiles} 个同名文件'
          : '';
      _modpackMsg = '存档复制完成：${report.copiedFiles} 个文件（$mb MB）$skip';
      // 记下来源：以后重装可据此判断「已搬过」，避免重复复制。
      if (report.copiedFiles > 0 || report.skippedFiles > 0) {
        markSavesImportedFrom(packRoot, info.gameRoot);
      }
      widget.onLog(
        '存档已从 ${info.gameRoot} 复制进 $packRoot：'
        '${report.copiedFiles} 个文件，$mb MB$skip',
      );
      if (!report.ok) {
        widget.onWarn(
          '存档复制有 ${report.errors.length} 项失败（安装不受影响）：'
          '${report.errors.take(2).join('；')}',
        );
      }
    } catch (e) {
      if (!mounted) return;
      widget.onWarn('复制存档失败（安装不受影响）：$e');
    } finally {
      if (mounted) setState(() => _copyingSaves = false);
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
                        Text(
                          '… 还有 ${missing.length - 40} 个',
                          style: const TextStyle(fontSize: 11),
                        ),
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

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    // 整张卡片就是落点：拖入 .mrpack / 整合包 .zip 直接进入「待安装」。
    return DropTarget(
      enable: !_modpackBusy,
      onDragEntered: (_) {
        if (!_over) setState(() => _over = true);
      },
      onDragExited: (_) {
        if (_over) setState(() => _over = false);
      },
      onDragDone: (details) =>
          _acceptDroppedPack([for (final f in details.files) f.path]),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 120),
        // 内缩 3：外圈画高亮环，里面的卡片保持原圆角与阴影，不会出现双框。
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: _over
              ? c.grassSoft.withValues(alpha: 0.55)
              : Colors.transparent,
          border: Border.all(
            color: _over ? c.grass : Colors.transparent,
            width: 1.5,
          ),
          borderRadius: BorderRadius.circular(McShapeTheme.of(context) + 3),
        ),
        child: _buildCard(context),
      ),
    );
  }

  Widget _buildCard(BuildContext context) {
    final c = widget.c;
    return McCardBox(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.inventory_2_outlined, size: 16, color: c.grassDeep),
              const SizedBox(width: 6),
              Text(
                '整合包安装',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
              const Spacer(),
              if (widget.onOpenModpackCenter != null)
                TextButton.icon(
                  onPressed: _modpackBusy ? null : widget.onOpenModpackCenter,
                  icon: const Icon(Icons.translate_outlined, size: 14),
                  label: const Text('去汉化整合包', style: TextStyle(fontSize: 11)),
                ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            '选择本地整合包（.mrpack / CurseForge .zip）安装到下方目录，'
            '装完自动进入版本管理。默认装进软件安装目录的 .minecraft\\versions，'
            '与原版版本共用游戏根，每个整合包独立成子目录；可点「更改」自选其它位置。'
            '也可以把整合包文件直接拖到这张卡片上。',
            style: TextStyle(fontSize: 11, color: c.muted, height: 1.6),
          ),
          if (_over) ...[
            const SizedBox(height: 6),
            Row(
              children: [
                Icon(
                  Icons.file_download_outlined,
                  size: 14,
                  color: c.grassDeep,
                ),
                const SizedBox(width: 6),
                Text(
                  '松手即选中此整合包',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: c.grassDeep,
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 8),
          Row(
            children: [
              Icon(Icons.install_desktop_outlined, size: 15, color: c.text2),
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
                label: const Text('更改', style: TextStyle(fontSize: 11)),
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
            Text(
              _modpackMsg,
              style: TextStyle(fontSize: 11, color: c.grassDeep),
            ),
          ],
          // 探测到已有存档：装完给出手动复制入口（B 版，不自动搬）。
          if (_pendingSaves != null &&
              !_pendingSaves!.isEmpty &&
              _lastInstalledPackRoot.isNotEmpty &&
              !_modpackBusy) ...[
            const SizedBox(height: 6),
            OutlinedButton.icon(
              onPressed: _copyingSaves ? null : _copySavesNow,
              icon: _copyingSaves
                  ? SizedBox(
                      width: 13,
                      height: 13,
                      child: CircularProgressIndicator(
                        strokeWidth: 1.6,
                        color: c.gold,
                      ),
                    )
                  : Icon(Icons.content_copy_outlined, size: 15, color: c.gold),
              label: Text(
                _copyingSaves ? '正在复制存档…' : '复制存档到包内',
                style: TextStyle(fontSize: 11.5, color: c.gold),
              ),
            ),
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
                  onPressed: () {
                    final sess = _modpackSession;
                    if (sess != null) {
                      DownloadManager.instance.cancelAll(sess);
                    }
                    setState(() => _modpackCancel = true);
                  },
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
    );
  }
}
