/// 手动像素绘制器：直接在 64×64 UV 画布上逐像素画皮肤。
///
/// 为什么需要它：AI 生成与图片制作都是「一键出图」，工具链本身没法表达
/// 「我只想把左袖这里改深一点」这类精确修改。这个页给的是最底层的那层
/// 界面 —— 真正的 64×64 像素格子，笔刷、取色、撤销、部位定位全部到位，
/// 画完直接复用现有的保存 / 3D 预览链路。
///
/// 坐标系说明（Minecraft 皮肤 UV，64×64）：
/// - 内层（"base"，就是角色本体）：头部 (0,0)-(32,16)、身体 (16,16)-(40,32)、
///   右臂 (40,16)-(56,32)、左臂 (32,48)-(48,64)、右腿 (0,16)-(16,32)、
///   左腿 (16,48)-(32,64)。
/// - 外层（"outer"，即帽子/外套那层半格厚壳）：见 [kOuterBlocks]。
///
/// 两层是同一张 64×64 图的两个「区域」，不是两张图 —— 所以本页只有一块画布，
/// 靠部位定位按钮跳转。
library;

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../core/skin_part_pool.dart';
import '../ui/color_picker_dialog.dart';
import '../ui/draggable_app_bar.dart';
import '../ui/theme.dart';
import '../ui/wheel_scroll.dart';
import '../launcher/pixel_skin_painter.dart';
import '../launcher/skin_service.dart' show SkinModel;
import 'skin_draft_store.dart';
import 'skin_edit_layers.dart';
import 'pixel_checker.dart';
import 'skin_edit_preview.dart';
import 'skin_history_strip.dart';
import 'skin_layers.dart';
import 'skin_paint_3d_view.dart';
import 'skin_trace_math.dart';
import 'skin_uv_faces.dart';
import 'skin_uv_wrap.dart';
import 'uv_paint_ops.dart';


part 'manual_skin_painter_models.dart';
part 'manual_skin_painter_layout.dart';
part 'manual_skin_painter_layout_layers.dart';
part 'manual_skin_painter_layout_panels.dart';
part 'manual_skin_painter_layout_toolbar.dart';
part 'manual_skin_painter_layout_wide_toolbar.dart';
part 'manual_skin_painter_layout_brush.dart';
part 'manual_skin_painter_canvas.dart';
part 'manual_skin_painter_shelf.dart';
part 'manual_skin_painter_painters.dart';
part 'manual_skin_painter_edit_state.dart';
part 'manual_skin_painter_painting.dart';
part 'manual_skin_painter_save_ops.dart';
part 'manual_skin_painter_3d_trace.dart';

class _ManualSkinPainterPageState extends State<ManualSkinPainterPage> {
  // ===== 五期：绘制图层（仅皮肤层；披风仍是独立单层）=====
  //
  // 层序自下而上：下标 0 是最底层、末尾是最上层。默认只有 1 层，老流程无感。
  late List<SkinLayer> _skinLayers;
  int _activeSkinLayer = 0;
  int _skinLayerSeq = 1;
  bool _layersPanelOpen = false;

  SkinLayer get _activeSkinLayerObj => _skinLayers[_activeSkinLayer];

  /// 64×64×4 的 RGBA 像素——始终指向**当前活动图层**的缓冲：
  /// 皮肤模式 = 活动绘制层的像素；披风模式 = [_capePixels]。
  /// 所有绘制函数直接原地改它；切层只换索引，绘制代码因此无需关心图层。
  Uint8List get _pixels => _layer == SkinEditLayer.cape
      ? _capePixels!
      : _skinLayers[_activeSkinLayer].pixels;

  /// 皮肤可见层合成图（预览 / 3D / 草稿用；未做内层归一）。
  Uint8List get _skinComposite => compositeSkinLayers(_skinLayers);

  /// 皮肤导出缓冲：合成 + 内层不透明归一（Java 版内层不允许透明）。
  Uint8List get _skinExportBuffer => normalizeInnerOpaque(_skinComposite);

