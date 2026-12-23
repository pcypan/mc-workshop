/// 可拾取的 3D 皮肤视图：手绘页右侧那块「把部件拖到模型上」用的面板。
///
/// 它**不是**一个独立的 3D 编辑器：只做三件事——
///   1. 显示当前皮肤（`updateSkinTexture` 换图不换相机）；
///   2. 把屏幕坐标翻译成 64×64 的纹理格（页面里的 `pickTexel`）；
///   3. 给外面的 `DragTarget` 提供坐标。
/// 落点写像素仍然回到手绘页现有的 `_applyPart`，这里不碰任何像素数据。
///
/// 与 `SkinPreviewPage` 的区别：那个是全屏只读预览（带换模型/动画/自转的
/// 工具栏），这里用 `#edit` 让页面收起工具栏，因为拖放面板里不需要这些按钮。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart';
import 'package:webview_flutter_windows/webview_flutter_windows.dart';

import '../launcher/skin_view_assets.dart' show materializeSkinViewPage;

/// 一次拾取结果：命中哪一格、属于哪个部位、是内层还是外层。
class SkinTexelHit {
  const SkinTexelHit({
    required this.gx,
    required this.gy,
    required this.part,
    required this.outer,
  });

  final int gx;
  final int gy;

  /// head / body / rightArm / leftArm / rightLeg / leftLeg。
  final String part;
  final bool outer;

  /// 解析页面回传的 JSON。命中失败时返回 null（不是抛异常：拖动时未命中
  /// 模型是常态，状态栏提示一下就好）。
  static SkinTexelHit? tryParse(Object? raw) {
    dynamic data = raw;
    if (data is String) {
      try {
        data = jsonDecode(data);
      } catch (_) {
        return null;
      }
    }
    if (data is! Map) return null;
    if (data['hit'] != true) return null;
    final gx = data['gx'];
    final gy = data['gy'];
    if (gx is! num || gy is! num) return null;
    return SkinTexelHit(
      gx: gx.round().clamp(0, 63),
      gy: gy.round().clamp(0, 63),
      part: (data['part'] as String?) ?? '',
      outer: data['layer'] == 'outer',
    );
  }
}

/// 3D 涂画：页面推回来的指针阶段（按下 / 拖动 / 抬起）。
enum SkinPaintPhase { down, move, up }

/// 一次 3D 涂画事件：down/move 带命中的纹理格，up 不带。
class SkinPaintEvent {
  const SkinPaintEvent(this.phase, [this.hit]);

  final SkinPaintPhase phase;
  final SkinTexelHit? hit;

  /// 解析页面 postMessage 过来的消息（`{type:'paint', phase, hit, gx, ...}`）。
  /// 不是涂画消息或格式不对时返回 null。
  static SkinPaintEvent? tryParse(Object? raw) {
    dynamic data = raw;
    if (data is String) {
      try {
        data = jsonDecode(data);
      } catch (_) {
        return null;
      }
    }
    if (data is! Map) return null;
    if (data['type'] != 'paint') return null;
    final phase = switch (data['phase']) {
      'down' => SkinPaintPhase.down,
      'move' => SkinPaintPhase.move,
      'up' => SkinPaintPhase.up,
      _ => null,
    };
    if (phase == null) return null;
    return SkinPaintEvent(
      phase,
      phase == SkinPaintPhase.up ? null : SkinTexelHit.tryParse(data),
    );
  }
}

/// 3D 拖放视图。外面用 [GlobalKey<SkinPaint3dViewState>] 调 [pickAt]/[hoverAt]。
class SkinPaint3dView extends StatefulWidget {
  const SkinPaint3dView({
    super.key,
    this.skinPng,
    this.capePng,
    this.slim = false,
    this.height = 360,
    this.onUnavailable,
    this.onPaint,
    this.brushSize = 1,
  });

  /// 当前皮肤 PNG（64×64）。变化时只换纹理，相机视角保留。
  final Uint8List? skinPng;

  /// 可选披风（64×32）。
  final Uint8List? capePng;
  final bool slim;
  final double height;

  /// WebView2 运行时缺失等硬失败时回调（页面据此隐藏 3D 入口，2D 继续可用）。
  final void Function(String reason)? onUnavailable;

  /// 三期：3D 涂画事件（涂画模式开启时，左键在模型上按下/拖动/抬起）。
  final void Function(SkinPaintEvent event)? onPaint;

  /// 三期：笔刷尺寸（1..4），用于 3D 视图里的光标圈大小。
  final int brushSize;

  @override
  State<SkinPaint3dView> createState() => SkinPaint3dViewState();
}

/// 3D 视图的外部控制面：拾取、幽灵格、换纹理。
class SkinPaint3dViewState extends State<SkinPaint3dView> {
  WebviewController? _controller;
  bool _ready = false;
  bool _failed = false;
  String? _error;

