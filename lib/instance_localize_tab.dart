/// 汉化 · 实例：从启动器实例列表选一个游戏实例，勾选 Mod / 任务书 / 手册等
/// 可汉化内容后一键执行。不提供文件夹路径输入或目录选择器。
library;

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';

import 'core/app_config.dart';
import 'core/jar_collect.dart' show collectJarsFromDir;
import 'core/modpack_manuals.dart';
import 'core/one_click_flow.dart';
import 'launcher/game_scanner.dart';
import 'launcher/instance.dart' show isolationFor, isStandardMinecraftRoot;
import 'launcher/launcher_store.dart';
import 'ui/theme.dart';
import 'ui/widgets.dart';

class InstanceLocalizeTab extends StatefulWidget {
  final AppConfig cfg;
  final void Function(String) onLog;
  final void Function(String) onWarn;

  const InstanceLocalizeTab({
    super.key,
    required this.cfg,
    required this.onLog,
    required this.onWarn,
  });

  @override
  State<InstanceLocalizeTab> createState() => _InstanceLocalizeTabState();
}

class _InstanceLocalizeTabState extends State<InstanceLocalizeTab> {
  List<GameScanEntry> _instances = const [];
  GameScanEntry? _selected;
  bool _loadingInstances = true;

  /// 最近一次读取的启动器存储；实例目录解析要用它的隔离档位（含版本级覆盖），
  /// 与启动器 `gameDirectoryFor` 保持同一口径。
  LauncherStore? _store;

  String _instanceDir = '';
  bool _scanningOptions = false;
  String _scanError = '';
  int _scanEpoch = 0;

  // 最近一次扫描到的可汉化数量。
  int _modJarCount = 0;
  int _books = 0;
  int _ftbFiles = 0;
  int _bqFiles = 0;
  int _shaders = 0;
  int _scripts = 0;
  int _plugins = 0;

  bool _mods = false;
  bool _patchouli = false;
  bool _ftb = false;
  bool _bq = false;
  bool _shader = false;
  bool _script = false;
  bool _plugin = false;

  bool _running = false;
  InstanceLocalizeSelection? _activeSelection;
  InstanceLocalizeStage _stage = InstanceLocalizeStage.scanning;
  String _stageLabel = '';
  int _modDone = 0;
  int _modTotal = 0;
  int _manualDone = 0;
  int _manualTotal = 0;
  InstanceLocalizeResult? _result;
  String _elapsed = '';

  @override
  void initState() {
    super.initState();
    unawaited(_loadInstances(autoScanIfEmpty: true, autoSelectCurrent: true));
  }

  /// 实例条目对应的实际游戏目录——**必须与启动器 `gameDirectoryFor` 同口径**，
  /// 否则资源包会装进游戏不读的目录（表现就是「汉化完成但游戏里没生效」）：
  /// - 版本目录不存在 → 实例根；
  /// - 自包含整合包根（非标准 .minecraft）：包根本身就是游戏根，仅当
  ///   `versions/<id>/mods` 存在才读版本目录（与 `_packVersionIsolated` 一致）；
  /// - 标准 .minecraft 根：按用户隔离档位 [LauncherStore.isolationFor]
  ///   （含版本级覆盖）经 [isolationFor] 判定。
  ///
  /// 局限：[GameScanEntry] 没带版本 type，`仅快照`/`快照+Mod` 两档会把快照
  /// 误判为正式版（按不隔离算）；默认 auto/off/modded/all 档完全一致。
  String _instanceDirForEntry(GameScanEntry entry) {
    final sep = Platform.pathSeparator;
    final versionDir = [entry.root, 'versions', entry.id].join(sep);
    if (!Directory(versionDir).existsSync()) return entry.root;
    if (!isStandardMinecraftRoot(entry.root)) {
      return Directory('$versionDir${sep}mods').existsSync()
          ? versionDir
          : entry.root;
    }
    final mode = _store?.isolationFor(entry.id, root: entry.root) ?? -1;
    final isolated = isolationFor(
      loader: entry.loader.trim(),
      type: 'release',
      mode: mode,
    );
    return isolated ? versionDir : entry.root;
  }