  /// 画布显示的像素：对比模式看原图，否则披风看披风、皮肤看可见层合成。
  Uint8List get _displayPixels {
    if (_showOriginal) {
      return _layer == SkinEditLayer.cape
          ? (_origCapePixels ?? _pixels)
          : (_origSkinPixels ?? _pixels);
    }
    return _layer == SkinEditLayer.cape ? _pixels : _skinComposite;
  }

  /// 两层各自的持久缓冲：披风为 null 表示这张皮肤没有披风。
  Uint8List? _capePixels;
  SkinEditLayer _layer = SkinEditLayer.skin;
  SkinModel _model = SkinModel.classic;

  // 实时预览（换笔后重新编码 PNG）。
  Uint8List? _previewPng;
  Uint8List? _capePreviewPng;
  String _previewKey = '';

  // ===== 原图对比 =====
  Uint8List? _origSkinPixels;
  Uint8List? _origCapePixels;
  bool _showOriginal = false;

  // ===== 缩放 / 平移 / 悬停信息 =====
  double _zoom = 1.0;
  Offset _pan = Offset.zero;
  bool _spaceDown = false;
  bool _panning = false;
  Offset _panStartLocal = Offset.zero;
  Offset _panStartOffset = Offset.zero;
  (int, int)? _hoverCell;
  static const double _maxZoom = 6.0;
  // 缩放下限：画布容器固定尺寸，zoom<1 时内容整体缩小、居中留白——
  // 之前下限锁 1.0，滚轮缩小没有任何反应（用户只能放大不能缩小）。
  static const double _minZoom = 0.25;

  // ===== 第二画笔色 / 自动色阶 / 皮肤主色 =====
  Color _brush2 = const Color(0xFFFFFFFF);
  List<ui.Color> _toneRamp = const [];
  List<({ui.Color color, int count})> _skinPalette = const [];

  // ===== 油漆桶选项 =====
  double _fillTolerance = 0; // 每通道允许差 0..48
  bool _fillLimitFace = false; // 只填充点击处所在 UV 面

  // ===== 按色系替换面板 =====
  bool _recolorPanelOpen = false;
  bool _brushAdvOpen = false;
  bool _leftPanelCollapsed = false;
  Color _recolorSrc = const Color(0xFF3A6EA5);
  Color _recolorDst = const Color(0xFFCC3344);
  double _recolorHue = 22;
  double _recolorSat = 0.20;
  bool _recolorLimitFocus = true;
  Uint8List? _recolorMask;
  int _recolorCount = 0;

  // ===== 视图过滤 / 接缝提示 =====
  int _layerView = 0; // 0 全部 / 1 只看内层 / 2 只看外层
  bool _showSeams = false;

  // ===== 选区与变换 =====
  Uint8List? _selectionMask;
  SelectionClipboard? _clipboard;
  (int, int)? _selStart;
  (int, int)? _selEnd;
  List<(int, int)> _lassoPoints = [];
  bool _movingSelection = false;
  Uint8List? _moveBeforePixels;
  Uint8List? _moveBeforeMask;
  (int, int)? _moveStart;

  // ===== 部件拖放 / 最近使用 / 微调 =====
  final List<String> _recentPartIds = [];
  _LastPlacement? _lastPlacement;
  (int, int)? _ghostCell;
  _PartDragData? _ghostData;

  // ===== 3D 落点贴入：把部件拖到模型表面 =====
  //
  // 这一层的边界很清楚：3D 视图只回答「指针指着哪一格」，落点写像素仍回到
  // 现有的 _applyPart。所以这里只存视图句柄与提示文案，不存第二份像素。
  final GlobalKey<SkinPaint3dViewState> _view3dKey =
      GlobalKey<SkinPaint3dViewState>();
  final GlobalKey _view3dBoxKey = GlobalKey();
  bool _show3dPanel = false;
  bool _view3dOuter = true;

  /// 拖动经过 3D 时的当前命中，用于状态栏提示（不画东西：幽灵格在页面里画）。
  SkinTexelHit? _drag3dHit;
  String _pick3dNote = '';

  // ===== 三期：3D 直接涂画 =====
  //
  // 3D 视图只负责「指针落在哪一格」，像素写入仍走 _strokeBegin /
  // _strokeContinue / _strokeEnd 这三条与 2D 画布完全相同的入口——
  // 所以撤销、选区、镜像、抖动、不透明度、预览与草稿全部自动继承。
  bool _paint3d = false;
  SkinTexelHit? _paint3dHit;
  Timer? _paint3dPreviewTimer;

