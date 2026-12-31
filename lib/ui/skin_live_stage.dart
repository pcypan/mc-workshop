/// 皮肤库内嵌 3D 舞台（效果图 11）。
///
/// 复用首页同一套 WebView2 + skinview3d 资源；整页壳与操作条在皮肤页里，
/// 这里只负责读取当前皮肤、把贴图推给 3D 视图并提供动作/复位控制。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter_windows/webview_flutter_windows.dart';

import '../core/app_config.dart';
import '../launcher/builtin_skin_service.dart';
import '../launcher/skin_preview_page.dart';
import '../launcher/skin_service.dart';
import '../launcher/skin_view_assets.dart';
import 'skin_preview.dart' show SkinFigure;

const Color _kStage = Color(0xFFEAF4FF);
const Color _kBlueDeep = Color(0xFF1F5FBF);
const Color _kInk = Color(0xFF1F3850);
const Color _kMuted = Color(0xFF6B859E);

class SkinLiveStage extends StatefulWidget {
  const SkinLiveStage({
    super.key,
    required this.cfg,
    this.reloadToken = 0,
  });

  final AppConfig cfg;
  final int reloadToken;

  @override
  State<SkinLiveStage> createState() => _SkinLiveStageState();
}

class _SkinLiveStageState extends State<SkinLiveStage> {
  WebviewController? _viewer;
  SkinPreviewRequest? _skin;
  String? _viewerError;
  bool _pushing = false;

  bool _showOuter = true;
  bool _showCape = true;
  bool _spin = false;
  bool _slim = false;
  bool _show2d = false;
  String _animation = 'none';
  bool _tickerOn = true;

