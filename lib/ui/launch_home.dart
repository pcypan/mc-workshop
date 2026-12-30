/// PCL 风格的启动首页。
///
/// 左侧只保留账户、当前实例与两个启动动作；右侧不是装饰图，而是项目原有
/// WebView2 + skinview3d 的真实 3D 舞台。首页嵌入版与全屏预览共用同一份
/// preview.html / bundle，因此拖拽旋转、滚轮缩放、外层、披风、动作、模型、
/// 自转与复位都是真实功能；全屏入口继续承载导出渲染图等原有能力。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter_windows/webview_flutter_windows.dart';
import 'package:window_manager/window_manager.dart';

import '../core/app_config.dart';
import '../launcher/builtin_skin_service.dart';
import '../launcher/skin_preview_page.dart';
import '../launcher/skin_service.dart';
import '../launcher/skin_view_assets.dart';
import 'skin_preview.dart' show SkinPreviewImages;
import 'theme.dart' show McColors;

/// 首页 3D 舞台只在窗口可用且游戏未启动/运行时持有 WebView2。
///
/// 单独提成纯函数便于验证生命周期决策；真正释放由 [LaunchHomeState] 对
/// [WebviewController.dispose] 的调用完成。
@visibleForTesting
bool homeViewerShouldRun({required bool mounted, required bool suspended}) =>
    mounted && !suspended;

/// 启动首页从现有启动器状态读取的最小快照，避免首页复制启动逻辑。
class LaunchHomeSnapshot {
  const LaunchHomeSnapshot({
    required this.username,
    required this.instanceName,
    required this.instanceMeta,
    required this.ready,
    required this.running,
    required this.preparing,
    required this.preparationMessage,
  });

  final String username;
  final String instanceName;
  final String instanceMeta;
  final bool ready;
  final bool running;
  final bool preparing;
  final String preparationMessage;

  static const empty = LaunchHomeSnapshot(
    username: '',
    instanceName: '',
    instanceMeta: '尚未选择游戏实例',
    ready: false,
    running: false,
    preparing: false,
    preparationMessage: '',
  );
}

class LaunchHomePage extends StatefulWidget {
  const LaunchHomePage({
    super.key,
    required this.cfg,
    required this.snapshotProvider,
    required this.onLaunch,
    required this.onStop,
    required this.onVersionSelect,
    required this.onInstanceSettings,
    required this.onAccount,
    required this.onOpenSkinLibrary,
    required this.onOpenSkinEdit,
    required this.onOpenSkinCraft,
    this.onLog,
    this.onWarn,
  });

  final AppConfig cfg;
  final LaunchHomeSnapshot Function() snapshotProvider;
  final Future<void> Function() onLaunch;
  final Future<void> Function() onStop;
  final VoidCallback onVersionSelect;
  final VoidCallback onInstanceSettings;
  final VoidCallback onAccount;
  final VoidCallback onOpenSkinLibrary;
  final VoidCallback onOpenSkinEdit;
  final VoidCallback onOpenSkinCraft;
  final void Function(String)? onLog;
  final void Function(String)? onWarn;

  @override
  State<LaunchHomePage> createState() => LaunchHomeState();
}

class LaunchHomeState extends State<LaunchHomePage> with WindowListener {
  LaunchHomeSnapshot _snapshot = LaunchHomeSnapshot.empty;
  Timer? _snapshotTimer;

  WebviewController? _viewer;
  SkinPreviewRequest? _skin;
  String? _viewerError;
  bool _pushing = false;
  bool _viewerCreating = false;
  bool _windowMinimized = false;

  /// 每次卸载或新初始化都会递增；异步初始化/脚本推送据此丢弃过期结果。
  int _viewerEpoch = 0;

  bool _showOuter = true;
  bool _showCape = true;
  bool _spin = false;
  bool _slim = false;
  String _animation = 'none';
  Color? _stageBg;

  bool get _gameActive => _snapshot.running || _snapshot.preparing;