  // ===== 参考图描摹（按面贴入）=====
  //
  // 底图不进皮肤数据：不进 _pixels、不进撤销、不进草稿 PNG。
  // 目的是「垫在下面照着画」，不是自动转换；导出与草稿都不该知道它的存在。
  ui.Image? _traceImage;
  Uint8List? _traceRgba;
  int _traceImgW = 0;
  int _traceImgH = 0;
  double _traceOpacity = 0.35;
  double _traceScale = 1.0;
  Offset _traceOffset = Offset.zero;
  bool _traceFlip = false;
  bool _traceVisible = true;
  bool _tracePanelOpen = false;
  List<ui.Color> _traceSwatches = const [];

  // ===== 草稿自动保存 / 未保存提醒 =====
  SkinDraft? _draft;
  Timer? _draftTimer;
  Timer? _previewTimer;
  bool _dirty = false;
  String _draftStatus = '';
  String _statusHint = '';
  final GlobalKey _canvasKey = GlobalKey();

  /// 画布局部刷新：只重建画布与光标信息，不重建整页（工具栏/部件货架/预览）。
  final ValueNotifier<int> _canvasTick = ValueNotifier<int>(0);
  final ValueNotifier<String> _cursorText = ValueNotifier<String>(
    '悬停画布查看坐标与像素色（滚轮缩放 0.25–6.0× / 空格+拖动平移）',
  );

  bool get _hasCape => _capePixels != null;

  Color _brush = const Color(0xFF3A6EA5);
  int _brushSize = 1;

  // ===== 四期：笔刷增强 =====
  /// 画笔不透明度 0.1..1.0（source-over）。连续笔触按「起笔前快照」混合，
  /// 同一笔重复经过同一格只混一次，不会越描越实。
  double _brushOpacity = 1.0;

  /// 笔刷形状：方形（默认）/ 圆形 / 十字，尺寸仍复用 [_brushSize]。
  BrushShape _brushShape = BrushShape.square;

  /// 抖动笔刷：关 / 棋盘格 / 有序抖动，配合 [_ditherDensity] 做两色过渡。
  DitherMode _dither = DitherMode.none;
  double _ditherDensity = 0.5;

  /// 渐变填充：线性（左上→右下）或径向（从面中心向外）。
  bool _gradientRadial = false;

  /// 渐变结果是否吸附回当前皮肤主色板（避免引入陌生颜色）。
  bool _gradientPalette = true;

  /// 起笔前像素快照：只给半透明画笔的「同一格只混一次」兜底，抬笔即清。
  Uint8List? _strokeBase;

  // ===== 二期①：跨面续笔 =====
  /// 聚焦单面时，笔拖出该面边缘是否自动折到同一立方体的相邻面。
  bool _crossFace = true;

  /// 当前这一笔的「源面」：指针坐标先按它延伸再折叠（起笔时确定，抬笔清空）。
  UvFace? _strokeFace;

  PaintTool _tool = PaintTool.brush;

  /// 明暗笔方向。只在 [_tool] == shade 时生效。
  ShadeDirection _shadeDir = ShadeDirection.darken;

  /// 左右镜像：落笔时同时在「以中轴镜像的另一半」落一次。
  ///
  /// 皮肤是最讲究对称的东西（脸、双臂、双腿），逐格手动对齐几乎做不到。
  /// 开关打开后只在**当前视图的中轴**上镜像——聚焦「头·面」时就只在脸上
  /// 对称，不会莫名其妙画到别的部位去。
  bool _mirror = false;

  /// 最近用过的颜色（最多 [_paletteLimit] 个，新色插到最前）。
  final List<Color> _recentColors = [];
  static const int _paletteLimit = 16;

  /// 当前聚焦的部位；null 表示看全图。
  PaintRegion? _focus;

  /// 撤销栈（五期：每步一份整栈快照——层结构 + 各层像素深拷贝）。
  final List<_PaintSnapshot> _undo = [];
  static const int _undoLimit = 40;