  /// 同一时间只允许一个拾取在途：来回 await 会把队列堆成延迟。
  bool _pickInFlight = false;
  Offset? _pendingPick;
  SkinTexelHit? _lastHit;

  /// 最近一次成功推送的皮肤，用于判断要不要换纹理。
  int _pushedHash = 0;

  /// 三期：是否处于 3D 涂画模式（页面里左键落笔、右键旋转）。
  bool _paintMode = false;
  StreamSubscription<dynamic>? _msgSub;

  SkinTexelHit? get lastHit => _lastHit;
  bool get available => _ready && !_failed;
  bool get paintMode => _paintMode;

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void didUpdateWidget(covariant SkinPaint3dView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final png = widget.skinPng;
    final capeChanged = widget.capePng?.hashCode != _pushedCapeHash &&
        !identical(widget.capePng, oldWidget.capePng);
    if (png != null &&
        !identical(png, oldWidget.skinPng) &&
        png.hashCode != _pushedHash) {
      _pushTexture();
    } else if (capeChanged && _ready) {
      // 只换了披风（改披风颜色、切到另一张带披风的候选）：皮肤不动也要推。
      _pushTexture();
    }
    if (widget.brushSize != oldWidget.brushSize && _paintMode) {
      _applyBrushSize();
    }
  }

  @override
  void dispose() {
    _msgSub?.cancel();
    _controller?.dispose();
    super.dispose();
  }

  Future<void> _init() async {
    try {
      final pageUri = await materializeSkinViewPage();
      final controller = WebviewController();
      await controller.initialize();
      await controller.setBackgroundColor(const Color(0xFF1B1D24));
      await controller.setZoomFactor(1.0);
      if (!mounted) {
        await controller.dispose();
        return;
      }
      setState(() => _controller = controller);
      // 三期：页面用 chrome.webview.postMessage 推涂画事件（按下/拖动/抬起）。
      _msgSub = controller.webMessage.listen(
        _onWebMessage,
        onError: (Object _) {},
      );
      // #edit：页面收起标题条与工具栏，只留模型和拾取
      await controller.loadUrl('${pageUri.toString()}#edit');
      // loadUrl 返回时脚本不一定跑完，轮询等 loadSkin 就绪
      for (var i = 0; i < 75; i++) {
        try {
          final ok = await controller
              .executeScript('typeof window.pickTexel === "function"');
          if (ok == true) {
            if (!mounted) return;
            setState(() => _ready = true);
            await _pushTexture();
            if (_paintMode) await setPaintMode(true, brushSize: widget.brushSize);
            return;
          }
        } catch (_) {
          // 页面未就绪时 executeScript 会抛，继续等
        }
        await Future<void>.delayed(const Duration(milliseconds: 80));
      }
      _fail('3D 页面未在 6 秒内就绪（WebView2 运行时可能缺失）');
    } catch (e) {
      _fail('$e');
    }
  }

  void _fail(String reason) {
    if (!mounted) return;
    setState(() {
      _failed = true;
      _error = reason;
    });
    widget.onUnavailable?.call(reason);
  }