  bool get _viewerSuspended => _windowMinimized || _gameActive;

  bool get _viewerShouldRun =>
      homeViewerShouldRun(mounted: mounted, suspended: _viewerSuspended);

  @override
  void initState() {
    super.initState();
    _snapshot = widget.snapshotProvider();
    windowManager.addListener(this);
    _snapshotTimer = Timer.periodic(const Duration(milliseconds: 700), (_) {
      if (!mounted) return;
      final next = widget.snapshotProvider();
      if (_snapshotDiffers(_snapshot, next)) {
        setState(() => _snapshot = next);
        _reconcileViewer();
      }
    });
    unawaited(_initialize());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final bg = McColors.of(context).grassSoft;
    if (_stageBg != bg) {
      final changed = _stageBg != null;
      _stageBg = bg;
      final viewer = _viewer;
      if (changed && viewer != null) {
        unawaited(viewer.setBackgroundColor(bg));
      }
    }
  }

  bool _snapshotDiffers(LaunchHomeSnapshot a, LaunchHomeSnapshot b) =>
      a.username != b.username ||
      a.instanceName != b.instanceName ||
      a.instanceMeta != b.instanceMeta ||
      a.ready != b.ready ||
      a.running != b.running ||
      a.preparing != b.preparing ||
      a.preparationMessage != b.preparationMessage;

  @override
  void dispose() {
    windowManager.removeListener(this);
    _snapshotTimer?.cancel();
    _viewerEpoch++;
    _pushing = false;
    final viewer = _viewer;
    _viewer = null;
    if (viewer != null) unawaited(_disposeViewer(viewer));
    super.dispose();
  }

  @override
  void onWindowMinimize() {
    if (_windowMinimized) return;
    _windowMinimized = true;
    _reconcileViewer();
  }

  @override
  void onWindowRestore() {
    if (!_windowMinimized) return;
    _windowMinimized = false;
    _reconcileViewer();
  }

  void _reconcileViewer() {
    if (!mounted) return;
    if (_viewerShouldRun) {
      if (_viewer == null && !_viewerCreating && _viewerError == null) {
        unawaited(_initialize());
      }
      return;
    }
    _suspendViewer();
  }