  /// 重做栈：撤销时把当前态压进来，画新的一笔就清空。
  ///
  /// 之前只有撤销没重做，误按一次 `Ctrl+Z` 就再也回不来 —— 手绘里这很致命。
  final List<_PaintSnapshot> _redo = [];

  /// 历史缩略图的撤销栈合成图缓存（[_undo] 变化时置空）。
  List<Uint8List>? _historyUndoCache;

  /// 拖动时的当前格，用于跳过重复落笔。
  int? _dragKey;

  /// 拖拽成形工具的起点（网格坐标）。
  (int, int)? _shapeStart;

  /// 拖拽成形的实时预览（只在预览里画，不写进 [_pixels]）。
  (int, int)? _shapeEnd;

  bool _saving = false;

  // ===== 真实皮肤部件池：常驻侧栏 + 落笔联想 =====
  SkinPartPool? _partPool;
  bool _partPoolFailed = false;
  SkinPartCategory _partCategory = SkinPartCategory.eye;
  SkinPart? _selectedPart;
  bool _partMirror = false;
  // 部件模式：贴片（透明不覆盖）/ 整面（整块替换）/ 联动壳（六面配套）。
  _PartMode _partMode = _PartMode.patch;
  String _shellName = 'hat';
  SkinKit? _selectedKit;

  /// 最近落笔落在哪个身体部位，决定侧栏推荐排序。null 表示还没落笔。
  String? _activeRegion;

  /// 点货架第 0 格「无」后进入待确认态：再点确认按钮=清除当前部位的部件贴图。
  /// 与普通「未选中」区分开——未选中时确认按钮禁用，点「无」后按钮变清除。
  bool _clearRegionPending = false;

  /// 部件贴入历史：记下每次贴入改写了哪些像素、贴入前的值。
  /// 「无 + 确认」按落笔部位找出对应记录逆序还原，把部件贴图清掉、露出底图，
  /// 方便手搓用户在这块自己画。只还原被部件盖住的像素，不碰无关手绘。
  final List<PasteRecord> _pasteRecords = [];
  static const int _pasteRecordLimit = 40;

  /// 供拆分的 part 扩展方法触发重建（extension 内不能直接调用受保护的 setState）。
  void _refreshUi(VoidCallback fn) {
    setState(fn);
    _cursorText.value = _hoverText();
  }

  /// 只刷新画布区域（悬停、拖动落笔、平移缩放等高频操作）。
  void _notifyCanvas() {
    _canvasTick.value++;
    _cursorText.value = _hoverText();
  }


  @override
  void initState() {
    super.initState();
    // 部件池是离线 asset，加载失败只影响侧栏，不影响绘制主流程。
    if (widget.partPoolOverride != null) {
      _partPool = widget.partPoolOverride;
    } else {
      // 埋点：解析已切到 isolate（见 SkinPartPool.fromJsonStringAsync），
      // 主线程只剩对象构建那一段。这里记一次全链路耗时，debug 构建可见，
      // release 里 debugPrint 是空实现所以生产零噪声。
      final sw = Stopwatch()..start();
      SkinPartPool.load().then((pool) {
        sw.stop();
        debugPrint('[perf] 部件池加载 ${sw.elapsedMilliseconds}ms'
            '（${pool.count} 件）');
        if (mounted) setState(() => _partPool = pool);
      }).catchError((_) {
        if (mounted) setState(() => _partPoolFailed = true);
      });
    }
    _model = widget.initialModel;
    _skinLayers = [
      SkinLayer(id: 'L1', name: '图层 1', pixels: newLayerBuffer()),
    ];
    _activeSkinLayer = 0;
    _skinLayerSeq = 1;
    _skinPalette = extractDominantColors(_skinComposite);
    if (widget.initialPng != null) {
      _loadInitial(widget.initialPng!);
    } else {
      // 没有底图时才提示恢复草稿，避免覆盖用户明确传入的当前皮肤。
      SkinDraftStore.load(slot: 'manual').then((d) {
        if (mounted && d != null) setState(() => _draft = d);
      });
    }
    if (widget.initialCapePng != null) {
      _loadCape(widget.initialCapePng!);
    }
  }

