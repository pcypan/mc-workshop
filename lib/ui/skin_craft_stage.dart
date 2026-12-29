/// 皮肤工坊右侧的真实 3D 舞台。
///
/// 之前这里只是用 2D 小人冒充 3D，`3D 可拖动旋转` 和底部「站立 / 行走 /
/// 挥手 / 2D 正反面」全是不能点的装饰，看起来像坏按钮。这里直接复用
/// 皮肤库内嵌舞台同一套 WebView2 + skinview3d：可拖拽旋转、滚轮缩放，
/// 底部动作按钮真正调用 `window.setOption("anim", ...)`，2D 按钮切到
/// 正反面预览。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter_windows/webview_flutter_windows.dart';

import '../launcher/skin_service.dart' show SkinModel;
import '../launcher/skin_view_assets.dart' show materializeSkinViewPage;
import 'skin_preview.dart' show SkinFigure;

const Color _kStageBg = Color(0xFFEAF4FF);
const Color _kInk = Color(0xFF1F3850);
const Color _kMuted = Color(0xFF6B859E);
const Color _kBlue = Color(0xFF1F5FBF);

class SkinCraftStage extends StatefulWidget {
  const SkinCraftStage({
    super.key,
    required this.skinPng,
    this.capePng,
    required this.slim,
    required this.name,
    required this.revision,
  });

  final Uint8List skinPng;
  final Uint8List? capePng;
  final bool slim;
  final String name;

  /// 皮肤内容变化标识（换图/改色后变化），变化即重新推给 3D 视图。
  final String revision;

  @override
  State<SkinCraftStage> createState() => SkinCraftStageState();
}

class SkinCraftStageState extends State<SkinCraftStage> {
  WebviewController? _viewer;
  String? _error;
  bool _pushing = false;
  bool _pendingPush = false;
  bool _show2d = false;
  String _animation = 'idle';

  bool get _hasCape => widget.capePng != null;

  @override
  void initState() {
    super.initState();
    unawaited(_initialize());
  }