  void _suspendViewer() {
    _viewerEpoch++;
    _pushing = false;
    final old = _viewer;
    if (old == null && _viewerError == null) {
      // 可能仍在异步初始化，控制器尚未挂出；仍要重绘为暂停占位。
      setState(() {});
      return;
    }
    setState(() {
      _viewer = null;
      _viewerError = null;
    });
    if (old != null) {
      // 先让 Webview 控件随本帧卸载，再释放原生控制器和 WebView2 环境。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(_disposeViewer(old));
      });
    }
  }

  Future<void> _disposeViewer(WebviewController viewer) async {
    try {
      await viewer.dispose();
    } catch (_) {
      // 窗口/进程关闭期间原生端可能已先行释放；清理失败不能拖住页面重建。
    }
  }

  bool _isCurrentViewer(WebviewController viewer, int epoch) =>
      mounted &&
      epoch == _viewerEpoch &&
      identical(_viewer, viewer) &&
      _viewerShouldRun;

  Future<void> _initialize() async {
    if (_viewerCreating || !_viewerShouldRun || _viewerError != null) return;
    _viewerCreating = true;
    final epoch = ++_viewerEpoch;
    WebviewController? pending;
    try {
      if (_skin == null) await _loadCurrentSkin();
      if (!mounted || epoch != _viewerEpoch || !_viewerShouldRun) return;
      final stageBg = _stageBg ?? McColors.of(context).grassSoft;
      final pageUri = await materializeSkinViewPage();
      final controller = WebviewController();
      pending = controller;
      await controller.initialize();
      await controller.setBackgroundColor(stageBg);
      await controller.setZoomFactor(1.0);
      if (!mounted || epoch != _viewerEpoch || !_viewerShouldRun) {
        await _disposeViewer(controller);
        pending = null;
        return;
      }
      pending = null;
      setState(() {
        _viewer = controller;
        _viewerError = null;
      });
      final url = pageUri.toString();
      await controller.loadUrl('$url${url.contains('?') ? '&' : '?'}embed=1');
      if (!_isCurrentViewer(controller, epoch)) return;
      await _pushSkin();
    } catch (e) {
      if (pending != null) await _disposeViewer(pending);
      final failed = _viewer;
      if (failed != null && epoch == _viewerEpoch) {
        setState(() => _viewer = null);
        await _disposeViewer(failed);
      }
      if (mounted && epoch == _viewerEpoch && _viewerShouldRun) {
        setState(() => _viewerError = '$e');
      }
    } finally {
      _viewerCreating = false;
      if (mounted &&
          _viewerShouldRun &&
          _viewer == null &&
          _viewerError == null) {
        unawaited(_initialize());
      }
    }
  }

  /// 用户从皮肤库或创作页返回时重新读取当前皮肤，不重建 WebView。
  Future<void> refreshSkin() async {
    try {
      await _loadCurrentSkin();
      if (_viewer != null) await _pushSkin();
    } catch (e) {
      if (mounted) setState(() => _viewerError = '$e');
    }
  }

  Future<void> _loadCurrentSkin({bool resetControls = true}) async {
    SkinPreviewRequest? request;
    final library = SkinLibrary.shared(widget.cfg.dataDir);
    await library.load();
    final current = library.current;
    if (current != null) {
      final skinFile = File(
        '${library.rootDir}${Platform.pathSeparator}${current.fileName}',
      );
      if (skinFile.existsSync()) {
        Uint8List? cape;
        if (current.capeFileName.isNotEmpty) {
          final capeFile = File(
            '${library.rootDir}${Platform.pathSeparator}${current.capeFileName}',
          );
          if (capeFile.existsSync()) cape = capeFile.readAsBytesSync();
        }
        request = SkinPreviewRequest(
          name: current.name.isEmpty ? current.fileName : current.name,
          skinPng: skinFile.readAsBytesSync(),
          capePng: cape,
          slim: current.model == SkinModel.slim,
        );
      }
    }
    if (request == null) {
      final catalog = await BuiltinSkinCatalog.load();
      BuiltinSkin? fallback;
      for (final item in catalog) {
        if (item.file == 'amber-champion.png') {
          fallback = item;
          break;
        }
      }
      fallback ??= catalog.isEmpty ? null : catalog.first;
      if (fallback != null) {
        request = SkinPreviewRequest(
          name: fallback.name,
          skinPng: await BuiltinSkinCatalog.readPng(fallback),
          capePng: await BuiltinSkinCatalog.readCape(fallback),
          slim: fallback.skinModel == SkinModel.slim,
        );
      }
    }
    if (!mounted) return;
    setState(() {
      _skin = request;
      if (resetControls) {
        _slim = request?.slim ?? false;
        _showCape = request?.capePng != null;
        _animation = 'none';
        _spin = false;
      }
    });
  }

  Future<void> _pushSkin() async {
    if (_pushing) return;
    final c = _viewer;
    final r = _skin;
    if (c == null || r == null) return;
    final epoch = _viewerEpoch;
    _pushing = true;
    final payload = jsonEncode({
      'dataUrl': 'data:image/png;base64,${base64Encode(r.skinPng)}',
      'capeUrl': r.capePng == null
          ? ''
          : 'data:image/png;base64,${base64Encode(r.capePng!)}',
      'name': r.name,
      'model': _slim ? 'slim' : 'classic',
      'outer': _showOuter,
      'spin': _spin,
    });
    try {
      for (var i = 0; i < 75; i++) {
        if (!_isCurrentViewer(c, epoch)) return;
        try {
          final ok = await c.executeScript(
            'typeof window.loadSkin === "function"',
          );
          if (ok == true) {
            await c.executeScript('window.loadSkin($payload);');
            await Future<void>.delayed(const Duration(milliseconds: 80));
            if (!_isCurrentViewer(c, epoch)) return;
            await _applyViewerState(viewer: c);
            if (!_isCurrentViewer(c, epoch)) return;
            if (_viewerError != null) {
              setState(() => _viewerError = null);
            }
            return;
          }
        } catch (_) {
          // 页面脚本尚未就绪时继续轮询。
        }
        await Future<void>.delayed(const Duration(milliseconds: 80));
      }
      throw TimeoutException('3D 预览脚本未在 6 秒内就绪');
    } catch (e) {
      if (_isCurrentViewer(c, epoch)) {
        setState(() {
          _viewerError = '$e\n'
              '可能是 WebView2 运行时缺失，或 assets/skinview3d 资源不完整。';
        });
      }
    } finally {
      if (epoch == _viewerEpoch) _pushing = false;
    }
  }

  Future<void> _applyViewerState({WebviewController? viewer}) async {
    final c = viewer ?? _viewer;
    if (c == null) return;
    Future<void> call(String script) async {
      try {
        await c.executeScript(script);
      } catch (_) {}
    }

    await call('window.setOption("outer", ${jsonEncode(_showOuter)});');
    await call('window.setOption("cape", ${jsonEncode(_showCape)});');
    await call('window.setOption("spin", ${jsonEncode(_spin)});');
    await call(
      'window.setOption("model", ${jsonEncode(_slim ? 'slim' : 'classic')});',
    );
    await call('window.setOption("anim", ${jsonEncode(_animation)});');
  }

  void _toggleOuter() {
    setState(() => _showOuter = !_showOuter);
    unawaited(_applyViewerState());
  }

  void _toggleCape() {
    if (_skin?.capePng == null) return;
    setState(() => _showCape = !_showCape);
    unawaited(_applyViewerState());
  }

  void _toggleSlim() {
    setState(() => _slim = !_slim);
    unawaited(_applyViewerState());
  }

  void _toggleSpin() {
    setState(() => _spin = !_spin);
    unawaited(_applyViewerState());
  }

  void _toggleAnimation(String value) {
    setState(() => _animation = _animation == value ? 'none' : value);
    unawaited(_applyViewerState());
  }

  void _resetView() {
    try {
      _viewer?.executeScript('document.getElementById("btnReset").click();');
    } catch (_) {}
  }

  Future<void> _openFullPreview() async {
    final request = _skin;
    if (request == null) return;
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => SkinPreviewPage(request: request),
      ),
    );
  }

  Future<void> _handleLaunch() async {
    if (_snapshot.running) {
      await widget.onStop();
      return;
    }
    if (_snapshot.preparing) return;
    if (_snapshot.instanceName.isEmpty) {
      widget.onVersionSelect();
      return;
    }
    await widget.onLaunch();
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return ColoredBox(
      color: Colors.transparent,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final leftWidth = constraints.maxWidth < 1120 ? 318.0 : 372.0;
          return Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SizedBox(width: leftWidth, child: _buildLaunchPanel(c)),
              VerticalDivider(width: 1, thickness: 1, color: c.line2),
              Expanded(child: _buildSkinStage(c)),
            ],
          );
        },
      ),
    );
  }

  Widget _buildLaunchPanel(McColors c) {
    final username = _snapshot.username.trim().isEmpty
        ? '本地玩家'
        : _snapshot.username.trim();
    final hasInstance = _snapshot.instanceName.isNotEmpty;
    final status = _snapshot.preparing
        ? (_snapshot.preparationMessage.isEmpty ? '正在准备启动…' : _snapshot.preparationMessage)
        : _snapshot.running
        ? '游戏运行中'
        : hasInstance && _snapshot.ready
        ? '角色与启动环境已就绪'
        : hasInstance
        ? '实例需要补全或调整设置'
        : '请选择一个游戏实例';
    final statusColor = _snapshot.running || (_snapshot.ready && hasInstance)
        ? c.diamond
        : c.gold;
    final buttonTitle = _snapshot.running
        ? '结束游戏'
        : _snapshot.preparing
        ? '正在启动…'
        : hasInstance
        ? '启动游戏'
        : '选择实例';
    return Container(
      color: c.card,
      padding: const EdgeInsets.fromLTRB(24, 21, 24, 23),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const Key('home_account_role'),
              onPressed: widget.onAccount,
              icon: const Icon(Icons.person_outline_rounded, size: 18),
              label: const Text('账户与角色'),
              style: TextButton.styleFrom(
                foregroundColor: c.grass,
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 5),
                textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
            ),
          ),
          Expanded(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.only(bottom: 38),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _SkinFace(bytes: _skin?.skinPng),
                    const SizedBox(height: 21),
                    Text(
                      username,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: c.text,
                        fontSize: 23,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      '本地角色 · 点击上方管理账户',
                      style: TextStyle(fontSize: 12.5, color: c.muted),
                    ),
                    const SizedBox(height: 13),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 7,
                          height: 7,
                          decoration: BoxDecoration(
                            color: statusColor,
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 6),
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 250),
                          child: Text(
                            status,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontSize: 11.5, color: c.muted),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
          _HomeLaunchButton(
            key: const Key('home_launch_game'),
            title: buttonTitle,
            subtitle: hasInstance
                ? '${_snapshot.instanceName} · ${_snapshot.instanceMeta}'
                : '从版本与实例中选择，或扫描本机游戏目录',
            running: _snapshot.running,
            busy: _snapshot.preparing,
            onTap: _handleLaunch,
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: _HomeOutlineButton(
                  key: const Key('home_version_select'),
                  label: '版本选择',
                  onTap: widget.onVersionSelect,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _HomeOutlineButton(
                  key: const Key('home_instance_settings'),
                  label: '实例设置',
                  onTap: widget.onInstanceSettings,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSkinStage(McColors c) {
    final skin = _skin;
    final modelLabel = _slim ? '纤细模型' : '经典模型';
    final stageStateLabel = _viewerSuspended ? '3D 舞台已暂停' : '实时 3D';
    final stageTop = Color.lerp(c.grassSoft, c.card, 0.55)!;
    final stageEnd = Color.lerp(c.grassSoft, c.grass, 0.12)!;
    return Container(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [stageTop, c.grassSoft, stageEnd],
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(27, 20, 24, 10),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '当前角色',
                        style: TextStyle(
                          color: c.muted,
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 1.2,
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        skin?.name ?? '正在读取当前皮肤…',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: c.text,
                          fontSize: 21,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        skin == null
                            ? '离线皮肤与披风'
                            : '$modelLabel · ${skin.capePng == null ? '无披风' : '支持披风'} · $stageStateLabel',
                        style: TextStyle(fontSize: 11.5, color: c.text2),
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 7),
                  decoration: BoxDecoration(
                    color: c.card.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(17),
                    border: Border.all(color: c.card),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('3D', style: TextStyle(color: c.grassDeep, fontSize: 11, fontWeight: FontWeight.w800)),
                      const SizedBox(width: 6),
                      Text('可拖动旋转', style: TextStyle(color: c.text2, fontSize: 11)),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: ClipRect(
              child: ColoredBox(color: c.grassSoft, child: _buildViewer(c)),
            ),
          ),
          _buildViewerTools(c),
          _buildProfileDock(c),
        ],
      ),
    );
  }

  Widget _buildViewer(McColors c) {
    if (_viewerError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 18),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.view_in_ar_outlined, size: 42, color: c.muted),
              const SizedBox(height: 11),
              Text('3D 预览不可用', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: c.text)),
              const SizedBox(height: 7),
              SelectableText(
                _viewerError!,
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11.5, height: 1.55, color: c.muted),
              ),
              const SizedBox(height: 6),
              Text(
                '需要 Windows 自带的 Microsoft Edge WebView2 Runtime；皮肤库、编辑器和手动绘制仍可正常使用。',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 10.5, height: 1.5, color: c.muted),
              ),
            ],
          ),
        ),
      );
    }
    final viewer = _viewer;
    if (viewer == null && _viewerSuspended) {
      return _buildSuspendedViewer(c);
    }
    if (viewer == null) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2.2));
    }
    return Webview(viewer);
  }

  Widget _buildSuspendedViewer(McColors c) {
    final gameActive = _gameActive;
    return Center(
      key: const Key('home_viewer_suspended'),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32, vertical: 18),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _SkinFace(bytes: _skin?.skinPng),
            const SizedBox(height: 14),
            Text(
              gameActive ? '游戏运行中，3D 舞台已暂停' : '窗口已最小化，3D 舞台已暂停',
              style: TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w700,
                color: c.text,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              '后台 WebView2 已释放；回到首页时自动恢复，外层、披风、模型和动作保持。',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 11.5, height: 1.5, color: c.muted),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildViewerTools(McColors c) {
    final hasCape = _skin?.capePng != null;
    return Container(
      color: c.grassSoft,
      padding: const EdgeInsets.fromLTRB(16, 3, 16, 5),
      child: Center(
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              _HomeToolButton(label: '外层', icon: Icons.layers_outlined, selected: _showOuter, onTap: _toggleOuter),
              _HomeToolButton(label: '披风', icon: Icons.checkroom_outlined, selected: _showCape && hasCape, onTap: hasCape ? _toggleCape : null),
              _HomeToolButton(label: _slim ? '纤细' : '经典', icon: Icons.accessibility_new_rounded, selected: _slim, onTap: _toggleSlim),
              const _HomeToolDivider(),
              _HomeToolButton(label: '站立', selected: _animation == 'idle', onTap: () => _toggleAnimation('idle')),
              _HomeToolButton(label: '行走', selected: _animation == 'walk', onTap: () => _toggleAnimation('walk')),
              _HomeToolButton(label: '挥手', selected: _animation == 'wave', onTap: () => _toggleAnimation('wave')),
              const _HomeToolDivider(),
              _HomeToolButton(label: '自转', icon: Icons.sync_rounded, selected: _spin, onTap: _toggleSpin),
              _HomeToolButton(label: '复位', icon: Icons.center_focus_strong_outlined, onTap: _resetView),
              _HomeToolButton(
                label: '放大与导出',
                icon: Icons.open_in_full_rounded,
                onTap: _skin == null ? null : () => unawaited(_openFullPreview()),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildProfileDock(McColors c) {
    Widget item(String label, IconData icon, VoidCallback onTap, {bool primary = false, Key? key}) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2),
        child: TextButton.icon(
          key: key,
          onPressed: onTap,
          icon: Icon(icon, size: 18),
          label: Text(label),
          style: TextButton.styleFrom(
            foregroundColor: primary ? c.onGrass : c.text2,
            backgroundColor: primary ? c.grass : Colors.transparent,
            padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 10),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
            textStyle: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
          ),
        ),
      );
    }

    return Container(
      color: c.grassSoft,
      padding: const EdgeInsets.fromLTRB(16, 5, 16, 17),
      child: Center(
        child: Container(
          padding: const EdgeInsets.all(5),
          decoration: BoxDecoration(
            color: c.card.withValues(alpha: 0.9),
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: c.card),
            boxShadow: [BoxShadow(color: c.text.withValues(alpha: 0.12), blurRadius: 18, offset: const Offset(0, 7))],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              item('更换皮肤', Icons.checkroom_outlined, widget.onOpenSkinLibrary, primary: true, key: const Key('home_skin_library')),
              Container(width: 1, height: 23, margin: const EdgeInsets.symmetric(horizontal: 4), color: c.line),
              item('编辑外观', Icons.palette_outlined, widget.onOpenSkinEdit, key: const Key('home_skin_edit')),
              item('皮肤工坊', Icons.auto_awesome_outlined, widget.onOpenSkinCraft, key: const Key('home_skin_craft')),
            ],
          ),
        ),
      ),
    );
  }
}