  @override
  void dispose() {
    _draftTimer?.cancel();
    _previewTimer?.cancel();
    _paint3dPreviewTimer?.cancel();
    _canvasTick.dispose();
    _cursorText.dispose();
    super.dispose();
  }

  // ===== 单测探针（@visibleForTesting）：只读快照，不参与生产逻辑 =====
  @visibleForTesting
  List<Uint8List> get debugLayerPixels =>
      [for (final l in _skinLayers) Uint8List.fromList(l.pixels)];
  @visibleForTesting
  List<bool> get debugLayerVisible => [for (final l in _skinLayers) l.visible];
  @visibleForTesting
  List<bool> get debugLayerLocked => [for (final l in _skinLayers) l.locked];
  @visibleForTesting
  List<double> get debugLayerOpacity =>
      [for (final l in _skinLayers) l.opacity];
  @visibleForTesting
  List<String> get debugLayerNames => [for (final l in _skinLayers) l.name];
  @visibleForTesting
  int get debugActiveLayer => _activeSkinLayer;
  @visibleForTesting
  Uint8List get debugCompositeSkin => _skinComposite;
  @visibleForTesting
  Uint8List get debugExportSkinBuffer => _skinExportBuffer;

  /// 单测入口：模拟 WebView 推来一条 3D 涂画事件（生产走 onPaint 同一条链路）。
  @visibleForTesting
  void debugFeed3dPaint(SkinPaintEvent e) => _on3dPaint(e);