  @override
  void didUpdateWidget(covariant SkinCraftStage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.revision != widget.revision ||
        oldWidget.slim != widget.slim ||
        oldWidget.name != widget.name ||
        oldWidget.capePng != widget.capePng) {
      unawaited(_pushSkin());
    }
  }

  @override
  void dispose() {
    _viewer?.dispose();
    super.dispose();
  }

  Future<void> _initialize() async {
    try {
      final pageUri = await materializeSkinViewPage();
      final controller = WebviewController();
      await controller.initialize();
      await controller.setBackgroundColor(_kStageBg);
      await controller.setZoomFactor(1.0);
      if (!mounted) {
        await controller.dispose();
        return;
      }
      setState(() => _viewer = controller);
      final url = pageUri.toString();
      await controller.loadUrl(
        '$url${url.contains('?') ? '&' : '?'}embed=1',
      );
      await _pushSkin();
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    }
  }

  Future<void> _retry() async {
    final old = _viewer;
    _viewer = null;
    setState(() {
      _error = null;
      _pushing = false;
      _pendingPush = false;
    });
    try {
      await old?.dispose();
    } catch (_) {}
    if (mounted) await _initialize();
  }

  Future<void> _pushSkin() async {
    final c = _viewer;
    if (c == null) return;
    if (_pushing) {
      _pendingPush = true;
      return;
    }
    _pushing = true;
    try {
      final payload = jsonEncode({
        'dataUrl': 'data:image/png;base64,${base64Encode(widget.skinPng)}',
        'capeUrl': widget.capePng == null
            ? ''
            : 'data:image/png;base64,${base64Encode(widget.capePng!)}',
        'name': widget.name,
        'model': widget.slim ? 'slim' : 'classic',
        'outer': true,
        'spin': false,
      });
      for (var i = 0; i < 75; i++) {
        try {
          final ok = await c.executeScript(
            'typeof window.loadSkin === "function"',
          );
          if (ok == true) {
            await c.executeScript('window.loadSkin($payload);');
            // 等贴图和披风加载完成，再套用当前动作/披风状态。
            await Future<void>.delayed(const Duration(milliseconds: 100));
            await _applyState();
            if (mounted && _error != null) {
              setState(() => _error = null);
            }
            return;
          }
        } catch (_) {}
        await Future<void>.delayed(const Duration(milliseconds: 80));
      }
      if (mounted) {
        setState(() => _error = '3D 预览脚本未在 6 秒内就绪');
      }
    } catch (e) {
      if (mounted) setState(() => _error = '$e');
    } finally {
      _pushing = false;
      if (_pendingPush && mounted) {
        _pendingPush = false;
        unawaited(_pushSkin());
      }
    }
  }

  Future<void> _applyState() async {
    final c = _viewer;
    if (c == null) return;
    Future<void> call(String script) async {
      try {
        await c.executeScript(script);
      } catch (_) {}
    }

    await call('window.setOption("outer", true);');
    await call('window.setOption("cape", ${_hasCape ? 'true' : 'false'});');
    await call('window.setOption("spin", false);');
    await call(
      'window.setOption("model", ${jsonEncode(widget.slim ? 'slim' : 'classic')});',
    );
    await call('window.setOption("anim", ${jsonEncode(_animation)});');
  }

  void _selectAnimation(String value) {
    final was2d = _show2d;
    setState(() {
      _show2d = false;
      _animation = (!was2d && _animation == value) ? 'none' : value;
    });
    unawaited(_runJs('window.setOption("anim", ${jsonEncode(_animation)});'));
  }

  Future<void> _runJs(String script) async {
    try {
      await _viewer?.executeScript(script);
    } catch (_) {}
  }

  /// 供外层预览卡顶部「复位视角」调用。
  void resetView() {
    unawaited(_runJs('document.getElementById("btnReset").click();'));
  }

  void _toggle2d() {
    setState(() => _show2d = !_show2d);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ClipRect(
            child: IndexedStack(
              index: _show2d ? 1 : 0,
              children: [
                ColoredBox(color: _kStageBg, child: _build3d()),
                _build2d(),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Center(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Container(
                padding: const EdgeInsets.all(4),
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: 0.88),
                  borderRadius: BorderRadius.circular(11),
                  border: Border.all(color: Colors.white),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x1835638F),
                      blurRadius: 12,
                      offset: Offset(0, 4),
                    ),
                  ],
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    _tool(
                      key: const Key('skin_craft_stage_idle'),
                      label: '站立',
                      icon: Icons.accessibility_new_rounded,
                      selected: !_show2d && _animation == 'idle',
                      onTap: () => _selectAnimation('idle'),
                    ),
                    _tool(
                      key: const Key('skin_craft_stage_walk'),
                      label: '行走',
                      icon: Icons.directions_walk_rounded,
                      selected: !_show2d && _animation == 'walk',
                      onTap: () => _selectAnimation('walk'),
                    ),
                    _tool(
                      key: const Key('skin_craft_stage_wave'),
                      label: '挥手',
                      icon: Icons.waving_hand_outlined,
                      selected: !_show2d && _animation == 'wave',
                      onTap: () => _selectAnimation('wave'),
                    ),
                    _tool(
                      key: const Key('skin_craft_stage_2d'),
                      label: '2D 正反面',
                      icon: Icons.crop_portrait_rounded,
                      selected: _show2d,
                      onTap: _toggle2d,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _build3d() {
    if (_error != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.view_in_ar_outlined, size: 40, color: _kMuted),
              const SizedBox(height: 10),
              const Text(
                '3D 舞台暂不可用',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w700,
                  color: _kInk,
                ),
              ),
              const SizedBox(height: 6),
              SelectableText(
                _error!,
                textAlign: TextAlign.center,
                style: const TextStyle(
                  fontSize: 10.5,
                  height: 1.5,
                  color: _kMuted,
                ),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                key: const Key('skin_craft_stage_retry'),
                onPressed: _retry,
                icon: const Icon(Icons.refresh, size: 15),
                label: const Text('重试'),
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(0, 32),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  textStyle: const TextStyle(fontSize: 11.5),
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                '需要 Microsoft Edge WebView2 Runtime',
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

  Widget _build2d() {
    return ColoredBox(
      color: _kStageBg,
      child: LayoutBuilder(
        builder: (context, box) {
          final h = (box.maxHeight - 24).clamp(160.0, 360.0);
          final w = h / 2;
          return Center(
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                SkinFigure(
                  key: const Key('skin_craft_stage_front'),
                  bytes: widget.skinPng,
                  cacheKey: 'craft_stage_front_${widget.revision}',
                  model: widget.slim ? SkinModel.slim : SkinModel.classic,
                  showOuter: true,
                  width: w,
                  height: h,
                ),
                const SizedBox(width: 24),
                SkinFigure(
                  key: const Key('skin_craft_stage_back'),
                  bytes: widget.skinPng,
                  cacheKey: 'craft_stage_back_${widget.revision}',
                  model: widget.slim ? SkinModel.slim : SkinModel.classic,
                  back: true,
                  showOuter: true,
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

  Widget _tool({
    Key? key,
    required String label,
    required IconData icon,
    required bool selected,
    VoidCallback? onTap,
  }) {
    final fg = onTap == null
        ? const Color(0xFF9FB1C3)
        : selected
            ? _kBlue
            : const Color(0xFF4F6E89);
    return TextButton.icon(
      key: key,
      onPressed: onTap,
      icon: Icon(icon, size: 14, color: fg),
      label: Text(label),
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 30),
        padding: const EdgeInsets.symmetric(horizontal: 9),
        foregroundColor: fg,
        backgroundColor:
            selected ? Colors.white.withValues(alpha: 0.85) : Colors.transparent,
        textStyle: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w600),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
        ),
      ),
    );
  }
}