  String _instanceSubtitleFor(GameScanEntry e) {
    final loader = e.loader.trim();
    final game = e.mcVersion.trim();
    final parts = <String>[
      if (loader.isNotEmpty) loader == 'vanilla' ? '原版' : loader,
      if (game.isNotEmpty) game,
      '${e.modsCount} 个 Mod',
      if (e.isolated) '版本隔离',
    ];
    return parts.join(' · ');
  }

  GameScanEntry? _currentEntryFor(
    LauncherStore store,
    List<GameScanEntry> entries,
  ) {
    final id = store.selectedVersion.trim();
    if (id.isEmpty) return null;
    final root = store.selectedRoot.trim();
    for (final e in entries) {
      if (e.id != id) continue;
      if (root.isNotEmpty && !sameGameRoot(e.root, root)) continue;
      return e;
    }
    return null;
  }

  Future<void> _loadInstances({
    bool autoScanIfEmpty = false,
    bool autoSelectCurrent = true,
  }) async {
    if (mounted) setState(() => _loadingInstances = true);
    LauncherStore store;
    try {
      store = LauncherStore.load(widget.cfg.dataDir);
      _store = store;
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _instances = const [];
        _loadingInstances = false;
      });
      return;
    }

    bool usable(GameScanEntry e) => !e.hidden && Directory(e.root).existsSync();
    var entries = store.gameLibrary.where(usable).toList();
    if (entries.isEmpty &&
        autoScanIfEmpty &&
        store.minecraftDir.trim().isNotEmpty &&
        Directory(store.minecraftDir).existsSync()) {
      try {
        final scanned = await scanGameVersionsInIsolate(
          store.minecraftDir,
          isolation: store.versionIsolation,
        );
        entries = scanned.where(usable).toList();
      } catch (_) {
        // 自动补扫失败时保留空列表，用户可以手动点刷新或先去游戏中心安装。
      }
    }
    // 自包含整合包目录里同时存在加载器版与纯版本号底包（如
    // `1.20.1-forge-47.4.10` 和 `1.20.1`），二者是同一个实例；沿用启动器
    // 版本管理的口径隐藏原版底包，避免选择实例弹窗出现两条同名项。
    entries = preferLoaderVersions(entries).toList();
    final sorted = sortGameLibrary(entries);
    final previousKey = _selected?.key;
    GameScanEntry? keep;
    if (previousKey != null && previousKey.isNotEmpty) {
      for (final e in sorted) {
        if (e.key == previousKey) {
          keep = e;
          break;
        }
      }
    }
    final target =
        keep ?? (autoSelectCurrent ? _currentEntryFor(store, sorted) : null);
    if (!mounted) return;
    setState(() {
      _instances = sorted;
      _loadingInstances = false;
    });
    if (target != null) {
      _selectInstance(target);
    } else if (_selected != null) {
      _clearSelection();
    }
  }

  void _clearSelection() {
    _scanEpoch++;
    if (!mounted) return;
    setState(() {
      _selected = null;
      _instanceDir = '';
      _scanningOptions = false;
      _scanError = '';
      _resetScanCounts();
      _result = null;
      _elapsed = '';
    });
  }

  void _resetScanCounts() {
    _modJarCount = 0;
    _books = 0;
    _ftbFiles = 0;
    _bqFiles = 0;
    _shaders = 0;
    _scripts = 0;
    _plugins = 0;
    _mods = false;
    _patchouli = false;
    _ftb = false;
    _bq = false;
    _shader = false;
    _script = false;
    _plugin = false;
  }

  void _selectInstance(GameScanEntry entry) {
    if (_running) return;
    final dir = _instanceDirForEntry(entry);
    setState(() {
      _selected = entry;
      _instanceDir = dir;
      _scanningOptions = true;
      _scanError = '';
      _resetScanCounts();
      _result = null;
      _elapsed = '';
    });
    unawaited(_scanInstance(entry, dir));
  }

  void _rescanSelected() {
    final entry = _selected;
    if (entry == null || _running) return;
    setState(() {
      _scanningOptions = true;
      _scanError = '';
      _resetScanCounts();
      _result = null;
      _elapsed = '';
    });
    unawaited(_scanInstance(entry, _instanceDirForEntry(entry)));
  }

  Future<void> _scanInstance(GameScanEntry entry, String dir) async {
    final epoch = ++_scanEpoch;
    try {
      final sep = Platform.pathSeparator;
      final modsCollect = await collectJarsFromDir('$dir${sep}mods');
      final manuals = await scanModpackManuals(dir, instanceLayout: true);
      if (!mounted || epoch != _scanEpoch) return;
      final hasAny = modsCollect.jars.isNotEmpty || !manuals.isEmpty;
      setState(() {
        _scanningOptions = false;
        _scanError = hasAny ? '' : '这个实例里没有发现可汉化的 Mod、任务书或手册。';
        _modJarCount = modsCollect.jars.length;
        _books = manuals.bookCount;
        _ftbFiles = manuals.ftbFileCount;
        _bqFiles = manuals.bqFileCount;
        _shaders = manuals.shaderPackCount;
        _scripts = manuals.scriptFileCount;
        _plugins = manuals.pluginJarCount;
        // 默认勾选所有扫描到内容的类别；没有内容的类别禁用并保持未勾选。
        _mods = _modJarCount > 0;
        _patchouli = _books > 0;
        _ftb = _ftbFiles > 0;
        _bq = _bqFiles > 0;
        _shader = _shaders > 0;
        _script = _scripts > 0;
        _plugin = _plugins > 0;
      });
    } catch (e) {
      if (!mounted || epoch != _scanEpoch) return;
      setState(() {
        _scanningOptions = false;
        _scanError = '扫描实例内容失败：$e';
        _resetScanCounts();
      });
    }
  }

  int get _availableCount => [
    _modJarCount > 0,
    _books > 0,
    _ftbFiles > 0,
    _bqFiles > 0,
    _shaders > 0,
    _scripts > 0,
    _plugins > 0,
  ].where((e) => e).length;

  int get _selectedCount => [
    _mods && _modJarCount > 0,
    _patchouli && _books > 0,
    _ftb && _ftbFiles > 0,
    _bq && _bqFiles > 0,
    _shader && _shaders > 0,
    _script && _scripts > 0,
    _plugin && _plugins > 0,
  ].where((e) => e).length;

  bool get _allSelected =>
      _availableCount > 0 && _selectedCount == _availableCount;

  void _toggleAll() {
    if (_running || _availableCount == 0) return;
    final select = !_allSelected;
    setState(() {
      _mods = select && _modJarCount > 0;
      _patchouli = select && _books > 0;
      _ftb = select && _ftbFiles > 0;
      _bq = select && _bqFiles > 0;
      _shader = select && _shaders > 0;
      _script = select && _scripts > 0;
      _plugin = select && _plugins > 0;
    });
  }

  InstanceLocalizeSelection get _currentSelection => InstanceLocalizeSelection(
    mods: _mods && _modJarCount > 0,
    patchouli: _patchouli && _books > 0,
    ftbQuests: _ftb && _ftbFiles > 0,
    bqQuests: _bq && _bqFiles > 0,
    shader: _shader && _shaders > 0,
    script: _script && _scripts > 0,
    serverPlugin: _plugin && _plugins > 0,
  );

  String _selectionSummary(InstanceLocalizeSelection s) {
    final parts = <String>[
      if (s.mods) 'Mod',
      if (s.patchouli) 'Patchouli',
      if (s.ftbQuests) 'FTB',
      if (s.bqQuests) 'BQ/HQM',
      if (s.shader) '光影',
      if (s.script) '脚本',
      if (s.serverPlugin) '插件',
    ];
    return parts.isEmpty ? '未选择内容' : '已选 ${parts.join(' / ')}';
  }

  Future<void> _pickInstance() async {
    if (_running) return;
    final entries = _instances;
    if (entries.isEmpty) {
      widget.onWarn('启动器里还没有可用实例，请先在游戏中心安装或添加版本。');
      return;
    }
    final currentKey = _selected?.key;
    final picked = await showDialog<GameScanEntry>(
      context: context,
      builder: (ctx) {
        final c = McColors.of(ctx);
        return AlertDialog(
          backgroundColor: c.card,
          title: const Text('选择实例', style: TextStyle(fontSize: 16)),
          content: SizedBox(
            width: 560,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 420),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: entries.length,
                separatorBuilder: (_, _) => Divider(height: 1, color: c.line2),
                itemBuilder: (_, i) {
                  final e = entries[i];
                  final active = e.key == currentKey;
                  return ListTile(
                    key: Key('instance_pick_$i'),
                    dense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                    leading: Icon(
                      active
                          ? Icons.radio_button_checked
                          : Icons.sports_esports_outlined,
                      size: 19,
                      color: active ? c.grass : c.muted,
                    ),
                    title: Text(
                      e.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 13.5),
                    ),
                    subtitle: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _instanceSubtitleFor(e),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 11.5, color: c.muted),
                        ),
                        Text(
                          _instanceDirForEntry(e),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 10.5,
                            color: c.muted.withValues(alpha: 0.8),
                          ),
                        ),
                      ],
                    ),
                    onTap: () => Navigator.pop(ctx, e),
                  );
                },
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('取消'),
            ),
          ],
        );
      },
    );
    if (!mounted || picked == null) return;
    _selectInstance(picked);
  }

  Future<void> _run() async {
    if (_running || _scanningOptions || _selected == null) return;
    final selection = _currentSelection;
    if (!selection.hasAnything) {
      widget.onWarn('请先勾选至少一项要汉化的内容。');
      return;
    }
    final version = _selected!.mcVersion.trim().isEmpty
        ? '1.20.4'
        : _selected!.mcVersion.trim();
    final sw = Stopwatch()..start();
    setState(() {
      _running = true;
      _activeSelection = selection;
      _result = null;
      _elapsed = '';
      _stage = InstanceLocalizeStage.scanning;
      _stageLabel = instanceLocalizeStageLabel(InstanceLocalizeStage.scanning);
      _modDone = 0;
      _modTotal = 0;
      _manualDone = 0;
      _manualTotal = 0;
    });
    widget.onLog('开始实例汉化：${_selected!.title}（${_selectionSummary(selection)}）');

    final result = await runInstanceOneClickLocalize(
      cfg: widget.cfg,
      instanceDir: _instanceDir,
      gameVersion: version,
      selection: selection,
      onStage: (stage) {
        if (!mounted) return;
        setState(() {
          _stage = stage;
          _stageLabel = instanceLocalizeStageLabel(stage);
        });
      },
      onProgress: (done, total) {
        if (!mounted) return;
        setState(() {
          _modDone = done;
          _modTotal = total;
        });
      },
      onManualProgress: (done, total) {
        if (!mounted) return;
        setState(() {
          _manualDone = done;
          _manualTotal = total;
        });
      },
      onLog: widget.onLog,
    );
    if (!mounted) return;
    final seconds = (sw.elapsedMilliseconds / 1000).toStringAsFixed(1);
    setState(() {
      _running = false;
      _activeSelection = null;
      _result = result;
      _elapsed = seconds;
      _stage = InstanceLocalizeStage.done;
      _stageLabel = result.ok ? '实例汉化完成' : '实例汉化失败';
    });
    if (result.ok) {
      widget.onLog(
        '实例汉化完成：${result.modCount} 个 Mod，新译 ${result.appliedKeys} 条，'
        '校验拦截 ${result.rejectedKeys} 条，耗时 $seconds 秒'
        '${result.packPath == null ? '' : '，资源包：${result.packPath}'}',
      );
      for (final w in result.warnings) {
        if (w.contains('失败')) {
          widget.onWarn(w);
        } else {
          widget.onLog('⚠ $w');
        }
      }
    } else {
      widget.onWarn('实例汉化失败：${result.error}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return ColoredBox(
      color: Colors.transparent,
      child: LayoutBuilder(
        builder: (context, box) {
          final horizontal = box.maxWidth >= 900 ? 24.0 : 16.0;
          return SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(horizontal, 16, horizontal, 28),
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 960),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _buildInstancePanel(c),
                    if (_selected != null) ...[
                      const SizedBox(height: 14),
                      _buildOptionsPanel(c),
                    ],
                    if (_running || _result != null) ...[
                      const SizedBox(height: 14),
                      _buildResultPanel(c),
                    ],
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildInstancePanel(McColors c) {
    final selected = _selected;
    Widget content;
    if (_loadingInstances) {
      content = Row(
        children: [
          const SizedBox(
            width: 16,
            height: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
          const SizedBox(width: 10),
          Text('正在读取启动器实例列表…', style: TextStyle(fontSize: 12, color: c.muted)),
        ],
      );
    } else if (_instances.isEmpty) {
      content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '启动器里还没有可用实例。请先在「游戏中心」安装版本或整合包。',
            style: TextStyle(fontSize: 12, color: c.muted, height: 1.5),
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            key: const Key('instance_refresh'),
            onPressed: () => unawaited(
              _loadInstances(autoScanIfEmpty: true, autoSelectCurrent: true),
            ),
            icon: const Icon(Icons.refresh_rounded, size: 16),
            label: const Text('刷新实例'),
          ),
        ],
      );
    } else if (selected == null) {
      content = Row(
        children: [
          Icon(Icons.info_outline_rounded, size: 18, color: c.muted),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '请从启动器实例列表中选择要汉化的实例。',
              style: TextStyle(fontSize: 12, color: c.muted),
            ),
          ),
          const SizedBox(width: 10),
          FilledButton.icon(
            key: const Key('instance_choose'),
            onPressed: () => unawaited(_pickInstance()),
            icon: const Icon(Icons.list_alt_rounded, size: 16),
            label: const Text('选择实例'),
          ),
        ],
      );
    } else {
      content = Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: c.card2,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: c.line2),
        ),
        child: Row(
          children: [
            Container(
              width: 38,
              height: 38,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: c.grassSoft,
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(
                Icons.sports_esports_outlined,
                size: 20,
                color: c.grassDeep,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    selected.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w700,
                      color: c.text,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    _instanceSubtitleFor(selected),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 11.5, color: c.muted),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    _instanceDir,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10.5,
                      color: c.muted.withValues(alpha: 0.8),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            OutlinedButton.icon(
              key: const Key('instance_change'),
              onPressed: _running ? null : () => unawaited(_pickInstance()),
              icon: const Icon(Icons.swap_horiz_rounded, size: 16),
              label: const Text('更换实例'),
              style: OutlinedButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 10),
              ),
            ),
            const SizedBox(width: 4),
            IconButton(
              key: const Key('instance_refresh_list'),
              tooltip: '刷新实例列表',
              onPressed: _running
                  ? null
                  : () => unawaited(_loadInstances(autoSelectCurrent: false)),
              icon: const Icon(Icons.refresh_rounded, size: 18),
            ),
          ],
        ),
      );
    }

    return McPanel(
      key: const Key('instance_panel'),
      title: '选择实例',
      note: '从启动器实例列表选择，不填写文件夹路径',
      icon: Icons.sports_esports_outlined,
      child: content,
    );
  }

  Widget _buildOptionsPanel(McColors c) {
    final String? note = _scanningOptions
        ? '正在扫描…'
        : (_scanError.isEmpty && _availableCount > 0
              ? '已选 $_selectedCount / $_availableCount 项'
              : null);
    return McPanel(
      key: const Key('instance_options_panel'),
      title: '选择汉化内容',
      note: note,
      icon: Icons.checklist_rounded,
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
      child: _buildOptionsBody(c),
    );
  }

  Widget _buildOptionsBody(McColors c) {
    if (_scanningOptions) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SizedBox(height: 2),
          const LinearProgressIndicator(minHeight: 5),
          const SizedBox(height: 10),
          Text(
            '正在扫描实例内容，首次扫描任务书 / 手册可能需要几秒…',
            style: TextStyle(fontSize: 12, color: c.muted),
          ),
        ],
      );
    }
    if (_scanError.isNotEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.info_outline_rounded, size: 18, color: c.muted),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _scanError,
                  style: TextStyle(fontSize: 12, color: c.muted, height: 1.5),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          OutlinedButton.icon(
            key: const Key('instance_rescan'),
            onPressed: _rescanSelected,
            icon: const Icon(Icons.refresh_rounded, size: 16),
            label: const Text('重新扫描'),
          ),
        ],
      );
    }

    final active = !_running;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Checkbox(
              key: const Key('instance_select_all'),
              value: _allSelected,
              onChanged: active && _availableCount > 0
                  ? (_) => _toggleAll()
                  : null,
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            InkWell(
              borderRadius: BorderRadius.circular(4),
              onTap: active && _availableCount > 0 ? _toggleAll : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 4),
                child: Text(
                  '全选',
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: c.text,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Text(
              '已选 $_selectedCount / $_availableCount 项',
              style: TextStyle(fontSize: 11.5, color: c.muted),
            ),
            const Spacer(),
            TextButton.icon(
              key: const Key('instance_rescan'),
              onPressed: active ? _rescanSelected : null,
              icon: const Icon(Icons.refresh_rounded, size: 14),
              label: const Text('重新扫描'),
              style: TextButton.styleFrom(
                foregroundColor: c.muted,
                padding: const EdgeInsets.symmetric(horizontal: 6),
                minimumSize: const Size(0, 30),
              ),
            ),
          ],
        ),
        Divider(height: 14, color: c.line2),
        _groupLabel(c, 'MOD 语言文件'),
        _optionTile(
          c,
          key: 'instance_option_mods',
          icon: Icons.extension_outlined,
          title: 'Mod 语言文件',
          description: '扫描 mods/ 内 JAR 的 en_us 等语言文件，生成中文资源包',
          countLabel: _modJarCount > 0 ? '$_modJarCount 个 JAR' : '未发现',
          available: _modJarCount > 0,
          value: _mods && _modJarCount > 0,
          onChanged: (v) => setState(() => _mods = v),
        ),
        const SizedBox(height: 12),
        _groupLabel(c, '任务书与手册'),
        _optionTile(
          c,
          key: 'instance_option_patchouli',
          icon: Icons.menu_book_outlined,
          title: 'Patchouli 手册',
          description: 'Mod 内 patchouli_books 的页面 JSON，经资源包覆盖，不改 JAR',
          countLabel: _books > 0 ? '$_books 本' : '未发现',
          available: _books > 0,
          value: _patchouli && _books > 0,
          onChanged: (v) => setState(() => _patchouli = v),
        ),
        const SizedBox(height: 6),
        _optionTile(
          c,
          key: 'instance_option_ftb_quests',
          icon: Icons.widgets_outlined,
          title: 'FTB Quests 任务书',
          description: 'config/ftbquests 下的 .snbt 标题、副标题与描述',
          countLabel: _ftbFiles > 0 ? '$_ftbFiles 个文件' : '未发现',
          available: _ftbFiles > 0,
          value: _ftb && _ftbFiles > 0,
          onChanged: (v) => setState(() => _ftb = v),
        ),
        const SizedBox(height: 6),
        _optionTile(
          c,
          key: 'instance_option_bq_quests',
          icon: Icons.fact_check_outlined,
          title: 'BetterQuesting / HQM 任务书',
          description: 'JSON 任务树中的标题与描述',
          countLabel: _bqFiles > 0 ? '$_bqFiles 个文件' : '未发现',
          available: _bqFiles > 0,
          value: _bq && _bqFiles > 0,
          onChanged: (v) => setState(() => _bq = v),
        ),
        const SizedBox(height: 12),
        _groupLabel(c, '其他游戏内文本'),
        _optionTile(
          c,
          key: 'instance_option_shader',
          icon: Icons.wb_sunny_outlined,
          title: '光影语言文件',
          description: 'shaderpacks 内的语言文件，只译文本、不触碰 GLSL',
          countLabel: _shaders > 0 ? '$_shaders 个包' : '未发现',
          available: _shaders > 0,
          value: _shader && _shaders > 0,
          onChanged: (v) => setState(() => _shader = v),
        ),
        const SizedBox(height: 6),
        _optionTile(
          c,
          key: 'instance_option_script',
          icon: Icons.code_rounded,
          title: 'KubeJS / CraftTweaker 脚本',
          description: '只处理显示文本字面量，保留代码结构',
          countLabel: _scripts > 0 ? '$_scripts 个文件' : '未发现',
          available: _scripts > 0,
          value: _script && _scripts > 0,
          onChanged: (v) => setState(() => _script = v),
        ),
        const SizedBox(height: 6),
        _optionTile(
          c,
          key: 'instance_option_server_plugin',
          icon: Icons.bolt_rounded,
          title: '服务器插件',
          description: 'plugins/ 下插件的配置与消息（服务端实例按需勾选）',
          countLabel: _plugins > 0 ? '$_plugins 个插件' : '未发现',
          available: _plugins > 0,
          value: _plugin && _plugins > 0,
          onChanged: (v) => setState(() => _plugin = v),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: c.card2,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: c.line2),
          ),
          child: Text(
            'Mod 语言文件与 Patchouli 手册通过资源包生效，不改原 JAR；'
            '任务书 / 光影 / 脚本 / 插件会就地写回并保留备份。未勾选的类别不会被修改。',
            style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
          ),
        ),
        Divider(height: 18, color: c.line2),
        Row(
          children: [
            Expanded(
              child: Text(
                _selectedCount == 0
                    ? '请至少勾选一项要汉化的内容'
                    : _selectionSummary(_currentSelection),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 11.5,
                  color: _selectedCount == 0 ? c.red : c.muted,
                ),
              ),
            ),
            const SizedBox(width: 12),
            FilledButton.icon(
              key: const Key('instance_start_localize'),
              onPressed: active && _selectedCount > 0
                  ? () => unawaited(_run())
                  : null,
              icon: _running
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.auto_fix_high_rounded, size: 16),
              label: Text(
                _running
                    ? '正在汉化…'
                    : (_result?.ok == true ? '重新汉化所选内容' : '开始汉化'),
              ),
            ),
          ],
        ),
      ],
    );
  }

  Widget _groupLabel(McColors c, String text) => Padding(
    padding: const EdgeInsets.fromLTRB(2, 0, 0, 6),
    child: Text(
      text,
      style: TextStyle(
        fontSize: 10.5,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.6,
        color: c.muted,
      ),
    ),
  );

  Widget _optionTile(
    McColors c, {
    required String key,
    required IconData icon,
    required String title,
    required String description,
    required String countLabel,
    required bool available,
    required bool value,
    required ValueChanged<bool> onChanged,
  }) {
    final interactive = available && !_running;
    final checked = available && value;
    return InkWell(
      key: Key(key),
      borderRadius: BorderRadius.circular(7),
      onTap: interactive ? () => onChanged(!checked) : null,
      child: Container(
        padding: const EdgeInsets.fromLTRB(4, 7, 10, 7),
        decoration: BoxDecoration(
          color: checked
              ? c.grassSoft.withValues(alpha: 0.35)
              : Colors.transparent,
          borderRadius: BorderRadius.circular(7),
          border: Border.all(
            color: checked
                ? c.grass.withValues(alpha: 0.35)
                : c.line2.withValues(alpha: available ? 1 : 0.55),
          ),
        ),
        child: Row(
          children: [
            Checkbox(
              value: checked,
              onChanged: interactive ? (v) => onChanged(v ?? false) : null,
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            const SizedBox(width: 2),
            Icon(
              icon,
              size: 18,
              color: available
                  ? (checked ? c.grassDeep : c.muted)
                  : c.muted.withValues(alpha: 0.45),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: available
                          ? c.text
                          : c.muted.withValues(alpha: 0.65),
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    description,
                    style: TextStyle(
                      fontSize: 11,
                      color: available
                          ? c.muted
                          : c.muted.withValues(alpha: 0.55),
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 10),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: available ? c.card2 : c.card2.withValues(alpha: 0.4),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: c.line2),
              ),
              child: Text(
                countLabel,
                style: TextStyle(
                  fontSize: 10.5,
                  color: available ? c.text2 : c.muted.withValues(alpha: 0.6),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildResultPanel(McColors c) {
    final result = _result;
    final success = result?.ok == true;
    return McPanel(
      key: const Key('instance_result_panel'),
      title: _running ? '汉化进度' : (success ? '汉化结果' : '汉化失败'),
      note: !_running && _elapsed.isNotEmpty ? '耗时 $_elapsed 秒' : null,
      icon: _running
          ? Icons.hourglass_top_rounded
          : (success ? Icons.check_circle_outline : Icons.error_outline),
      child: _running ? _buildProgress(c) : _buildResult(c, result!),
    );
  }

  Widget _buildProgress(McColors c) {
    final selection = _activeSelection ?? _currentSelection;
    final showModRow =
        _stage == InstanceLocalizeStage.translating &&
        selection.mods &&
        (_modTotal > 0 || _manualTotal == 0);
    final showManualRow =
        _stage == InstanceLocalizeStage.translating &&
        selection.manualKinds.isNotEmpty &&
        (_manualTotal > 0 || _modTotal == 0);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const SizedBox(
              width: 14,
              height: 14,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Text(
                _stageLabel.isEmpty ? '正在处理…' : _stageLabel,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: c.text,
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (showModRow) _progressRow(c, 'Mod 语言文件', _modDone, _modTotal),
        if (showModRow && showManualRow) const SizedBox(height: 10),
        if (showManualRow)
          _progressRow(c, '任务书 / 手册', _manualDone, _manualTotal),
        if (!showModRow && !showManualRow)
          ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: const LinearProgressIndicator(minHeight: 7),
          ),
      ],
    );
  }

  Widget _progressRow(McColors c, String label, int done, int total) {
    final value = total > 0 ? (done / total).clamp(0.0, 1.0) : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Text(label, style: TextStyle(fontSize: 11.5, color: c.text2)),
            const Spacer(),
            Text(
              total > 0 ? '$done / $total' : '准备中…',
              style: TextStyle(fontSize: 11, color: c.muted),
            ),
          ],
        ),
        const SizedBox(height: 5),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
            value: value,
            minHeight: 7,
            backgroundColor: c.line2,
            color: c.grass,
          ),
        ),
      ],
    );
  }

  Widget _buildResult(McColors c, InstanceLocalizeResult result) {
    if (!result.ok) {
      return Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: c.red.withValues(alpha: 0.07),
          borderRadius: BorderRadius.circular(7),
          border: Border.all(color: c.red.withValues(alpha: 0.3)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.error_outline_rounded, size: 18, color: c.red),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                result.error ?? '实例汉化失败',
                style: TextStyle(fontSize: 12, color: c.red, height: 1.5),
              ),
            ),
          ],
        ),
      );
    }

    final stats = <String>[
      if (result.modCount > 0) 'Mod ${result.modCount} 个',
      if (result.manualBooks > 0) 'Patchouli ${result.manualBooks} 本',
      if (result.manualFtbFiles > 0) 'FTB 任务书 ${result.manualFtbFiles} 个文件',
      if (result.manualBqFiles > 0) 'BQ 任务书 ${result.manualBqFiles} 个文件',
      if (result.manualShaders > 0) '光影 ${result.manualShaders} 个',
      if (result.manualScriptFiles > 0) '脚本 ${result.manualScriptFiles} 个文件',
      if (result.manualPluginJars > 0) '服务器插件 ${result.manualPluginJars} 个',
      '新译 ${result.appliedKeys} 条',
      if (result.rejectedKeys > 0) '校验拦截 ${result.rejectedKeys} 条',
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final s in stats)
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 5,
                ),
                decoration: BoxDecoration(
                  color: c.grassSoft.withValues(alpha: 0.55),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: c.grass.withValues(alpha: 0.3)),
                ),
                child: Text(
                  s,
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: c.grassDeep,
                  ),
                ),
              ),
          ],
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: c.card2,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(color: c.line2),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                result.packPath == null
                    ? Icons.save_outlined
                    : Icons.folder_zip_outlined,
                size: 16,
                color: c.muted,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      result.packPath == null
                          ? '所选内容已直接写回实例文件，无需生成资源包。'
                          : '已装入实例并启用资源包：',
                      style: TextStyle(fontSize: 11.5, color: c.text2),
                    ),
                    if (result.packPath != null) ...[
                      const SizedBox(height: 3),
                      SelectableText(
                        result.packPath!,
                        style: TextStyle(fontSize: 10.5, color: c.muted),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
        if (result.warnings.isNotEmpty) ...[
          const SizedBox(height: 10),
          Container(
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: c.card2,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: c.line2),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '提示 ${result.warnings.length} 条（已写入运行日志）',
                  style: TextStyle(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: c.text2,
                  ),
                ),
                const SizedBox(height: 5),
                for (final w in result.warnings.take(4))
                  Padding(
                    padding: const EdgeInsets.only(bottom: 3),
                    child: Text(
                      '· $w',
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 11, color: c.muted),
                    ),
                  ),
                if (result.warnings.length > 4)
                  Text(
                    '…其余 ${result.warnings.length - 4} 条见运行日志',
                    style: TextStyle(fontSize: 11, color: c.muted),
                  ),
              ],
            ),
          ),
        ],
      ],
    );
  }
}