class _HomeLaunchButton extends StatelessWidget {
  const _HomeLaunchButton({
    super.key,
    required this.title,
    required this.subtitle,
    required this.running,
    required this.busy,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final bool running;
  final bool busy;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final accent = running ? c.red : c.grass;
    return Material(
      color: c.card,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: accent, width: 1.6),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: busy ? null : onTap,
        child: SizedBox(
          height: 74,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              if (busy)
                SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: accent))
              else
                Text(title, style: TextStyle(color: accent, fontSize: 19, fontWeight: FontWeight.w700)),
              const SizedBox(height: 5),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 14),
                child: Text(
                  subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: c.muted, fontSize: 11.5),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _HomeOutlineButton extends StatelessWidget {
  const _HomeOutlineButton({super.key, required this.label, required this.onTap});
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return OutlinedButton(
      onPressed: onTap,
      style: OutlinedButton.styleFrom(
        foregroundColor: c.text,
        side: BorderSide(color: c.muted.withValues(alpha: 0.55), width: 1.25),
        minimumSize: const Size(0, 42),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
        textStyle: const TextStyle(fontSize: 13.5),
      ),
      child: Text(label),
    );
  }
}

class _HomeToolButton extends StatelessWidget {
  const _HomeToolButton({
    required this.label,
    required this.onTap,
    this.icon,
    this.selected = false,
  });