  // ===== UI =====

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return CallbackShortcuts(
      // 手绘时左手几乎不离开键盘，撤销/重做必须有快捷键。
      // Ctrl+Shift+Z 也接受：这是多数编辑器的另一种重做写法。
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true): _undoStep,
        const SingleActivator(LogicalKeyboardKey.keyY, control: true): _redoStep,
        const SingleActivator(LogicalKeyboardKey.keyZ,
            control: true, shift: true): _redoStep,
      },
      child: Focus(
        autofocus: true,
        onKeyEvent: _onKeyEvent,
        child: PopScope(
          canPop: !_dirty,
          onPopInvokedWithResult: _handleBack,
          child: Scaffold(
      backgroundColor: c.page,
      appBar: DraggableAppBar(
        title: MediaQuery.sizeOf(context).width < 1500
            ? Text(widget.title)
            : Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextButton.icon(
                    key: const Key('manual_back_studio'),
                    onPressed: () => Navigator.of(context).maybePop(),
                    icon: const Icon(Icons.chevron_left_rounded, size: 18),
                    label: const Text('返回皮肤工坊'),
                    style: TextButton.styleFrom(
                      foregroundColor: c.text2,
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      textStyle: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Text(
                    '手动绘制',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: c.text,
                    ),
                  ),
                ],
              ),
        actions: [
          IconButton(
            key: const Key('manual_compare'),
            tooltip: _showOriginal ? '返回当前结果' : '对比原图（只读）',
            onPressed: (_layer == SkinEditLayer.cape
                        ? _origCapePixels
                        : _origSkinPixels) ==
                    null
                ? null
                : _toggleCompare,
            icon: Icon(_showOriginal ? Icons.visibility : Icons.compare),
          ),
          IconButton(
            key: const Key('manual_undo_appbar'),
            tooltip: '撤销（Ctrl+Z）',
            onPressed: _undo.isEmpty ? null : _undoStep,
            icon: const Icon(Icons.undo),
          ),
          IconButton(
            key: const Key('manual_redo_appbar'),
            tooltip: '重做（Ctrl+Y）',
            onPressed: _redo.isEmpty ? null : _redoStep,
            icon: const Icon(Icons.redo),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (widget.allowRecolorJump)
                  IconButton(
                    key: const Key('manual_goto_recolor'),
                    tooltip: '保存并去换色（打开皮肤编辑器）',
                    onPressed: _saving ? null : () => _save(thenRecolor: true),
                    icon: const Icon(Icons.palette_outlined),
                  ),
                FilledButton.icon(
                  key: const Key('manual_save'),
                  onPressed: _saving ? null : _save,
                  icon: _saving
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.check, size: 18),
                  label: const Text('用这张'),
                ),
              ],
            ),
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (ctx, cons) {
          if (cons.maxWidth >= 1150) {
            return _buildWideDesktop(c, cons);
          }
          // 画布取「宽度」和「可用高度」的较小者，保证竖屏横屏都能完整显示。
          final side = (cons.maxWidth - 32).clamp(180.0, 420.0);
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (_draft != null && !_dirty)
                  Container(
                    key: const Key('manual_draft_banner'),
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: c.card2,
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: c.diamond.withValues(alpha: 0.6)),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.restore, size: 16, color: c.diamond),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            draftBannerText(
                              savedAtMs: _draft!.savedAt,
                              layerCount: _draft!.layers.length,
                              hasCape: _draft!.hasCape,
                            ),
                            style: TextStyle(fontSize: 12, color: c.text),
                          ),
                        ),
                        TextButton(
                          key: const Key('manual_restore_draft'),
                          onPressed: _restoreDraft,
                          child: const Text('恢复草稿'),
                        ),
                        TextButton(
                          key: const Key('manual_dismiss_draft'),
                          onPressed: () => setState(() => _draft = null),
                          child: const Text('忽略'),
                        ),
                      ],
                    ),
                  ),
                _sectionLabel(c, Icons.layers, '编辑图层'),
                const SizedBox(height: 8),
                Row(
                  children: [
                    Expanded(child: _manualLayerChip(c, SkinEditLayer.skin)),
                    const SizedBox(width: 8),
                    Expanded(child: _manualLayerChip(c, SkinEditLayer.cape)),
                  ],
                ),
                if (!_hasCape)
                  TextButton.icon(
                    key: const Key('manual_add_cape'),
                    onPressed: () => setState(() => _capePixels = newLayerBuffer()),
                    icon: const Icon(Icons.add, size: 15),
                    label: const Text('新建空白披风（64×32）',
                        style: TextStyle(fontSize: 12)),
                  ),
                const SizedBox(height: 16),
                _buildToolbar(c),
                if (_brushAdvOpen &&
                    (_tool == PaintTool.brush ||
                        _tool == PaintTool.eraser ||
                        _tool == PaintTool.shade)) ...[
                  const SizedBox(height: 8),
                  _buildBrushAdvPanel(c),
                ],
                if (_recolorPanelOpen) ...[
                  const SizedBox(height: 10),
                  _buildRecolorPanel(c),
                ],
                const SizedBox(height: 12),
                Center(
                  child: ValueListenableBuilder<int>(
                    valueListenable: _canvasTick,
                    builder: (_, _, _) => _buildCanvas(c, side),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    // 3D 绘画入口：实底强调色药丸（同「贴入〔部件〕」按钮效果），
                    // 一排灰 chip 里一眼能认出；开启后图标换成画笔。
                    FilledButton.icon(
                      key: const Key('manual_3d_toggle'),
                      onPressed: () {
                        final next = !_show3dPanel;
                        setState(() {
                          _show3dPanel = next;
                          if (!next) {
                            _paint3d = false;
                            _paint3dHit = null;
                          }
                        });
                        if (!next) {
                          _view3dKey.currentState?.setPaintMode(false);
                        }
                      },
                      icon: Icon(
                        _show3dPanel
                            ? Icons.brush
                            : Icons.view_in_ar_outlined,
                        size: 15,
                      ),
                      label: Text('3D 落点与涂画',
                          style: const TextStyle(fontSize: 11.5)),
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                        minimumSize: const Size(0, 26),
                        padding:
                            const EdgeInsets.symmetric(horizontal: 10),
                      ),
                    ),
                    const SizedBox(width: 8),
                    _chipToggle(
                      key: const Key('manual_trace_toggle'),
                      label: '参考图描摹',
                      on: _tracePanelOpen,
                      onTap: () =>
                          setState(() => _tracePanelOpen = !_tracePanelOpen),
                    ),
                    const SizedBox(width: 8),
                    _chipToggle(
                      key: const Key('manual_layers_toggle'),
                      label: '图层（${_skinLayers.length}）',
                      on: _layersPanelOpen,
                      onTap: () =>
                          setState(() => _layersPanelOpen = !_layersPanelOpen),
                    ),
                    if (_traceImage != null) ...[
                      const SizedBox(width: 8),
                      Text('底图已加载',
                          style: TextStyle(fontSize: 11, color: c.muted)),
                    ],
                  ],
                ),
                if (_tracePanelOpen) ...[
                  const SizedBox(height: 8),
                  _buildTracePanel(c),
                ],
                if (_show3dPanel) ...[
                  const SizedBox(height: 8),
                  _build3dPanel(c),
                ],
                if (_layersPanelOpen) ...[
                  const SizedBox(height: 8),
                  _buildLayerPanel(c),
                ],
                if (_layer == SkinEditLayer.skin) ...[
                  const SizedBox(height: 12),
                  _buildRegionJumper(c),
                  const SizedBox(height: 16),
                  _buildPartShelf(c),
                  const SizedBox(height: 10),
                  _buildViewControls(c),
                ],
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(
                      child: ValueListenableBuilder<String>(
                        valueListenable: _cursorText,
                        builder: (_, text, _) => Text(
                          text,
                          key: const Key('manual_cursor_info'),
                          style: TextStyle(fontSize: 11.5, color: c.muted),
                        ),
                      ),
                    ),
                  ],
                ),
                if (_tool.isSelection || _selectionMask != null) ...[
                  const SizedBox(height: 8),
                  _buildSelectionBar(c),
                ],
                if (_lastPlacement?.part != null) ...[
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Text('微调刚贴的部件：',
                          style: TextStyle(fontSize: 11.5, color: c.muted)),
                      IconButton(
                        key: const Key('manual_nudge_left'),
                        onPressed: () => _nudgeLastPlacement(-1, 0),
                        icon: const Icon(Icons.west, size: 17),
                        tooltip: '左移 1 格',
                        visualDensity: VisualDensity.compact,
                      ),
                      IconButton(
                        key: const Key('manual_nudge_up'),
                        onPressed: () => _nudgeLastPlacement(0, -1),
                        icon: const Icon(Icons.north, size: 17),
                        tooltip: '上移 1 格',
                        visualDensity: VisualDensity.compact,
                      ),
                      IconButton(
                        key: const Key('manual_nudge_down'),
                        onPressed: () => _nudgeLastPlacement(0, 1),
                        icon: const Icon(Icons.south, size: 17),
                        tooltip: '下移 1 格',
                        visualDensity: VisualDensity.compact,
                      ),
                      IconButton(
                        key: const Key('manual_nudge_right'),
                        onPressed: () => _nudgeLastPlacement(1, 0),
                        icon: const Icon(Icons.east, size: 17),
                        tooltip: '右移 1 格',
                        visualDensity: VisualDensity.compact,
                      ),
                    ],
                  ),
                ],
                if (_undo.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  SkinHistoryStrip(
                    snapshots: _historySnapshots,
                    onSelect: _restoreHistory,
                    bufferHeight: _layer.bufferRows,
                  ),
                ],
                if (_draftStatus.isNotEmpty && _dirty)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(_draftStatus,
                        style: TextStyle(fontSize: 10.5, color: c.muted)),
                  ),
                const SizedBox(height: 20),
                SkinEditPreview(
                  skinPng: _previewPng,
                  capePng: _capePreviewPng,
                  cacheKey: _previewKey,
                  slim: _model == SkinModel.slim,
                  name: '手绘皮肤',
                ),
                const SizedBox(height: 16),
                Text(
                  _layer == SkinEditLayer.skin
                      ? '画布就是完整的 64×64 皮肤贴图。内层是角色本体，外层是帽子/外套那一圈半格厚的壳。'
                          '点「部位」按钮跳到对应区域，放大后逐格画。'
                      : '当前画的是披风贴图（64×32）。披风是独立图层，画完切回皮肤层可继续画本体；两层会一起保存。',
                  style: TextStyle(fontSize: 11.5, color: c.muted, height: 1.6),
                ),
              ],
            ),
          );
        },
        ),      // LayoutBuilder
        ),    // Scaffold
        ),    // PopScope
      ),      // Focus
    );        // CallbackShortcuts
  }

}