  /// 初始化代次：TickerMode 关→开会重新触发 _initialize，若上一轮初始化
  /// 还在 await 中，旧协程凭此自判过期并销毁自己创建的 controller，
  /// 避免两个并发初始化互相覆盖 _viewer 造成 WebView2 泄漏。
  int _initEpoch = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_initialize());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 被不透明路由（皮肤工坊 / 编辑器 / 手绘页）盖住时 TickerMode 会关闭：
    // 此时销毁 WebView，返回后重建，避免后台 3D 渲染拖慢上层页面。
    final on = TickerMode.valuesOf(context).enabled;
    if (on != _tickerOn) {
      _tickerOn = on;
      if (!on) {
        _initEpoch++; // 让在途的旧初始化协程自判过期
        _disposeViewer();
      } else if (_viewer == null && _viewerError == null) {
        _initEpoch++;
        unawaited(_initialize());
      }
    }
  }

  void _disposeViewer() {
    final v = _viewer;
    _viewer = null;
    _pushing = false;
    if (v != null) unawaited(v.dispose());
  }

  @override
  void didUpdateWidget(covariant SkinLiveStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.reloadToken != widget.reloadToken) {
      unawaited(_refreshSkin());
    }
  }

  @override
  void dispose() {
    _disposeViewer();
    super.dispose();
  }

  Future<void> _initialize() async {
    final epoch = _initEpoch;
    bool stale() => !mounted || !_tickerOn || epoch != _initEpoch;
    try {
      await _loadCurrentSkin();
      if (stale()) return;
      final pageUri = await materializeSkinViewPage();
      if (stale()) return;
      if (_viewer != null) return;
      final controller = WebviewController();
      try {
        await controller.initialize();
        await controller.setBackgroundColor(_kStage);
        await controller.setZoomFactor(1.0);
      } catch (_) {
        await controller.dispose();
        rethrow;
      }
      if (stale()) {
        await controller.dispose();
        return;
      }
      setState(() => _viewer = controller);
      final url = pageUri.toString();
      await controller.loadUrl('$url${url.contains('?') ? '&' : '?'}embed=1');
      await _pushSkin();
    } catch (e) {
      if (mounted && !stale()) setState(() => _viewerError = '$e');
    }
  }

  Future<void> _refreshSkin() async {
    try {
      await _loadCurrentSkin();
      if (_viewer != null) await _pushSkin();
    } catch (e) {
      if (mounted) setState(() => _viewerError = '$e');
    }
  }

  Future<void> _loadCurrentSkin() async {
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
      _slim = request?.slim ?? false;
      _showCape = request?.capePng != null;
      _showOuter = true;
      _animation = 'none';
      _spin = false;
    });
  }

  Future<void> _pushSkin() async {
    if (_pushing) return;
    final c = _viewer;
    final r = _skin;
    if (c == null || r == null) return;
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
        try {
          final ok = await c.executeScript(
            'typeof window.loadSkin === "function"',
          );
          if (ok == true) {
            await c.executeScript('window.loadSkin($payload);');
            await Future<void>.delayed(const Duration(milliseconds: 80));
            await _applyViewerState();
            if (mounted && _viewerError != null) {
              setState(() => _viewerError = null);
            }
            return;
          }
        } catch (_) {}
        await Future<void>.delayed(const Duration(milliseconds: 80));
      }
      throw TimeoutException('3D 预览脚本未在 6 秒内就绪');
    } catch (e) {
      if (mounted) {
        setState(() {
          _viewerError = '$e\n'
              '可能是 WebView2 运行时缺失，或 assets/skinview3d 资源不完整。';
        });
      }
    } finally {
      _pushing = false;
    }
  }

  Future<void> _applyViewerState() async {
    final c = _viewer;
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

  void _toggleAnimation(String value) {
    setState(() {
      _show2d = false;
      _animation = _animation == value ? 'none' : value;
    });
    unawaited(_applyViewerState());
  }

  void _toggle2d() {
    setState(() => _show2d = !_show2d);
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

  @override
  Widget build(BuildContext context) {
    final hasCape = _skin?.capePng != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ClipRect(
            key: const Key('skin_current_3d'),
            child: !_tickerOn
                ? _build2d()
                : IndexedStack(
                    index: _show2d ? 1 : 0,
                    children: [
                      ColoredBox(color: _kStage, child: _buildViewer()),
                      _build2d(),
                    ],
                  ),
          ),
        ),
        Container(
          color: _kStage,
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 2),
          child: Center(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _tool('站立', selected: _animation == 'idle',
                      onTap: () => _toggleAnimation('idle')),
                  _tool('行走', selected: _animation == 'walk',
                      onTap: () => _toggleAnimation('walk')),
                  _tool('挥手', selected: _animation == 'wave',
                      onTap: () => _toggleAnimation('wave')),
                  _tool(
                    '外层',
                    icon: Icons.layers_outlined,
                    selected: _showOuter,
                    onTap: _toggleOuter,
                  ),
                  _tool(
                    '披风',
                    selected: _showCape && hasCape,
                    onTap: hasCape ? _toggleCape : null,
                  ),
                ],
              ),
            ),
          ),
        ),
        Container(
          color: _kStage,
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
          child: Center(
            child: Container(
              padding: const EdgeInsets.all(4),
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.92),
                borderRadius: BorderRadius.circular(11),
                border: Border.all(color: Colors.white),
                boxShadow: const [
                  BoxShadow(
                    color: Color(0x2435638F),
                    blurRadius: 16,
                    offset: Offset(0, 6),
                  ),
                ],
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  _dock('复位视角', Icons.refresh_rounded, _resetView),
                  Container(
                    width: 1,
                    height: 18,
                    margin: const EdgeInsets.symmetric(horizontal: 3),
                    color: const Color(0xFFDCE7F0),
                  ),
                  _dock(
                    '2D 正反面',
                    Icons.crop_portrait_rounded,
                    _toggle2d,
                    key: const Key('skin_current_preview'),
                    selected: _show2d,
                  ),
                  Container(
                    width: 1,
                    height: 18,
                    margin: const EdgeInsets.symmetric(horizontal: 3),
                    color: const Color(0xFFDCE7F0),
                  ),
                  _dock(
                    '模型与动作',
                    Icons.accessibility_new_rounded,
                    () => unawaited(_openFullPreview()),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _build2d() {
    final skin = _skin;
    if (skin == null) {
      return const ColoredBox(
        color: _kStage,
        child: Center(child: CircularProgressIndicator(strokeWidth: 2.2)),
      );
    }
    return ColoredBox(
      color: _kStage,
      child: LayoutBuilder(
        builder: (context, box) {
          final h = (box.maxHeight - 24).clamp(160.0, 360.0);
          final w = h / 2;
          final rev = '${skin.name}_${widget.reloadToken}';
          return Center(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                SkinFigure(
                  key: const Key('skin_current_2d_front'),
                  bytes: skin.skinPng,
                  cacheKey: 'live_front_$rev',
                  model: skin.slim ? SkinModel.slim : SkinModel.classic,
                  showOuter: _showOuter,
                  width: w,
                  height: h,
                ),
                const SizedBox(width: 24),
                SkinFigure(
                  key: const Key('skin_current_2d_back'),
                  bytes: skin.skinPng,
                  cacheKey: 'live_back_$rev',
                  model: skin.slim ? SkinModel.slim : SkinModel.classic,
                  back: true,
                  showOuter: _showOuter,
                  width: w,
                  height: h,
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _buildViewer() {
    if (_viewerError != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 14),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.view_in_ar_outlined, size: 40, color: _kMuted),
              const SizedBox(height: 10),
              const Text(
                '3D 预览暂不可用',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: _kInk,
                ),
              ),
              const SizedBox(height: 6),
              SelectableText(
                _viewerError!,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 10.5,
                  height: 1.5,
                  color: _kMuted,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                '右键「3D 预览」可在独立窗口查看；需要 Microsoft Edge WebView2 Runtime。',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 10, color: Color(0xFF7F90A0)),
              ),
            ],
          ),
        ),
      );
    }
    final c = _viewer;
    if (c == null) {
      return const Center(child: CircularProgressIndicator(strokeWidth: 2.2));
    }
    return Webview(c);
  }

  Widget _tool(
    String label, {
    IconData? icon,
    required bool selected,
    VoidCallback? onTap,
  }) {
    final fg = onTap == null
        ? const Color(0xFF9FB1C3)
        : selected
            ? _kBlueDeep
            : const Color(0xFF4F6E89);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2),
      child: TextButton.icon(
        onPressed: onTap,
        icon: icon == null
            ? const SizedBox.shrink()
            : Icon(icon, size: 13, color: fg),
        label: Text(label),
        style: TextButton.styleFrom(
          minimumSize: const Size(0, 28),
          padding: const EdgeInsets.symmetric(horizontal: 8),
          foregroundColor: fg,
          backgroundColor: selected
              ? Colors.white.withValues(alpha: 0.85)
              : Colors.transparent,
          textStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(7),
          ),
        ),
      ),
    );
  }

  Widget _dock(
    String label,
    IconData icon,
    VoidCallback? onTap, {
    Key? key,
    bool selected = false,
  }) {
    return TextButton.icon(
      key: key,
      onPressed: onTap,
      icon: Icon(
        icon,
        size: 14,
        color: selected ? _kBlueDeep : const Color(0xFF3E607F),
      ),
      label: Text(label),
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 30),
        padding: const EdgeInsets.symmetric(horizontal: 9),
        foregroundColor: selected ? _kBlueDeep : const Color(0xFF3E607F),
        backgroundColor:
            selected ? Colors.white.withValues(alpha: 0.85) : Colors.transparent,
        textStyle: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
    );
  }
}