  Future<void> _pushTexture() async {
    final c = _controller;
    final png = widget.skinPng;
    if (c == null || png == null || !_ready) return;
    _pushedHash = png.hashCode;
    final capeChanged = widget.capePng?.hashCode != _pushedCapeHash;
    final url = 'data:image/png;base64,${base64Encode(png)}';
    try {
      // 首次必须走 loadSkin（要建模型）；之后只用 updateSkinTexture 换图，
      // 免得把用户转好的视角弹回去。
      if (_firstPush) {
        await c.executeScript('window.loadSkin(${jsonEncode({
          'dataUrl': url,
          'capeUrl': widget.capePng == null
              ? ''
              : 'data:image/png;base64,${base64Encode(widget.capePng!)}',
          'name': '',
          'model': widget.slim ? 'slim' : 'classic',
          'outer': true,
          'spin': false,
        })});');
        _firstPush = false;
      } else {
        await c.executeScript('window.updateSkinTexture(${jsonEncode(url)});');
        // 披风在独立的 capeCanvas 上，换皮肤不会带走它。直绘那条「每轮重
        // 生成」的循环里披风可能新增/删除/换色，必须单独推一次，否则预览
        // 会一直挂着上一版的披风（没有就显旧披风，有了还是不显）。
        if (capeChanged) {
          final capeUrl = widget.capePng == null
              ? ''
              : 'data:image/png;base64,${base64Encode(widget.capePng!)}';
          await c.executeScript(
              'window.updateCapeTexture(${jsonEncode(capeUrl)});');
        }
      }
      _pushedCapeHash = widget.capePng?.hashCode;
    } catch (_) {
      // 换图失败不影响拾取，下一次编辑会再试
    }
  }

  bool _firstPush = true;

  /// 上一次成功推给页面的披风指纹，用来判断这次要不要单独刷新披风。
  int? _pushedCapeHash;

  /// 拾取一格。返回 null 表示没命中模型或被节流跳过。
  Future<SkinTexelHit?> pickAt(Offset local, {bool force = false}) async {
    final c = _controller;
    if (c == null || !_ready) return null;
    if (_pickInFlight && !force) {
      _pendingPick = local;
      return null;
    }
    _pickInFlight = true;
    SkinTexelHit? hit;
    try {
      final raw = await c.executeScript('window.pickTexel(${local.dx}, ${local.dy});');
      hit = SkinTexelHit.tryParse(raw);
      _lastHit = hit;
    } catch (_) {
      hit = null;
    } finally {
      _pickInFlight = false;
    }
    final pending = _pendingPick;
    if (pending != null) {
      _pendingPick = null;
      unawaited(pickAt(pending, force: true));
    }
    return hit;
  }

  /// 悬停：拾取并在页面里直接画幽灵格（省一次往返）。
  Future<SkinTexelHit?> hoverAt(Offset local) async {
    final c = _controller;
    if (c == null || !_ready) return null;
    if (_pickInFlight) return null;
    _pickInFlight = true;
    try {
      final raw = await c.executeScript('window.hoverTexel(${local.dx}, ${local.dy});');
      final hit = SkinTexelHit.tryParse(raw);
      _lastHit = hit;
      return hit;
    } catch (_) {
      return null;
    } finally {
      _pickInFlight = false;
    }
  }

  /// 页面推来的消息：只关心 `{type:'paint'}`，其余（如宿主自定义消息）忽略。
  void _onWebMessage(dynamic msg) {
    final ev = SkinPaintEvent.tryParse(msg);
    if (ev == null) return;
    widget.onPaint?.call(ev);
  }

  /// 三期：开关 3D 涂画。开启后左键在模型上落笔、右键拖动旋转；
  /// 关闭恢复默认的左键旋转。页面未就绪时只记状态，就绪后自动补发。
  Future<void> setPaintMode(bool on, {int? brushSize}) async {
    _paintMode = on;
    final c = _controller;
    if (c == null || !_ready) return;
    final size = brushSize ?? widget.brushSize;
    try {
      await c.executeScript('window.setPaintMode(${on ? 'true' : 'false'}, $size);');
    } catch (_) {
      // 页面脚本出错不抛给上层：下一次切换会再试
    }
  }

  Future<void> _applyBrushSize() async {
    final c = _controller;
    if (c == null || !_ready) return;
    try {
      await c.executeScript('window.setPaintBrushSize(${widget.brushSize});');
    } catch (_) {}
  }

  Future<void> clearHover() async {
    try {
      await _controller?.executeScript('window.clearHover();');
    } catch (_) {}
  }

  /// 外层（帽子/外套/外袖/外裤）显隐。
  ///
  /// 射线永远先撞到最外层网格，所以外层一开着就拾不到内层——想涂内层皮肤
  /// 必须先在 3D 上把它关掉，否则用户点了半天改的全是外套。
  Future<void> setOuter(bool visible) async {
    _outerVisible = visible;
    try {
      await _controller?.executeScript('window.setOption("outer", $visible);');
    } catch (_) {}
  }

  bool _outerVisible = true;

  /// 自检：返回 (通过数, 总数, 头部正面是否落对)。
  Future<String> selfTest() async {
    final c = _controller;
    if (c == null || !_ready) return '3D 视图未就绪';
    try {
      final raw = await c.executeScript('JSON.stringify(window.__pickSelfTest());');
      final text = raw is String ? raw : '$raw';
      final data = jsonDecode(text);
      if (data is Map) {
        final head = data['headFront'];
        final headText = head is Map
            ? '头部正面 → (${head['gx']},${head['gy']}) ${head['pass'] == true ? '通过' : '不通过'}'
            : '头部正面未测';
        final layer = _outerVisible ? '外层' : '内层';
        return '拾取$layer · 部位 ${data['partPass']}/${data['partTotal']} · $headText';
      }
      return text;
    } catch (e) {
      return '自检失败：$e';
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = _controller;
    return SizedBox(
      height: widget.height,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: const Color(0xFF1B1D24),
          borderRadius: BorderRadius.circular(6),
        ),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: _failed || c == null
              ? Center(
                  child: Text(
                    _failed
                        ? '3D 落点不可用：${_error ?? '未知原因'}\n2D 画布与部件拖放不受影响'
                        : '正在加载 3D 模型…',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Color(0xFF9AA0AD), fontSize: 12),
                  ),
                )
              : Webview(c),
        ),
      ),
    );
  }
}