  final String label;
  final IconData? icon;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final enabled = onTap != null;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: TextButton.icon(
        onPressed: onTap,
        icon: icon == null ? const SizedBox.shrink() : Icon(icon, size: 15),
        label: Text(label),
        style: TextButton.styleFrom(
          foregroundColor: !enabled
              ? c.muted.withValues(alpha: 0.55)
              : selected
              ? c.grassDeep
              : c.text2,
          backgroundColor: selected ? c.grassSoft : Colors.transparent,
          padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
          minimumSize: const Size(0, 32),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(7)),
          textStyle: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }
}

class _HomeToolDivider extends StatelessWidget {
  const _HomeToolDivider();
  @override
  Widget build(BuildContext context) => Container(
        width: 1,
        height: 19,
        margin: const EdgeInsets.symmetric(horizontal: 6),
        color: McColors.of(context).line,
      );
}

class _SkinFace extends StatefulWidget {
  const _SkinFace({this.bytes});
  final Uint8List? bytes;

  @override
  State<_SkinFace> createState() => _SkinFaceState();
}

class _SkinFaceState extends State<_SkinFace> {
  ui.Image? _image;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(covariant _SkinFace oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.bytes, widget.bytes)) _load();
  }

  Future<void> _load() async {
    final bytes = widget.bytes;
    ui.Image? image;
    if (bytes != null) {
      image = await SkinPreviewImages.fromBytes(bytes, 'home-${identityHashCode(bytes)}');
    }
    if (mounted) setState(() => _image = image);
  }

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return Container(
      width: 80,
      height: 80,
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.line, width: 1.2),
        boxShadow: [BoxShadow(color: c.text.withValues(alpha: 0.10), blurRadius: 16, offset: const Offset(0, 8))],
      ),
      child: _image == null
          ? Icon(Icons.person_outline_rounded, color: c.muted, size: 44)
          : CustomPaint(painter: _SkinFacePainter(_image!)),
    );
  }
}

class _SkinFacePainter extends CustomPainter {
  const _SkinFacePainter(this.image);
  final ui.Image image;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..filterQuality = ui.FilterQuality.none
      ..isAntiAlias = false;
    canvas.drawImageRect(
      image,
      const Rect.fromLTWH(8, 8, 8, 8),
      Offset.zero & size,
      paint,
    );
  }

  @override
  bool shouldRepaint(covariant _SkinFacePainter oldDelegate) =>
      oldDelegate.image != image;
}
