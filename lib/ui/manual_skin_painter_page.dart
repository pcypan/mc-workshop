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
import 'skin_edit_preview.dart';
import 'skin_history_strip.dart';
import 'skin_layers.dart';
import 'skin_paint_3d_view.dart';
import 'skin_trace_math.dart';
import 'skin_uv_faces.dart';
import 'skin_uv_wrap.dart';
import 'uv_paint_ops.dart';

/// 部件侧栏的三种形态。
enum _PartMode { patch, panel, shell }

/// UV 区域定义：名字 + 矩形 + 属于内层还是外层。
class PaintRegion {
  final String name;
  final int x;
  final int y;
  final int w;
  final int h;
  final bool outer;

  const PaintRegion(this.name, this.x, this.y, this.w, this.h,
      {this.outer = false});
}

/// 一次部件贴入的像素快照：记下被改写的像素偏移与旧值，供「无+确认」按部位撤销。
///
/// 只存真正被盖写的像素（部件透明区不覆盖原像素），所以还原时不会误伤手绘。
/// [offsets] 是 64×64 RGBA 缓冲的字节偏移（每像素 4 字节），[oldValues] 与之一一对应。
class PasteRecord {
  final String region;
  final List<int> offsets;
  final Uint8List oldValues;

  const PasteRecord({
    required this.region,
    required this.offsets,
    required this.oldValues,
  });
}

/// 部件拖放数据：从货架长按拖到画布时携带的载荷。
class _PartDragData {
  final SkinPart? part;
  final SkinKit? kit;
  final String? shellName;
  final String key;
  const _PartDragData({
    this.part,
    this.kit,
    this.shellName,
    required this.key,
  });
}

/// 最近一次部件贴入的参数，供「← → ↑ ↓」微调时原位重贴。
class _LastPlacement {
  final String region;
  final SkinPart? part;
  final SkinKit? kit;
  final Uint8List? coloredPart;
  final List<Uint8List>? coloredKit;
  final int anchorX;
  final int anchorY;
  final bool dropPlaced;
  final bool partMirror;

  const _LastPlacement({
    required this.region,
    this.part,
    this.kit,
    this.coloredPart,
    this.coloredKit,
    required this.anchorX,
    required this.anchorY,
    required this.dropPlaced,
    required this.partMirror,
  });
}

/// 一步撤销快照：整栈图层深拷贝 + 活动层下标 + 披风缓冲拷贝。
///
/// 上限 8 层 × 16KB 一层，40 步最坏约 5MB —— 换来层增删 / 隐藏 / 锁定 /
/// 合并都能被 Ctrl+Z 原样还原（技术方案 §五（一）「撤销可还原层状态」）。
class _PaintSnapshot {
  final List<SkinLayer> skinLayers;
  final int activeSkinLayer;
  final Uint8List? capePixels;

  const _PaintSnapshot(this.skinLayers, this.activeSkinLayer, this.capePixels);
}

/// 对比贴入前后缓冲，生成一条 [PasteRecord]：只收真正变化的整像素。
/// 纯函数，便于单元测试钉住「只还原被部件盖住的像素、不碰手绘」。
PasteRecord capturePaste(Uint8List before, Uint8List after, String region) {
  final offsets = <int>[];
  final oldValues = <int>[];
  for (var o = 0; o < after.length && o < before.length; o += 4) {
    if (after[o] == before[o] &&
        after[o + 1] == before[o + 1] &&
        after[o + 2] == before[o + 2] &&
        after[o + 3] == before[o + 3]) {
      continue;
    }
    offsets.add(o);
    oldValues.addAll([
      before[o],
      before[o + 1],
      before[o + 2],
      before[o + 3],
    ]);
  }
  return PasteRecord(
    region: region,
    offsets: offsets,
    oldValues: Uint8List.fromList(oldValues),
  );
}

/// 把一条 [PasteRecord] 记录的像素还原成贴入前的值（原地写 [buffer]）。
void restorePaste(Uint8List buffer, PasteRecord record) {
  for (var k = 0; k < record.offsets.length; k++) {
    final o = record.offsets[k];
    if (o + 3 >= buffer.length) break;
    buffer[o] = record.oldValues[k * 4];
    buffer[o + 1] = record.oldValues[k * 4 + 1];
    buffer[o + 2] = record.oldValues[k * 4 + 2];
    buffer[o + 3] = record.oldValues[k * 4 + 3];
  }
}

/// 内层区域（角色本体）。
const List<PaintRegion> kBaseRegions = [
  PaintRegion('头·顶', 8, 0, 8, 8),
  PaintRegion('头·下', 16, 0, 8, 8),
  PaintRegion('头·右', 0, 8, 8, 8),
  PaintRegion('头·面', 8, 8, 8, 8),
  PaintRegion('头·左', 16, 8, 8, 8),
  PaintRegion('头·后', 24, 8, 8, 8),
  PaintRegion('身·顶', 20, 16, 8, 4),
  PaintRegion('身·下', 28, 16, 8, 4),
  PaintRegion('身·右', 16, 20, 4, 12),
  PaintRegion('身·前', 20, 20, 8, 12),
  PaintRegion('身·左', 28, 20, 4, 12),
  PaintRegion('身·后', 32, 20, 8, 12),
  PaintRegion('右臂·顶', 44, 16, 4, 4),
  PaintRegion('右臂·下', 48, 16, 4, 4),
  PaintRegion('右臂·右', 40, 20, 4, 12),
  PaintRegion('右臂·前', 44, 20, 4, 12),
  PaintRegion('右臂·左', 48, 20, 4, 12),
  PaintRegion('右臂·后', 52, 20, 4, 12),
  PaintRegion('右腿·顶', 4, 16, 4, 4),
  PaintRegion('右腿·下', 8, 16, 4, 4),
  PaintRegion('右腿·右', 0, 20, 4, 12),
  PaintRegion('右腿·前', 4, 20, 4, 12),
  PaintRegion('右腿·左', 8, 20, 4, 12),
  PaintRegion('右腿·后', 12, 20, 4, 12),
  PaintRegion('左臂·顶', 52, 48, 4, 4),
  PaintRegion('左臂·下', 56, 48, 4, 4),
  PaintRegion('左臂·右', 48, 52, 4, 12),
  PaintRegion('左臂·前', 52, 52, 4, 12),
  PaintRegion('左臂·左', 56, 52, 4, 12),
  PaintRegion('左臂·后', 60, 52, 4, 12),
  PaintRegion('左腿·顶', 20, 48, 4, 4),
  PaintRegion('左腿·下', 24, 48, 4, 4),
  PaintRegion('左腿·右', 16, 52, 4, 12),
  PaintRegion('左腿·前', 20, 52, 4, 12),
  PaintRegion('左腿·左', 24, 52, 4, 12),
  PaintRegion('左腿·后', 28, 52, 4, 12),
];

/// 手动绘制结果。
class ManualPaintResult {
  final Uint8List png;

  /// 编辑后的披风 PNG（64×32）；为空表示没有披风。
  final Uint8List? capePng;

  /// 用户点的是「保存并去换色」：调用方应用完这张皮肤后，应接着打开皮肤编辑器（换色页）。
  final bool openRecolor;
  const ManualPaintResult(this.png, {this.capePng, this.openRecolor = false});
}

/// 绘制工具。
///
/// 分成两类，交互模型不同：
/// - **连续笔**（[brush] / [eraser] / [shade]）：按住拖动就一路画下去；
/// - **拖拽成形**（[line] / [rect] / [filledRect]）：按下记起点，拖动实时
///   预览，抬手才真正落笔。这类工具拖动中途不能直接改像素，否则没法回退
///   预览——必须先在草稿层画，抬手时一次性写进正式像素。
enum PaintTool {
  brush('画笔', Icons.brush),
  eraser('橡皮', Icons.cleaning_services),
  picker('吸管', Icons.colorize),
  fill('填充', Icons.format_color_fill),
  gradient('渐变', Icons.blur_on),
  line('直线', Icons.show_chart),
  rect('矩形', Icons.crop_square),
  filledRect('实心框', Icons.square),
  shade('明暗', Icons.brightness_6),
  select('选框', Icons.crop_free),
  lasso('套索', Icons.gesture);

  const PaintTool(this.label, this.icon);
  final String label;
  final IconData icon;

  /// 是否是「连续笔」类：按住拖动一路落格（跨面续笔、半透明笔触只对它们生效）。
  bool get isContinuous =>
      this == PaintTool.brush ||
      this == PaintTool.eraser ||
      this == PaintTool.shade;

  /// 是否是「拖拽成形」类：先预览、抬手落笔。
  bool get isShape =>
      this == PaintTool.line ||
      this == PaintTool.rect ||
      this == PaintTool.filledRect;

  /// 是否是选区工具：拖拽创建选区/移动选区内容。
  bool get isSelection =>
      this == PaintTool.select || this == PaintTool.lasso;
}

/// 明暗笔方向：加深 / 提亮。
enum ShadeDirection { darken, lighten }

class ManualSkinPainterPage extends StatefulWidget {
  const ManualSkinPainterPage({
    super.key,
    this.initialPng,
    this.initialCapePng,
    this.initialModel = SkinModel.classic,
    this.title = '手动绘制器',
    this.onWarn,
    this.allowRecolorJump = false,
    this.partPoolOverride,
    this.debugAllow3dPaint = false,
  });

  /// 进来时的底图（通常是当前预览里的皮肤）；为空则从透明画布开始。
  final Uint8List? initialPng;

  /// 进来时的披风底图（64×32）；为空则无披风图层。
  final Uint8List? initialCapePng;
  final SkinModel initialModel;
  final String title;
  final void Function(String)? onWarn;

  /// 是否在标题栏显示「保存并去换色」：点它等于保存并把结果以
  /// `openRecolor: true` 回传，调用方（皮肤制作页的手动绘制 tab）随后打开换色页。
  /// 从皮肤编辑器「去手绘微调」进来的那一路不需要——返回即回到编辑器，留 false。
  final bool allowRecolorJump;

  /// 仅测试注入：跳过 asset 加载直接给部件池。生产留空走 load()。
  final SkinPartPool? partPoolOverride;

  /// 仅测试注入：单测环境没有 WebView2，允许打开「3D 涂画」开关并用
  /// `debugFeed3dPaint` 直接喂事件，走的是与 WebView postMessage 同一条
  /// `_on3dPaint` 链路（生产恒为 false，视图不可用时开关会被禁用并提示）。
  final bool debugAllow3dPaint;

  @override
  State<ManualSkinPainterPage> createState() => _ManualSkinPainterPageState();
}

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
  final GlobalKey _canvasKey = GlobalKey();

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
    super.dispose();
  }

  /// 载入披风底图到独立缓冲（不影响当前皮肤画布）。
  Future<void> _loadCape(Uint8List png) async {
    final buf = await decodeLayerPng(png, SkinEditLayer.cape);
    if (buf == null || !mounted) return;
    setState(() {
      _capePixels = buf;
      _origCapePixels = Uint8List.fromList(buf);
    });
    _refreshPreview();
  }

  /// 切换编辑图层（皮肤 / 披风）。[_pixels] 是指向活动缓冲的 getter，切换只改状态。
  void _switchLayer(SkinEditLayer to) {
    if (to == SkinEditLayer.cape && _capePixels == null) return;
    setState(() {
      _layer = to;
      _focus = null; // 披风没有皮肤的部位划分，回全图
      _undo.clear();
      _redo.clear();
      _historyUndoCache = null;
      _selectionMask = null;
      _selStart = null;
      _selEnd = null;
      _lassoPoints = [];
      _showOriginal = false;
      _zoom = 1.0;
      _pan = Offset.zero;
      _skinPalette = extractDominantColors(_displayPixels);
      _recomputeRecolorMask();
      // 3D 涂画只认皮肤：切图层时统一退出涂画模式，避免笔误落到别的层。
      _paint3d = false;
      _paint3dHit = null;
    });
    _view3dKey.currentState?.setPaintMode(false);
    _refreshPreview();
  }

  /// 重新编码预览；[only] 指定只重编码有改动的那一层，另一层复用缓存 PNG。
  /// 皮肤预览 = 全部可见绘制层自下而上合成（外层不出现在这里，仍是同一张 64×64）。
  Future<void> _refreshPreview({SkinEditLayer? only}) async {
    var sPng = _previewPng;
    var cPng = _capePreviewPng;
    if (only == null || only == SkinEditLayer.skin) {
      sPng = await encodeLayerPng(_skinComposite, SkinEditLayer.skin);
    }
    if (only == null || only == SkinEditLayer.cape) {
      cPng = _capePixels == null
          ? null
          : await encodeLayerPng(_capePixels!, SkinEditLayer.cape);
    }
    if (!mounted) return;
    setState(() {
      _previewPng = sPng;
      _capePreviewPng = cPng;
      _previewKey = 'p${DateTime.now().microsecondsSinceEpoch}';
    });
  }

  /// 抬笔/贴入后防抖刷新 3D 预览，只编码当前图层。
  void _schedulePreview() {
    _previewTimer?.cancel();
    _previewTimer = Timer(const Duration(milliseconds: 140), () {
      _refreshPreview(only: _layer);
    });
  }

  /// 自动保存草稿（防抖 500ms），并标记有未保存修改。
  ///
  /// 五期起：除合成图 `skin.png` 外，还把每层单独编码成 PNG，连同
  /// 名称 / 可见 / 锁定 / 不透明度 / 活动层下标一起落盘（见 SkinDraftStore）。
  void _scheduleDraftSave() {
    _dirty = true;
    _draftTimer?.cancel();
    _draftTimer = Timer(const Duration(milliseconds: 500), () async {
      final skinPng = await _exportLayer(SkinEditLayer.skin, normalize: false);
      if (skinPng == null) return;
      final capePng = _capePixels == null
          ? null
          : await _exportLayer(SkinEditLayer.cape);
      final layerPngs = <SkinDraftLayer>[];
      for (final l in _skinLayers) {
        final png = await encodeLayerPng(l.pixels, SkinEditLayer.skin);
        if (png == null) {
          layerPngs.clear();
          break; // 任一层编码失败就退回「只有合成图」的老格式，绝不写半套
        }
        layerPngs.add(SkinDraftLayer(
          name: l.name,
          visible: l.visible,
          locked: l.locked,
          opacity: l.opacity,
          png: png,
        ));
      }
      final ok = await SkinDraftStore.save(
        skinPng: skinPng,
        capePng: capePng,
        slot: 'manual',
        layers: layerPngs.isEmpty ? null : layerPngs,
        activeLayer: _activeSkinLayer,
      );
      if (mounted && ok) {
        setState(() => _draftStatus =
            '草稿已自动保存 ${TimeOfDay.now().format(context)}'
            '（${_skinLayers.length} 层）');
      }
    });
  }

  /// 编辑发生后统一处理：刷新主色/换色掩码、安排预览与草稿。
  void _afterEdit({bool preview = true}) {
    _skinPalette = extractDominantColors(_displayPixels);
    _recomputeRecolorMask();
    _scheduleDraftSave();
    if (preview) _schedulePreview();
  }

  Future<void> _restoreDraft() async {
    final d = _draft;
    if (d == null) return;
    final skin = await decodeLayerPng(d.skinPng, SkinEditLayer.skin);
    if (skin == null || !mounted) return;
    final cape = d.capePng == null
        ? null
        : await decodeLayerPng(d.capePng!, SkinEditLayer.cape);
    // 五期：逐层解码还原层结构与属性；老草稿没有层信息就当单层。
    final restored = <SkinLayer>[];
    for (var i = 0; i < d.layers.length && i < kMaxSkinLayers; i++) {
      final dl = d.layers[i];
      final buf = await decodeLayerPng(dl.png, SkinEditLayer.skin);
      if (buf == null) {
        restored.clear();
        break;
      }
      restored.add(SkinLayer(
        id: 'L${i + 1}',
        name: dl.name,
        pixels: buf,
        visible: dl.visible,
        locked: dl.locked,
        opacity: dl.opacity,
      ));
    }
    if (!mounted) return;
    setState(() {
      if (restored.isNotEmpty) {
        _skinLayers = restored;
        _activeSkinLayer = d.activeLayer.clamp(0, restored.length - 1);
        _skinLayerSeq = restored.length;
      } else {
        _skinLayers = [SkinLayer(id: 'L1', name: '图层 1', pixels: skin)];
        _activeSkinLayer = 0;
        _skinLayerSeq = 1;
      }
      if (cape != null) _capePixels = cape;
      _undo.clear();
      _redo.clear();
      _historyUndoCache = null;
      _draft = null;
      _dirty = true;
      _showOriginal = false;
      _skinPalette = extractDominantColors(_displayPixels);
      _recomputeRecolorMask();
      _statusHint = '已恢复上次草稿（尚未保存到皮肤库）';
    });
    _refreshPreview();
  }

  Future<void> _loadInitial(Uint8List png) async {
    try {
      final codec = await ui.instantiateImageCodec(png);
      final frame = await codec.getNextFrame();
      final img = frame.image;
      final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (bd == null || !mounted) return;
      final src = bd.buffer.asUint8List();
      setState(() {
        // 源图可能不是 64×64（历史皮肤有 128×128 的高清版），最近邻缩到 64。
        for (var y = 0; y < 64; y++) {
          for (var x = 0; x < 64; x++) {
            final sx = (x * img.width ~/ 64).clamp(0, img.width - 1);
            final sy = (y * img.height ~/ 64).clamp(0, img.height - 1);
            final si = (sy * img.width + sx) * 4;
            final di = (y * 64 + x) * 4;
            _pixels[di] = src[si];
            _pixels[di + 1] = src[si + 1];
            _pixels[di + 2] = src[si + 2];
            _pixels[di + 3] = src[si + 3];
          }
        }
        _origSkinPixels = Uint8List.fromList(_pixels);
        _skinPalette = extractDominantColors(_pixels);
      });
      _refreshPreview();
    } catch (e) {
      widget.onWarn?.call('读取底图失败，已从空白开始：$e');
    }
  }

  // ===== 撤销 / 重做（五期：整栈快照，含层结构与活动层） =====

  _PaintSnapshot _captureSnapshot() => _PaintSnapshot(
        [for (final l in _skinLayers) l.copy()],
        _activeSkinLayer,
        _capePixels == null ? null : Uint8List.fromList(_capePixels!),
      );

  /// 把快照写回状态（深拷贝一层，保证快照可被重复使用）。
  void _applySnapshot(_PaintSnapshot s) {
    _skinLayers = [for (final l in s.skinLayers) l.copy()];
    final maxIdx = _skinLayers.isEmpty ? 0 : _skinLayers.length - 1;
    _activeSkinLayer = s.activeSkinLayer.clamp(0, maxIdx);
    _capePixels =
        s.capePixels == null ? null : Uint8List.fromList(s.capePixels!);
    _selectionMask = null;
    _shapeStart = null;
    _shapeEnd = null;
    _historyUndoCache = null;
    _skinPalette = extractDominantColors(_displayPixels);
    _recomputeRecolorMask();
  }

  void _pushUndo() {
    _undo.add(_captureSnapshot());
    if (_undo.length > _undoLimit) _undo.removeAt(0);
    // 画了新的一笔，重做链就断了 —— 这是所有编辑器的通行约定。
    _redo.clear();
    _historyUndoCache = null;
  }

  void _undoStep() {
    if (_undo.isEmpty) return;
    setState(() {
      _showOriginal = false;
      _redo.add(_captureSnapshot());
      _applySnapshot(_undo.removeLast());
    });
    _dirty = true;
    _scheduleDraftSave();
    _refreshPreview(only: _layer);
  }

  void _redoStep() {
    if (_redo.isEmpty) return;
    setState(() {
      _showOriginal = false;
      _undo.add(_captureSnapshot());
      _historyUndoCache = null;
      _applySnapshot(_redo.removeLast());
    });
    _dirty = true;
    _scheduleDraftSave();
    _refreshPreview(only: _layer);
  }

  /// 历史缩略图列表：撤销栈（旧→新）+ 当前态。皮肤模式每张取该步的层合成图。
  List<Uint8List> get _historySnapshots {
    Uint8List capeOf(_PaintSnapshot s) =>
        Uint8List.fromList(s.capePixels ?? Uint8List(64 * 64 * 4));
    var cached = _historyUndoCache;
    if (cached == null) {
      cached = [
        for (final s in _undo)
          _layer == SkinEditLayer.cape
              ? capeOf(s)
              : compositeSkinLayers(s.skinLayers),
      ];
      _historyUndoCache = cached;
    }
    final cur = _layer == SkinEditLayer.cape
        ? Uint8List.fromList(_capePixels ?? Uint8List(64 * 64 * 4))
        : _skinComposite;
    return [...cached, cur];
  }

  /// 点历史缩略图回到某一步。
  void _restoreHistory(int i) {
    if (i >= _undo.length) return;
    setState(() {
      _showOriginal = false;
      _redo.add(_captureSnapshot());
      final target = _undo[i];
      _undo.removeRange(i, _undo.length);
      _historyUndoCache = null;
      _applySnapshot(target);
    });
    _dirty = true;
    _scheduleDraftSave();
    _refreshPreview(only: _layer);
  }

  // ===== 五期：绘制图层操作 =====

  /// 活动层现在能否接收写入：锁定 / 隐藏的层一律拦住并提示。
  bool _ensureEditable() {
    if (_layer != SkinEditLayer.skin) return true;
    final l = _activeSkinLayerObj;
    if (l.locked) {
      widget.onWarn?.call('「${l.name}」已锁定，解锁后再编辑。');
      return false;
    }
    if (!l.visible) {
      widget.onWarn?.call('「${l.name}」已隐藏，先显示再编辑。');
      return false;
    }
    return true;
  }

  /// 静默版（拖动过程中每格都会问一次，不能刷提示）。
  bool get _activeLayerWritable =>
      _layer != SkinEditLayer.skin ||
      (_activeSkinLayerObj.visible && !_activeSkinLayerObj.locked);

  /// 图层结构/属性变化后统一收尾：标脏、存草稿、刷新合成预览。
  void _afterLayerChange({bool preview = true}) {
    _historyUndoCache = null;
    _dirty = true;
    _scheduleDraftSave();
    if (preview) _schedulePreview();
  }

  void _setActiveSkinLayer(int i) {
    if (i < 0 || i >= _skinLayers.length || i == _activeSkinLayer) return;
    setState(() {
      _activeSkinLayer = i;
      _selectionMask = null;
      _selStart = null;
      _selEnd = null;
      _lassoPoints = [];
      _shapeStart = null;
      _shapeEnd = null;
      _paint3dHit = null;
      _skinPalette = extractDominantColors(_displayPixels);
      _recomputeRecolorMask();
      _statusHint = '活动图层：${_skinLayers[i].name}';
    });
  }

  String _nextLayerName() {
    final used = _skinLayers.map((e) => e.name).toSet();
    var n = _skinLayers.length + 1;
    while (used.contains('图层 $n')) {
      n++;
    }
    return '图层 $n';
  }

  void _addSkinLayer() {
    if (_layer != SkinEditLayer.skin) {
      widget.onWarn?.call('请先切到皮肤层再新建图层。');
      return;
    }
    if (_skinLayers.length >= kMaxSkinLayers) {
      widget.onWarn?.call('最多 $kMaxSkinLayers 层，已到上限。');
      return;
    }
    _pushUndo();
    setState(() {
      _skinLayerSeq++;
      final layer = SkinLayer(
        id: 'L$_skinLayerSeq',
        name: _nextLayerName(),
        pixels: newLayerBuffer(),
      );
      final at = _activeSkinLayer + 1; // 插到活动层上方
      _skinLayers.insert(at, layer);
      _activeSkinLayer = at;
      _selectionMask = null;
      _statusHint = '已新建「${layer.name}」，接下来画的一笔只落在这一层';
    });
    _afterLayerChange();
  }

  void _deleteActiveSkinLayer() {
    if (_skinLayers.length <= 1) {
      widget.onWarn?.call('至少要保留一层。');
      return;
    }
    final removed = _skinLayers[_activeSkinLayer];
    _pushUndo();
    setState(() {
      _skinLayers.removeAt(_activeSkinLayer);
      if (_activeSkinLayer >= _skinLayers.length) {
        _activeSkinLayer = _skinLayers.length - 1;
      }
      _selectionMask = null;
      _statusHint = '已删除「${removed.name}」（可 Ctrl+Z 撤销）';
    });
    _afterLayerChange();
  }

  void _moveActiveSkinLayer(int delta) {
    final to = _activeSkinLayer + delta;
    if (to < 0 || to >= _skinLayers.length) return;
    _pushUndo();
    setState(() {
      final l = _skinLayers.removeAt(_activeSkinLayer);
      _skinLayers.insert(to, l);
      _activeSkinLayer = to;
      _statusHint = '已将「${l.name}」${delta > 0 ? '上移' : '下移'}';
    });
    _afterLayerChange();
  }

  void _mergeActiveLayerDown() {
    if (_activeSkinLayer == 0) {
      widget.onWarn?.call('最底层下面没有图层可合并。');
      return;
    }
    final top = _skinLayers[_activeSkinLayer];
    final below = _skinLayers[_activeSkinLayer - 1];
    _pushUndo();
    setState(() {
      final merged = mergeLayerPixels(below, top);
      below.pixels.setAll(0, merged);
      _skinLayers.removeAt(_activeSkinLayer);
      _activeSkinLayer -= 1;
      _selectionMask = null;
      _statusHint = '已把「${top.name}」合并到「${below.name}」';
    });
    _afterLayerChange();
  }

  void _toggleLayerVisible(int i) {
    if (i < 0 || i >= _skinLayers.length) return;
    _pushUndo();
    setState(() {
      final l = _skinLayers[i];
      l.visible = !l.visible;
      _statusHint = l.visible ? '已显示「${l.name}」' : '已隐藏「${l.name}」';
    });
    _afterLayerChange();
  }

  void _toggleLayerLocked(int i) {
    if (i < 0 || i >= _skinLayers.length) return;
    _pushUndo();
    setState(() {
      final l = _skinLayers[i];
      l.locked = !l.locked;
      _statusHint = l.locked ? '已锁定「${l.name}」' : '已解锁「${l.name}」';
    });
    _afterLayerChange();
  }

  void _setLayerOpacity(int i, double v, {bool pushUndo = false}) {
    if (i < 0 || i >= _skinLayers.length) return;
    if (pushUndo) _pushUndo();
    setState(() {
      _skinLayers[i].opacity = v.clamp(0.0, 1.0);
    });
    _dirty = true;
    _scheduleDraftSave();
    _schedulePreview();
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

  // ===== 写像素 =====

  /// 当前视图作为一个 [UvRect]，供镜像与填充限定范围用。
  ///
  /// **必须限定范围**：皮肤 UV 图里相邻部位常是同一片底色，不圈范围的话
  /// 「点在脸上」会把整个身体一起填掉。
  UvRect get _viewBounds => _focus == null
      ? const UvRect(0, 0, kCanvasSize, kCanvasSize)
      : UvRect(_focus!.x, _focus!.y, _focus!.w, _focus!.h);

  /// 笔刷落一格（含镜像）。
  ///
  /// 四期：足迹按 [_brushShape] 取形状偏移；画笔按 [_brushOpacity] source-over
  /// 混合（底色取起笔前快照 [_strokeBase]，同一笔重复经过只混一次）；
  /// [_dither] 开启时按有序阈值决定是否落笔（画笔与明暗笔都吃抖动）；
  /// 有选区时只写选区内的格（选区限制对画笔、抖动、明暗同样生效）。
  void _stampCell(int gx, int gy) {
    _noteActiveRegion(gx, gy);
    final cells = <(int, int)>[(gx, gy)];
    if (_mirror) {
      final mx = mirrorX(gx, _viewBounds);
      if (mx != null) cells.add((mx, gy));
    }
    final shape = (_tool == PaintTool.brush || _tool == PaintTool.eraser)
        ? _brushShape
        : BrushShape.square;
    final offsets = brushShapeOffsets(_brushSize, shape);
    final sel = _selectionMask;
    for (final (cx, cy) in cells) {
      for (final (dx, dy) in offsets) {
        final x = cx + dx, y = cy + dy;
        if (x < 0 || y < 0 || x >= kCanvasSize || y >= kCanvasSize) continue;
        if (sel != null && sel[y * kCanvasSize + x] == 0) continue;
        switch (_tool) {
          case PaintTool.eraser:
            writeCell(_pixels, x, y, null);
          case PaintTool.shade:
            if (_dither != DitherMode.none &&
                !ditherPasses(_dither, x, y, _ditherDensity)) {
              break;
            }
            shadeCell(
              _pixels,
              x,
              y,
              delta: _shadeDir == ShadeDirection.darken ? -0.08 : 0.08,
            );
          default:
            if (_dither != DitherMode.none &&
                _tool == PaintTool.brush &&
                !ditherPasses(_dither, x, y, _ditherDensity)) {
              break;
            }
            blendCell(
              _pixels,
              x,
              y,
              _brush,
              opacity: _brushOpacity,
              base: _strokeBase,
            );
        }
      }
    }
  }

  /// 落笔时记住身体部位，供部件侧栏重排推荐。只在部位变化时 setState，
  /// 避免拖动每一格都重建整页。
  void _noteActiveRegion(int gx, int gy) {
    if (_layer != SkinEditLayer.skin) return;
    final r = regionAt(gx, gy);
    if (r.isEmpty || r == _activeRegion) return;
    setState(() => _activeRegion = r);
  }

  /// 把「拖拽成形」的起点到终点落成正式像素（含镜像）。
  void _commitShape(int x0, int y0, int x1, int y1) {
    _noteActiveRegion(x0, y0);
    // 主体 + （可选）镜像各画一份，保证左右对称。
    final pairs = <((int, int), (int, int))>[((x0, y0), (x1, y1))];
    if (_mirror) {
      final mb = _viewBounds;
      final mx0 = mirrorX(x0, mb);
      final mx1 = mirrorX(x1, mb);
      if (mx0 != null && mx1 != null) pairs.add(((mx0, y0), (mx1, y1)));
    }
    final color = _brush;
    for (final ((ax, ay), (bx, by)) in pairs) {
      switch (_tool) {
        case PaintTool.line:
          drawLine(_pixels, ax, ay, bx, by, color);
        case PaintTool.rect:
          drawRect(_pixels, ax, ay, bx, by, fill: false, color: color);
        case PaintTool.filledRect:
          drawRect(_pixels, ax, ay, bx, by, fill: true, color: color);
        default:
          break;
      }
    }
  }

  /// 记住用过的颜色，供调色板一键取。
  void _rememberColor(Color c) {
    _recentColors.removeWhere((e) => e.toARGB32() == c.toARGB32());
    _recentColors.insert(0, c);
    if (_recentColors.length > _paletteLimit) {
      _recentColors.removeLast();
    }
  }

  void _pickColor(int gx, int gy, {bool keepTool = false}) {
    if (gx < 0 || gy < 0 || gx >= 64 || gy >= 64) return;
    final i = (gy * 64 + gx) * 4;
    // 吸管取「看到」的颜色：披风看披风缓冲，皮肤看可见层合成。
    final src = _displayPixels;
    if (src[i + 3] == 0) {
      widget.onWarn?.call('这个格是透明的，取不到颜色。');
      return;
    }
    setState(() {
      _brush = Color.fromARGB(
        255,
        src[i],
        src[i + 1],
        src[i + 2],
      );
      _rememberColor(_brush);
      // 吸管取完色自动回到画笔，符合"拿起来接着画"的直觉；Alt 临时取色保持原工具。
      if (!keepTool) _tool = PaintTool.brush;
    });
  }

  // ===== 部件池：贴入 =====

  /// 部件的默认落点：类别自带锚点（与挖件脚本 UV 一致）。
  (int, int) _partAnchor(SkinPartCategory cat) => (cat.anchorX, cat.anchorY);

  /// 把当前选中的部件按画笔色重着色后贴到画布。走 undo/预览链路，
  /// 和手动画的一笔完全一样可撤销。三种形态分派：
  /// 贴片/整面走单块 placePart（整面全不透明即整块覆盖）；联动壳走六面 placeKit。
  ///
  /// [dropCell] 为拖放落点（以落点为中心贴）；[anchorOverride] 供微调重贴。
  Future<void> _applyPart(
      {(int, int)? dropCell, (int, int)? anchorOverride, UvRect? faceRect}) async {
    if (_layer != SkinEditLayer.skin) return;
    if (!_ensureEditable()) return;
    // 3D 落点给了面矩形时，先确认部件整块塞得进这个面：塞不进就明确拒绝，
    // 而不是夹到一半越界到隔壁部位（那是"半个眼睛长在头顶"的来源）。
    final dropping = _selectedPart;
    if (faceRect != null && _partMode != _PartMode.shell && dropping != null) {
      if (!partFitsFace(dropping.w, dropping.h, faceRect)) {
        if (mounted) {
          setState(() => _statusHint =
              '「${dropping.category.label}」${dropping.w}×${dropping.h} 塞不进这个面'
              '（${faceRect.w}×${faceRect.h}）。换更小的部件，或用「整面替换」贴到更大的面。');
        }
        return;
      }
    }
    final brush = _brush.toARGB32();
    // 贴入前留一份像素底片：贴完后 diff 出真正被部件盖写的像素，
    // 记进 _pasteRecords 供「无+确认」按部位还原（只还原被盖的，不碰手绘）。
    final before = Uint8List.fromList(_pixels);
    _pushUndo();
    String hint;
    _LastPlacement? placement;
    if (_partMode == _PartMode.shell) {
      final kit = _selectedKit;
      if (kit == null) {
        hint = '先选一套联动壳';
      } else {
        final colored = recolorKit(kit, brush);
        placeKit(_pixels, kit, colored, mirror: _partMirror);
        hint = '已换「${kit.name}」整套六面并成套着色';
        placement = _LastPlacement(
          region: _activeRegion ?? 'arms',
          kit: kit,
          coloredKit: colored,
          anchorX: 0,
          anchorY: 0,
          dropPlaced: false,
          partMirror: _partMirror,
        );
      }
    } else {
      final part = _selectedPart;
      if (part == null) {
        hint = '先选一个部件';
      } else {
        final colored = recolorPart(part, brush);
        final (ax, ay) = anchorOverride ??
            (dropCell != null
                ? _dropAnchorFor(part, dropCell, faceRect)
                : _partAnchor(part.category));
        final mirrorTo = part.category.mirrorAnchor;
        if (_partMirror && mirrorTo != null) {
          // 四肢镜像：左右臂/腿是 y16 / y48 两个独立 UV 区，原锚点 + 对侧锚点各贴一份，
          // 对侧那份像素左右翻转。和画笔"两边都落笔"一致，画面另一半才会跟着有部件。
          placePart(_pixels, colored,
              w: part.w, h: part.h, anchorX: ax, anchorY: ay);
          placePart(_pixels, colored,
              w: part.w,
              h: part.h,
              anchorX: mirrorTo.$1,
              anchorY: mirrorTo.$2,
              mirror: true);
        } else {
          // 非四肢（脸/身/帽）仍按块内翻转；单侧部件未开镜像时保持原样贴一份。
          placePart(
            _pixels,
            colored,
            w: part.w,
            h: part.h,
            anchorX: ax,
            anchorY: ay,
            mirror: _partMirror && mirrorTo == null,
          );
        }
        hint = '已${part.category.isPanel ? '替换整面' : '贴入'}「${part.category.label}」并换成当前画笔色';
        placement = _LastPlacement(
          region: _activeRegion ?? 'arms',
          part: part,
          coloredPart: colored,
          anchorX: ax,
          anchorY: ay,
          dropPlaced: dropCell != null || anchorOverride != null,
          partMirror: _partMirror,
        );
      }
    }
    // 记下这次贴入实际改写的像素（透明区不覆盖，diff 自动跳过），
    // 落到「当前落笔部位」名下；没落过笔就归到 'arms' 兜底，
    // 保证「无+确认」总能清掉最近贴的那批部件。
    _recordPaste(before);
    _lastPlacement = placement;
    if (_selectedPart != null) _rememberRecentPart(_selectedPart!.id);
    if (_selectedKit != null) _rememberRecentPart(_selectedKit!.id);
    _rememberColor(_brush);
    _ghostCell = null;
    _ghostData = null;
    _afterEdit(preview: false);
    await _refreshPreview(only: _layer);
    if (mounted) setState(() => _statusHint = hint);
  }

  /// 微调最近一次贴入的部件 1 格：先还原上次贴入覆盖区，再在新位置重贴。
  Future<void> _nudgeLastPlacement(int dx, int dy) async {
    final last = _lastPlacement;
    if (last == null || last.part == null || last.coloredPart == null) return;
    if (_layer != SkinEditLayer.skin) return;
    if (!_ensureEditable()) return;
    final part = last.part!;
    final nx = last.anchorX + dx;
    final ny = last.anchorY + dy;
    if (nx < 0 || ny < 0 || nx + part.w > 64 || ny + part.h > 64) return;
    // 还原最近一次贴入（仅当记录仍存在）。
    if (_pasteRecords.isNotEmpty) {
      _pushUndo();
      final rec = _pasteRecords.removeLast();
      setState(() {
        restorePaste(_pixels, rec);
      });
    }
    final colored = last.coloredPart!;
    final mirrorTo = part.category.mirrorAnchor;
    setState(() {
      if (last.partMirror && mirrorTo != null) {
        placePart(_pixels, colored,
            w: part.w, h: part.h, anchorX: nx, anchorY: ny);
        placePart(_pixels, colored,
            w: part.w,
            h: part.h,
            anchorX: mirrorTo.$1,
            anchorY: mirrorTo.$2,
            mirror: true);
      } else {
        placePart(_pixels, colored,
            w: part.w,
            h: part.h,
            anchorX: nx,
            anchorY: ny,
            mirror: last.partMirror && mirrorTo == null);
      }
      _lastPlacement = _LastPlacement(
        region: last.region,
        part: part,
        coloredPart: colored,
        anchorX: nx,
        anchorY: ny,
        dropPlaced: true,
        partMirror: last.partMirror,
      );
    });
    _afterEdit(preview: false);
    await _refreshPreview(only: _layer);
    if (mounted) setState(() => _statusHint = '已微调到 ($nx, $ny)');
  }

  /// 把这次贴入实际改写的像素记成一条记录，落到当前落笔部位名下。
  /// 没落过笔就归到 'arms' 兜底，保证「无+确认」总能清掉最近贴的那批部件。
  void _recordPaste(Uint8List before) {
    final rec = capturePaste(before, _pixels, _activeRegion ?? 'arms');
    if (rec.offsets.isEmpty) return;
    _pasteRecords.add(rec);
    if (_pasteRecords.length > _pasteRecordLimit) {
      _pasteRecords.removeAt(0);
    }
  }

  /// 「无 + 确认」：把当前落笔部位上部件贴入时盖写的像素还原成贴入前的值。
  /// 只动落在 [region] 的那批记录，逆序还原（后贴的先撤），不碰其它部位和手绘。
  Future<void> _clearRegionParts() async {
    if (_layer != SkinEditLayer.skin) return;
    if (!_ensureEditable()) return;
    final region = _activeRegion ?? 'arms';
    // 找出属于该部位的记录；没有就只清状态，不动画布。
    final hits = _pasteRecords.where((r) => r.region == region).toList();
    if (hits.isEmpty) {
      if (mounted) {
        setState(() {
          _clearRegionPending = false;
          _statusHint = '当前部位没有可清除的部件贴图';
        });
      }
      return;
    }
    _pushUndo();
    setState(() {
      for (final rec in hits.reversed) {
        restorePaste(_pixels, rec);
      }
      _pasteRecords.removeWhere((r) => r.region == region);
      _lastPlacement = null;
      _afterEdit(preview: false);
    });
    await _refreshPreview(only: _layer);
    if (mounted) {
      setState(() {
        _clearRegionPending = false;
        _statusHint = '已清除「${_regionCn(region)}」的部件贴图，可以直接手绘';
      });
    }
  }

  String _statusHint = '';

  // ===== 导出 =====

  /// [normalize] 只对皮肤层生效：合成后把内层透明/半透明像素补成不透明
  /// （Java 版内层不允许透明，否则游戏里会出现占位色），外层保留透明与半透明。
  Future<Uint8List?> _exportLayer(SkinEditLayer layer,
      {bool normalize = true}) async {
    if (layer == SkinEditLayer.cape) {
      final buffer = _capePixels;
      return buffer == null ? null : encodeLayerPng(buffer, layer);
    }
    final buffer = normalize ? _skinExportBuffer : _skinComposite;
    return encodeLayerPng(buffer, layer);
  }

  Future<void> _save({bool thenRecolor = false}) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      // 导出 = 全部可见层合成 + 内层不透明归一；不再需要先把 _pixels 存回。
      final png = await _exportLayer(SkinEditLayer.skin);
      if (png == null || !mounted) return;
      final capePng = _capePixels == null
          ? null
          : await _exportLayer(SkinEditLayer.cape);
      if (!mounted) return;
      _dirty = false;
      _draftTimer?.cancel();
      _previewTimer?.cancel();
      unawaited(SkinDraftStore.clear(slot: 'manual'));
      Navigator.of(context)
          .pop(ManualPaintResult(png, capePng: capePng, openRecolor: thenRecolor));
    } catch (e) {
      widget.onWarn?.call('导出失败：$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  /// 有未保存修改时返回上一页先弹确认框。
  Future<void> _handleBack(bool didPop, Object? result) async {
    if (didPop) return;
    if (!_dirty) {
      if (mounted) Navigator.of(context).pop();
      return;
    }
    final leave = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('还有未保存的修改'),
        content: const Text('直接离开会丢失当前绘制结果；草稿已自动暂存，下次打开可从空白画布恢复。'),
        actions: [
          TextButton(
            key: const Key('manual_leave_cancel'),
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('继续编辑'),
          ),
          TextButton(
            key: const Key('manual_leave_confirm'),
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('放弃修改并离开'),
          ),
        ],
      ),
    );
    if (leave == true && mounted) {
      setState(() => _dirty = false);
      Navigator.of(context).pop();
    }
  }

  // ===== 换色面板（按色系替换） =====

  void _recomputeRecolorMask() {
    final src = _recolorSrc;
    final p = _pixels;
    if (!_recolorPanelOpen || _showOriginal) {
      _recolorMask = null;
      _recolorCount = 0;
      return;
    }
    final bounds = _recolorLimitFocus ? _viewBounds : null;
    final m = recolorMatchMask(
      p,
      source: src,
      hueTolerance: _recolorHue,
      saturationTolerance: _recolorSat,
      bounds: bounds,
    );
    _recolorMask = m;
    _recolorCount = countMask(m);
  }

  void _applyRecolorPanel() {
    if (_showOriginal) {
      widget.onWarn?.call('对比原图中，关闭对比后再替换。');
      return;
    }
    if (!_ensureEditable()) return;
    _pushUndo();
    final changed = recolorFamily(
      _pixels,
      source: _recolorSrc,
      target: _recolorDst,
      hueTolerance: _recolorHue,
      saturationTolerance: _recolorSat,
      bounds: _recolorLimitFocus ? _viewBounds : null,
    );
    setState(() {
      _dominantsRefresh();
      _recomputeRecolorMask();
      _statusHint = changed == 0
          ? '没有匹配的像素：放宽色相容差或关闭「限当前视图」'
          : '已按色系替换 $changed 格';
      _afterEdit(preview: false);
    });
    _refreshPreview(only: _layer);
  }

  void _dominantsRefresh() {
    _skinPalette = extractDominantColors(_displayPixels);
  }

  /// 精确替换整图某色（不走容差）。
  void _applyExactReplace() {
    if (_showOriginal) return;
    if (!_ensureEditable()) return;
    _pushUndo();
    final changed = replaceColor(
      _pixels,
      from: _recolorSrc,
      to: _recolorDst,
      bounds: _recolorLimitFocus ? _viewBounds : null,
    );
    setState(() {
      _recomputeRecolorMask();
      _statusHint = changed == 0
          ? '没有与源色完全相同的像素'
          : '已精确替换 $changed 格';
      _afterEdit(preview: false);
    });
    _refreshPreview(only: _layer);
  }

  // ===== 二期②：按当前色一键换整图色系 =====

  /// 手绘页最顺手的标准动作：把画笔当前色（作为源色系）在**整张图**上按色系
  /// 换成第二色，保留明暗层次；可撤销、可刷新主色板与预览。容差沿用
  /// 「按色系替换」面板里的色相/饱和容差（面板收起也生效）。
  void _quickRecolorFamily() {
    if (_showOriginal) {
      widget.onWarn?.call('对比原图中，关闭对比后再替换。');
      return;
    }
    if (!_ensureEditable()) return;
    _pushUndo();
    final changed = recolorFamily(
      _pixels,
      source: _brush,
      target: _brush2,
      hueTolerance: _recolorHue,
      saturationTolerance: _recolorSat,
    );
    setState(() {
      _recolorSrc = _brush;
      _recolorDst = _brush2;
      _dominantsRefresh();
      _recomputeRecolorMask();
      _statusHint = changed == 0
          ? '没有与当前色同色系的像素（可换主色，或在「按色系替换」面板放宽容差）'
          : '已把与当前色同色系的 $changed 格换成第二色（整图）';
      _afterEdit(preview: false);
    });
    _refreshPreview(only: _layer);
  }

  // ===== 四期：渐变填充 =====

  /// 渐变落点：有选区就用选区（mask 限制）；没选区就取点击处所在 UV 面。
  int _applyGradientAt(int gx, int gy) {
    final sel = _selectionMask;
    UvRect? area;
    if (sel != null) {
      area = selectionBounds(sel);
    } else {
      final outer = _layer == SkinEditLayer.skin ? _focus?.outer : false;
      area = uvFaceAt(gx, gy, outer: outer)?.rect ??
          (outer == true ? null : _faceRectAt(gx, gy));
    }
    area ??= _viewBounds;
    final pal =
        _gradientPalette ? _skinPalette.map((e) => e.color).toList() : null;
    return fillGradient(
      _pixels,
      from: _brush,
      to: _brush2,
      area: area,
      radial: _gradientRadial,
      mask: sel,
      palette: pal,
    );
  }

  // ===== 颜色工具 =====

  void _swapBrushColors() {
    setState(() {
      final t = _brush;
      _brush = _brush2;
      _brush2 = t;
    });
  }

  void _selectBrushColor(Color c, {bool remember = true}) {
    setState(() {
      _brush = c;
      if (remember) _rememberColor(c);
      if (_tool == PaintTool.picker || _tool == PaintTool.eraser) {
        _tool = PaintTool.brush;
      }
    });
  }

  // ===== 视图 / 对比 / 缩放 =====

  void _toggleCompare() {
    final hasOrig =
        _layer == SkinEditLayer.cape ? _origCapePixels != null : _origSkinPixels != null;
    if (!hasOrig) return;
    setState(() {
      _showOriginal = !_showOriginal;
      _recomputeRecolorMask();
      _statusHint = _showOriginal ? '正在显示原图（对比模式，只读）' : '已回到当前绘制结果';
    });
  }

  /// 油漆桶「只填当前面」：找出点击处所在的内层 UV 面。
  UvRect? _faceRectAt(int gx, int gy) {
    for (final r in kBaseRegions) {
      final rect = UvRect(r.x, r.y, r.w, r.h);
      if (rect.contains(gx, gy)) return rect;
    }
    return null;
  }

  void _resetZoom() {
    setState(() {
      _zoom = 1.0;
      _pan = Offset.zero;
    });
  }

  String _hoverText() {
    final h = _hoverCell;
    if (h == null) return '悬停画布查看坐标与像素色（滚轮缩放 0.25–6.0× / 空格+拖动平移）';
    final c = readCell(_displayPixels, h.$1, h.$2);
    final hex = c == null || c.a == 0
        ? '透明'
        : '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';
    return '坐标 (${h.$1}, ${h.$2}) · $hex${_mirror ? ' · 镜像已开' : ''}';
  }

  // ===== 选区操作 =====

  void _clearSelection() {
    setState(() {
      _selectionMask = null;
      _selStart = null;
      _selEnd = null;
      _lassoPoints = [];
      _movingSelection = false;
    });
  }

  PaintRegion? _regionByName(String name) {
    for (final r in kBaseRegions) {
      if (r.name == name) return r;
    }
    return null;
  }

  String? _oppositeRegionName(String name) {
    const pairs = <String, String>{
      '右臂·前': '左臂·前',
      '左臂·前': '右臂·前',
      '右臂·后': '左臂·后',
      '左臂·后': '右臂·后',
      '右臂·右': '左臂·左',
      '左臂·左': '右臂·右',
      '右臂·左': '左臂·右',
      '左臂·右': '右臂·左',
      '右臂·顶': '左臂·顶',
      '左臂·顶': '右臂·顶',
      '右臂·下': '左臂·下',
      '左臂·下': '右臂·下',
      '右腿·前': '左腿·前',
      '左腿·前': '右腿·前',
      '右腿·后': '左腿·后',
      '左腿·后': '右腿·后',
      '右腿·右': '左腿·左',
      '左腿·左': '右腿·右',
      '右腿·左': '左腿·右',
      '左腿·右': '右腿·左',
      '右腿·顶': '左腿·顶',
      '左腿·顶': '右腿·顶',
      '右腿·下': '左腿·下',
      '左腿·下': '右腿·下',
    };
    return pairs[name];
  }

  void _selectionAction(void Function() body) {
    if (_selectionMask == null || _showOriginal) return;
    if (!_ensureEditable()) return;
    _pushUndo();
    setState(() {
      body();
      _afterEdit(preview: false);
    });
    _refreshPreview(only: _layer);
  }

  // ===== 部件拖放 =====
  /// 把拖入的部件/壳贴到拖放格（拖放点为部件中心）。
  Future<void> _placeDropped(_PartDragData data, (int, int) cell,
      {UvRect? faceRect}) async {
    if (_layer != SkinEditLayer.skin) {
      widget.onWarn?.call('只能在皮肤层贴部件，请先切到皮肤层。');
      return;
    }
    if (data.kit != null) {
      setState(() {
        _partMode = _PartMode.shell;
        _shellName = data.shellName ?? _shellName;
        _selectedKit = data.kit;
        _selectedPart = null;
        _clearRegionPending = false;
      });
      await _applyPart(dropCell: cell, faceRect: faceRect);
    } else if (data.part != null) {
      setState(() {
        _partMode = data.part!.category.isPanel ? _PartMode.panel : _PartMode.patch;
        _partCategory = data.part!.category;
        _selectedPart = data.part;
        _selectedKit = null;
        _clearRegionPending = false;
      });
      await _applyPart(dropCell: cell, faceRect: faceRect);
    }
    _rememberRecentPart(data.key);
  }

  void _rememberRecentPart(String key) {
    _recentPartIds.remove(key);
    _recentPartIds.insert(0, key);
    if (_recentPartIds.length > 8) _recentPartIds.removeLast();
  }

  /// 拖入画布时计算落点锚点（居中到拖放格）。
  ///
  /// 给了 [faceRect] 时改成「在面内居中 + 夹回面矩形」：3D 落点常常贴着
  /// 面的边缘，纯居中会整块飘到隔壁部位去。
  (int, int) _dropAnchorFor(SkinPart part, (int, int) cell, [UvRect? faceRect]) {
    if (faceRect != null) {
      final inside =
          anchorCenteredInFace(cell.$1, cell.$2, part.w, part.h, faceRect);
      if (inside != null) return inside;
    }
    final ax = (cell.$1 - part.w ~/ 2).clamp(0, 64 - 1);
    final ay = (cell.$2 - part.h ~/ 2).clamp(0, 64 - 1);
    return (ax, ay);
  }

  // ===== 3D 落点：拾取 → 部位校验 → 仍走 _placeDropped =====

  /// 部件分类属于哪个部位 / 哪一层：看它默认锚点落在哪个 UV 面就知道了，
  /// 不另写一张 category → part 的表（写了必然和部件池脱节）。
  UvFace? _categoryFace(SkinPartCategory cat) =>
      uvFaceAt(cat.anchorX, cat.anchorY);

  UvFace? _faceOf(String part, String face, {required bool outer}) {
    for (final f in kAllSkinFaces) {
      if (f.part == part && f.face == face && f.outer == outer) return f;
    }
    return null;
  }

  /// 拖动经过 3D 视图：拾取当前格并让页面画幽灵格。
  ///
  /// 节流在视图内部做（同一时刻只允许一个拾取在途），这里不用再管——
  /// 每一帧都发一个 await 才是拖动迟滞的真凶。
  Future<void> _hover3dDuringDrag(Offset globalPos) async {
    final st = _view3dKey.currentState;
    final box = _view3dBoxKey.currentContext?.findRenderObject();
    if (st == null || box is! RenderBox) return;
    final hit = await st.hoverAt(box.globalToLocal(globalPos));
    if (!mounted) return;
    if (hit?.gx != _drag3dHit?.gx ||
        hit?.gy != _drag3dHit?.gy ||
        hit?.part != _drag3dHit?.part) {
      setState(() => _drag3dHit = hit);
    }
  }

  /// 松手：把落点翻成网格坐标，做部位校验，再交给原地贴入链路。
  Future<void> _dropOn3d(DragTargetDetails<_PartDragData> details) async {
    final st = _view3dKey.currentState;
    final box = _view3dBoxKey.currentContext?.findRenderObject();
    setState(() => _drag3dHit = null);
    if (st == null || box is! RenderBox) return;
    final hit = await st.pickAt(box.globalToLocal(details.offset), force: true);
    await st.clearHover();
    if (!mounted) return;
    if (hit == null) {
      setState(() => _pick3dNote = '落点不在模型上，松手要落在人物身上');
      widget.onWarn?.call('落点不在模型上，请松手在人物身上。');
      return;
    }
    final hitFace = uvFaceAt(hit.gx, hit.gy, outer: hit.outer);
    final data = details.data;
    final cat = data.part?.category;
    UvRect? faceRect;
    if (hitFace != null && cat != null) {
      final catFace = _categoryFace(cat);
      if (catFace != null &&
          (catFace.part != hitFace.part || catFace.outer != hitFace.outer)) {
        final msg = '「${cat.label}」属于 ${partLabel(catFace.part)}，'
            '落点是 ${hitFace.label}——请贴到对应部位。';
        setState(() => _pick3dNote = msg);
        widget.onWarn?.call(msg);
        return;
      }
      // 同部位同层：锚点夹在「同类面」里，落点只在这个面上挪，不跨到隔壁面。
      final sameFace =
          _faceOf(hitFace.part, catFace?.face ?? hitFace.face, outer: hitFace.outer);
      faceRect = (sameFace ?? hitFace).rect;
    }
    setState(() => _pick3dNote =
        '已贴到 ${hitFace?.label ?? '(${hit.gx},${hit.gy})'}');
    await _placeDropped(data, (hit.gx, hit.gy), faceRect: faceRect);
  }

  // ===== 三期：3D 直接涂画 =====

  /// 开关 3D 涂画。只作用于皮肤层和可用的 3D 视图；走不通就明确提示、不改状态。
  Future<void> _set3dPaint(bool on) async {
    final st = _view3dKey.currentState;
    if (on) {
      if (_layer != SkinEditLayer.skin) {
        setState(() => _pick3dNote = '3D 涂画只作用于皮肤层：披风请在 2D 画布上绘制');
        return;
      }
      if (st == null || (!st.available && !widget.debugAllow3dPaint)) {
        setState(() => _pick3dNote =
            '3D 涂画不可用：3D 视图尚未就绪或 WebView2 运行时缺失，2D 画布与部件拖放不受影响');
        return;
      }
    }
    setState(() {
      _paint3d = on;
      _paint3dHit = null;
      _pick3dNote = on
          ? '3D 涂画已开启：左键在模型上落笔，右键拖动旋转，滚轮缩放'
          : '已退出 3D 涂画：左键拖动恢复旋转视角';
      _statusHint = on ? '3D 涂画中：左键落笔 / 右键旋转' : '已退出 3D 涂画';
    });
    await st?.setPaintMode(on, brushSize: _brushSize);
  }

  /// 页面推来的 3D 涂画事件（left down/move/up → postMessage）。
  /// 直接喂给与 2D 画布同一套笔触函数，像素结果逐格一致。
  void _on3dPaint(SkinPaintEvent e) {
    if (!mounted || !_paint3d) return;
    if (_layer != SkinEditLayer.skin) return;
    switch (e.phase) {
      case SkinPaintPhase.down:
        final hit = e.hit;
        if (hit == null) return;
        _paint3dHit = hit;
        if (_showOriginal) {
          widget.onWarn?.call('当前显示原图（对比模式），关闭对比后再涂画。');
          return;
        }
        _strokeBegin((hit.gx, hit.gy));
        _schedulePaint3dPreview();
      case SkinPaintPhase.move:
        final hit = e.hit;
        if (hit == null) return;
        _paint3dHit = hit;
        _strokeContinue((hit.gx, hit.gy));
        _schedulePaint3dPreview();
      case SkinPaintPhase.up:
        _paint3dPreviewTimer?.cancel();
        _paint3dPreviewTimer = null;
        _strokeEnd();
        if (mounted) {
          final hit = _paint3dHit;
          final label = hit == null
              ? ''
              : '${uvFaceAt(hit.gx, hit.gy, outer: hit.outer)?.label ?? ''} ';
          setState(() {
            _pick3dNote = '3D 涂画：一笔已写入（$label可 Ctrl+Z 撤销）';
            // 清掉落点，让面板底部显示上面这条「一笔已写入」提示
            _paint3dHit = null;
          });
        }
    }
  }

  /// 单测入口：模拟 WebView 推来一条 3D 涂画事件（生产走 onPaint 同一条链路）。
  @visibleForTesting
  void debugFeed3dPaint(SkinPaintEvent e) => _on3dPaint(e);

  /// 3D 涂画过程中的实时回显：节流刷新当前图层纹理（80ms 一次），
  /// 抬笔后仍由 _strokeEnd → _afterEdit 的防抖预览做最终落盘。
  void _schedulePaint3dPreview() {
    if (_paint3dPreviewTimer != null) return;
    _paint3dPreviewTimer = Timer(const Duration(milliseconds: 80), () {
      _paint3dPreviewTimer = null;
      if (!mounted || !_paint3d) return;
      _refreshPreview(only: _layer);
    });
  }

  // ===== 参考图描摹 =====

  Future<void> _pickTraceImage() async {
    try {
      final picked = await FilePicker.platform.pickFiles(
        type: FileType.image,
        withData: true,
        dialogTitle: '选一张参考图垫在画布下面',
      );
      final file = picked?.files.isNotEmpty == true ? picked!.files.first : null;
      if (file == null) return;
      var bytes = file.bytes;
      if (bytes == null && file.path != null) {
        bytes = await File(file.path!).readAsBytes();
      }
      if (bytes == null) return;
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      final img = frame.image;
      final data = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
      if (!mounted) return;
      setState(() {
        _traceImage?.dispose();
        _traceImage = img;
        _traceRgba = data?.buffer.asUint8List();
        _traceImgW = img.width;
        _traceImgH = img.height;
        _traceScale = 1;
        _traceOffset = Offset.zero;
        _traceVisible = true;
        _traceSwatches = const [];
      });
    } catch (e) {
      widget.onWarn?.call('读取参考图失败：$e');
    }
  }

  void _clearTrace() {
    setState(() {
      _traceImage?.dispose();
      _traceImage = null;
      _traceRgba = null;
      _traceImgW = 0;
      _traceImgH = 0;
      _traceSwatches = const [];
      _traceScale = 1;
      _traceOffset = Offset.zero;
    });
  }

  /// 底图落位：整块画布就是「当前面」（聚焦时画布本身就是那个面），
  /// 所以按面贴入 = 铺满当前画布 + 超出部分裁掉。
  ({Rect dest, Rect clip})? _traceGeometry(double w, double h) {
    final img = _traceImage;
    if (img == null || !_traceVisible || w <= 0 || h <= 0) return null;
    final view = Rect.fromLTWH(0, 0, w, h);
    final dest = traceDestRect(
      target: view,
      image: Size(img.width.toDouble(), img.height.toDouble()),
      scale: _traceScale,
      offset: _traceOffset,
    );
    return (dest: dest, clip: view);
  }

  /// 取色：只看「当前铺在面上的那一块」，整图平均出来永远是灰的。
  List<ui.Color> _traceColorsForCurrentFace() {
    final rgba = _traceRgba;
    final img = _traceImage;
    if (rgba == null || img == null) return const [];
    final faceW = (_focus?.w ?? 64).toDouble();
    final faceH = (_focus?.h ?? _layer.bufferRows).toDouble();
    final imgSize = Size(img.width.toDouble(), img.height.toDouble());
    final view = Rect.fromLTWH(0, 0, faceW, faceH);
    final dest = traceDestRect(
        target: view, image: imgSize, scale: _traceScale, offset: _traceOffset);
    final src = traceSourceRegion(dest: dest, image: imgSize, visible: view);
    return dominantColorsFromRgba(
      rgba: rgba,
      width: img.width,
      height: img.height,
      region: src,
    );
  }

  // ===== 键盘快捷键 =====

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.space) {
      if (event is KeyDownEvent && !_spaceDown) {
        setState(() => _spaceDown = true);
      } else if (event is KeyUpEvent && _spaceDown) {
        setState(() {
          _spaceDown = false;
          _panning = false;
        });
      }
      return KeyEventResult.handled;
    }
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final ctrl = HardwareKeyboard.instance.isControlPressed ||
        HardwareKeyboard.instance.isMetaPressed;
    if (ctrl || HardwareKeyboard.instance.isAltPressed) {
      return KeyEventResult.ignored;
    }
    // 描摹底图微调：底图不写像素，方向键只挪它，所以优先级高于工具键。
    if (_traceImage != null) {
      const step = 2.0;
      Offset? delta;
      if (key == LogicalKeyboardKey.arrowLeft) delta = const Offset(-step, 0);
      if (key == LogicalKeyboardKey.arrowRight) delta = const Offset(step, 0);
      if (key == LogicalKeyboardKey.arrowUp) delta = const Offset(0, -step);
      if (key == LogicalKeyboardKey.arrowDown) delta = const Offset(0, step);
      if (delta != null) {
        setState(() => _traceOffset = _traceOffset + delta!);
        return KeyEventResult.handled;
      }
    }
    if (key == LogicalKeyboardKey.keyB) {
      _selectTool(PaintTool.brush);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyE) {
      _selectTool(PaintTool.eraser);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyG) {
      _selectTool(PaintTool.fill);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyL) {
      _selectTool(PaintTool.line);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyR) {
      _selectTool(PaintTool.rect);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyF) {
      _selectTool(PaintTool.filledRect);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyP) {
      _selectTool(PaintTool.picker);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyS) {
      _selectTool(PaintTool.shade);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.keyX) {
      _swapBrushColors();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.escape) {
      _clearSelection();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.delete || key == LogicalKeyboardKey.backspace) {
      if (_selectionMask != null) {
        _selectionAction(() => clearSelectionPixels(_pixels, _selectionMask!));
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    final ch = event.character;
    if (ch == '1' || ch == '2' || ch == '3' || ch == '4') {
      final s = int.parse(ch!);
      setState(() => _brushSize = s);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _selectTool(PaintTool t) {
    setState(() {
      _tool = t;
      _shapeStart = null;
      _shapeEnd = null;
      _dragKey = null;
      _selStart = null;
      _selEnd = null;
      _lassoPoints = [];
      _strokeFace = null;
      _strokeBase = null;
    });
  }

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
                Center(child: _buildCanvas(c, side)),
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
                      child: Text(
                        _hoverText(),
                        key: const Key('manual_cursor_info'),
                        style: TextStyle(fontSize: 11.5, color: c.muted),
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

  Widget _manualPanelShell(McColors c, Widget child) => Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: c.card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: c.line2.withValues(alpha: 0.7)),
          boxShadow: const [
            BoxShadow(
              color: Color(0x0F2B547D),
              blurRadius: 16,
              offset: Offset(0, 6),
            ),
          ],
        ),
        child: child,
      );

  /// 效果图 14 宽屏三栏：左工具与颜色、中画布、右图层与实时预览。
  Widget _buildWideDesktop(McColors c, BoxConstraints cons) {
    final side = (cons.maxWidth * 0.30).clamp(320.0, 480.0).toDouble();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: 360,
            child: SingleChildScrollView(
              child: _manualPanelShell(
                c,
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _sectionLabel(c, Icons.tune_rounded, '工具与颜色'),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                            child: _manualLayerChip(c, SkinEditLayer.skin)),
                        const SizedBox(width: 8),
                        Expanded(
                            child: _manualLayerChip(c, SkinEditLayer.cape)),
                      ],
                    ),
                    if (!_hasCape)
                      TextButton.icon(
                        key: const Key('manual_add_cape'),
                        onPressed: () =>
                            setState(() => _capePixels = newLayerBuffer()),
                        icon: const Icon(Icons.add, size: 15),
                        label: const Text('新建空白披风（64×32）',
                            style: TextStyle(fontSize: 12)),
                      ),
                    const SizedBox(height: 10),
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
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (_draft != null && !_dirty)
                    Container(
                      key: const Key('manual_draft_banner'),
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: c.card2,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                            color: c.diamond.withValues(alpha: 0.6)),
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
                  _manualPanelShell(
                    c,
                    Column(
                      children: [
                        Row(
                          children: [
                            const Text(
                              '画布',
                              style: TextStyle(
                                fontSize: 14,
                                fontWeight: FontWeight.w700,
                                color: Color(0xFF1F3850),
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              _layer == SkinEditLayer.skin
                                  ? '64×64 皮肤贴图'
                                  : '64×32 披风贴图',
                              style: TextStyle(fontSize: 11, color: c.muted),
                            ),
                            const Spacer(),
                            Text(
                              _tool.label,
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                                color: c.grassDeep,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Center(child: _buildCanvas(c, side)),
                        const SizedBox(height: 12),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          alignment: WrapAlignment.center,
                          children: [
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
                              label: const Text('3D 落点与涂画',
                                  style: TextStyle(fontSize: 11.5)),
                              style: FilledButton.styleFrom(
                                visualDensity: VisualDensity.compact,
                                minimumSize: const Size(0, 28),
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 10),
                              ),
                            ),
                            _chipToggle(
                              key: const Key('manual_trace_toggle'),
                              label: '参考图描摹',
                              on: _tracePanelOpen,
                              onTap: () => setState(
                                  () => _tracePanelOpen = !_tracePanelOpen),
                            ),
                            if (_traceImage != null)
                              Text('底图已加载',
                                  style: TextStyle(fontSize: 11, color: c.muted)),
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
                        const SizedBox(height: 10),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            _hoverText(),
                            key: const Key('manual_cursor_info'),
                            style:
                                TextStyle(fontSize: 11.5, color: c.muted),
                          ),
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
                                  style: TextStyle(
                                      fontSize: 11.5, color: c.muted)),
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
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    _layer == SkinEditLayer.skin
                        ? '画布就是完整的 64×64 皮肤贴图。内层是角色本体，外层是帽子/外套那一圈半格厚的壳。'
                            '左侧选工具和颜色，右侧看实时预览。'
                        : '当前画的是披风贴图（64×32）。披风是独立图层，画完切回皮肤层可继续画本体；两层会一起保存。',
                    style:
                        TextStyle(fontSize: 11.5, color: c.muted, height: 1.6),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 12),
          SizedBox(
            width: 360,
            child: SingleChildScrollView(
              child: _manualPanelShell(
                c,
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        const Icon(Icons.layers_outlined,
                            size: 16, color: Color(0xFF2F7CF6)),
                        const SizedBox(width: 6),
                        const Text(
                          '图层与实时预览',
                          style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w700,
                            color: Color(0xFF1F3850),
                          ),
                        ),
                        const Spacer(),
                        if (_draftStatus.isNotEmpty && _dirty)
                          Text(
                            '草稿自动保存',
                            style: TextStyle(fontSize: 10, color: c.muted),
                          ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Container(
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                          colors: [
                            Color(0xFFF8FBFF),
                            Color(0xFFEAF4FF),
                            Color(0xFFD3E8FC)
                          ],
                        ),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      padding: const EdgeInsets.fromLTRB(8, 10, 8, 6),
                      child: Column(
                        children: [
                          SkinEditPreview(
                            skinPng: _previewPng,
                            capePng: _capePreviewPng,
                            cacheKey: _previewKey,
                            slim: _model == SkinModel.slim,
                            name: '手绘皮肤',
                            figureHeight: 180,
                          ),
                        ],
                      ),
                    ),
                    if (_undo.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      SkinHistoryStrip(
                        snapshots: _historySnapshots,
                        onSelect: _restoreHistory,
                        bufferHeight: _layer.bufferRows,
                      ),
                    ],
                    const SizedBox(height: 12),
                    _buildLayerPanel(c),
                    const SizedBox(height: 12),
                    if (_layer == SkinEditLayer.skin) ...[
                      _buildRegionJumper(c),
                      const SizedBox(height: 12),
                      _buildPartShelf(c),
                      const SizedBox(height: 10),
                      _buildViewControls(c),
                    ],
                    if (_draftStatus.isNotEmpty && _dirty)
                      Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text(_draftStatus,
                            style: TextStyle(fontSize: 10.5, color: c.muted)),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sectionLabel(McColors c, IconData icon, String text) => Row(
        children: [
          Icon(icon, size: 17, color: c.grass),
          const SizedBox(width: 8),
          Text(text,
              style: TextStyle(
                  fontSize: 14, fontWeight: FontWeight.w600, color: c.text)),
        ],
      );

  /// 五期：图层面板 —— 新建 / 删除 / 上移 / 下移 / 合并 / 显隐 / 锁定 /
  /// 不透明度 / 切换活动层。绘制、选区、部件与换色只作用于活动层；
  /// 画布 / 3D / 草稿 / 导出都看全部可见层的合成结果。
  Widget _buildLayerPanel(McColors c) {
    final isSkin = _layer == SkinEditLayer.skin;
    final activeIdx = _activeSkinLayer;
    return Container(
      key: const Key('manual_layers_panel'),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.layers, size: 15, color: c.grass),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  isSkin
                      ? '绘制图层（共 ${_skinLayers.length}/$kMaxSkinLayers 层，自下而上合成；绘制只落在活动层）'
                      : '绘制图层只作用于皮肤层；当前在披风层（披风是独立单层）',
                  style: TextStyle(fontSize: 11.5, color: c.muted),
                ),
              ),
              TextButton.icon(
                key: const Key('manual_layer_add'),
                onPressed:
                    (isSkin && _skinLayers.length < kMaxSkinLayers)
                        ? _addSkinLayer
                        : null,
                icon: const Icon(Icons.add, size: 15),
                label: const Text('新建图层', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          // 顶层排最上面
          for (var i = _skinLayers.length - 1; i >= 0; i--) _layerRow(c, i),
          const SizedBox(height: 4),
          Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              OutlinedButton.icon(
                key: const Key('manual_layer_up'),
                onPressed: (isSkin && activeIdx < _skinLayers.length - 1)
                    ? () => _moveActiveSkinLayer(1)
                    : null,
                icon: const Icon(Icons.arrow_upward, size: 14),
                label: const Text('上移', style: TextStyle(fontSize: 12)),
              ),
              OutlinedButton.icon(
                key: const Key('manual_layer_down'),
                onPressed:
                    (isSkin && activeIdx > 0) ? () => _moveActiveSkinLayer(-1) : null,
                icon: const Icon(Icons.arrow_downward, size: 14),
                label: const Text('下移', style: TextStyle(fontSize: 12)),
              ),
              OutlinedButton.icon(
                key: const Key('manual_layer_merge'),
                onPressed:
                    (isSkin && activeIdx > 0) ? _mergeActiveLayerDown : null,
                icon: const Icon(Icons.vertical_align_bottom, size: 14),
                label: const Text('合并到下层', style: TextStyle(fontSize: 12)),
              ),
              OutlinedButton.icon(
                key: const Key('manual_layer_delete'),
                onPressed: (isSkin && _skinLayers.length > 1)
                    ? _deleteActiveSkinLayer
                    : null,
                icon: const Icon(Icons.delete_outline, size: 14),
                label: const Text('删除活动层', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '导出时自动合成全部可见层，并把内层透明像素补成不透明（外层保持透明）。',
            style: TextStyle(fontSize: 11, color: c.muted),
          ),
        ],
      ),
    );
  }

  Widget _layerRow(McColors c, int i) {
    final l = _skinLayers[i];
    final isActive = i == _activeSkinLayer;
    return Container(
      key: Key('manual_layer_row_$i'),
      margin: const EdgeInsets.only(bottom: 4),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: isActive ? c.diamond.withValues(alpha: 0.12) : Colors.transparent,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
            color: isActive ? c.diamond : c.line.withValues(alpha: 0.5)),
      ),
      child: Row(
        children: [
          InkWell(
            key: Key('manual_layer_select_$i'),
            onTap: () => _setActiveSkinLayer(i),
            borderRadius: BorderRadius.circular(4),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                      isActive
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                      size: 15,
                      color: isActive ? c.diamond : c.muted),
                  const SizedBox(width: 4),
                  Text(
                    l.name,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: isActive ? FontWeight.w600 : FontWeight.normal,
                      color: isActive ? c.diamond : c.text,
                    ),
                  ),
                ],
              ),
            ),
          ),
          const Spacer(),
          IconButton(
            key: Key('manual_layer_vis_$i'),
            tooltip: l.visible ? '隐藏图层' : '显示图层',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
            padding: EdgeInsets.zero,
            onPressed: () => _toggleLayerVisible(i),
            icon: Icon(l.visible ? Icons.visibility : Icons.visibility_off,
                size: 16, color: l.visible ? c.text : c.muted),
          ),
          IconButton(
            key: Key('manual_layer_lock_$i'),
            tooltip: l.locked ? '解锁图层' : '锁定图层',
            visualDensity: VisualDensity.compact,
            constraints: const BoxConstraints(minWidth: 30, minHeight: 30),
            padding: EdgeInsets.zero,
            onPressed: () => _toggleLayerLocked(i),
            icon: Icon(l.locked ? Icons.lock : Icons.lock_open,
                size: 16, color: l.locked ? c.diamond : c.muted),
          ),
          SizedBox(
            width: 96,
            child: Slider(
              key: Key('manual_layer_opacity_$i'),
              value: l.opacity.clamp(0.1, 1.0),
              min: 0.1,
              max: 1.0,
              onChangeStart: (_) => _pushUndo(),
              onChanged: (v) => _setLayerOpacity(i, v),
            ),
          ),
          SizedBox(
            width: 34,
            child: Text('${(l.opacity * 100).round()}%',
                textAlign: TextAlign.right,
                style: TextStyle(fontSize: 10.5, color: c.muted)),
          ),
        ],
      ),
    );
  }

  /// 参考图描摹面板：垫图照着画，底图不进皮肤数据。
  Widget _buildTracePanel(McColors c) {
    final img = _traceImage;
    return Container(
      key: const Key('manual_trace_panel'),
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 10),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.texture, size: 15, color: c.grass),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  img == null
                      ? '参考图描摹：垫一张图在画布下面照着画（不进导出、不进草稿）'
                      : '底图 $_traceImgW×$_traceImgH · 铺满当前画布，超出部分裁掉',
                  style: TextStyle(fontSize: 11.5, color: c.muted),
                ),
              ),
              TextButton.icon(
                key: const Key('manual_trace_pick'),
                onPressed: _pickTraceImage,
                icon: const Icon(Icons.add_photo_alternate, size: 15),
                label: Text(img == null ? '选图' : '换图',
                    style: const TextStyle(fontSize: 12)),
              ),
              if (img != null)
                IconButton(
                  key: const Key('manual_trace_clear'),
                  onPressed: _clearTrace,
                  tooltip: '移除底图',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.close, size: 16),
                ),
            ],
          ),
          if (img != null) ...[
            const SizedBox(height: 4),
            Row(
              children: [
                Text('透明度', style: TextStyle(fontSize: 11.5, color: c.muted)),
                Expanded(
                  child: Slider(
                    key: const Key('manual_trace_opacity'),
                    value: _traceOpacity,
                    min: 0.10,
                    max: 0.90,
                    divisions: 16,
                    label: '${(_traceOpacity * 100).round()}%',
                    onChanged: (v) => setState(() => _traceOpacity = v),
                  ),
                ),
                Text('${(_traceOpacity * 100).round()}%',
                    style: TextStyle(fontSize: 11.5, color: c.muted)),
              ],
            ),
            Row(
              children: [
                Text('缩放', style: TextStyle(fontSize: 11.5, color: c.muted)),
                IconButton(
                  key: const Key('manual_trace_zoom_out'),
                  onPressed: () => setState(
                      () => _traceScale = (_traceScale * 0.9).clamp(0.4, 4.0)),
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.zoom_out, size: 16),
                ),
                Text('${_traceScale.toStringAsFixed(2)}×',
                    style: TextStyle(fontSize: 11.5, color: c.muted)),
                IconButton(
                  key: const Key('manual_trace_zoom_in'),
                  onPressed: () => setState(
                      () => _traceScale = (_traceScale * 1.1).clamp(0.4, 4.0)),
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.zoom_in, size: 16),
                ),
                const SizedBox(width: 4),
                _chipToggle(
                  key: const Key('manual_trace_flip'),
                  label: '水平翻转',
                  on: _traceFlip,
                  onTap: () => setState(() => _traceFlip = !_traceFlip),
                ),
                const SizedBox(width: 6),
                _chipToggle(
                  key: const Key('manual_trace_visible'),
                  label: _traceVisible ? '显示中' : '已隐藏',
                  on: _traceVisible,
                  onTap: () => setState(() => _traceVisible = !_traceVisible),
                ),
              ],
            ),
            Row(
              children: [
                TextButton(
                  key: const Key('manual_trace_align'),
                  onPressed: () => setState(() {
                    _traceScale = 1;
                    _traceOffset = Offset.zero;
                  }),
                  child: const Text('对齐到当前面', style: TextStyle(fontSize: 12)),
                ),
                TextButton(
                  key: const Key('manual_trace_sample'),
                  onPressed: () {
                    final colors = _traceColorsForCurrentFace();
                    setState(() => _traceSwatches = colors);
                    if (colors.isEmpty) {
                      widget.onWarn?.call('这张参考图在当前范围内取不到颜色。');
                    }
                  },
                  child: const Text('从参考图取色', style: TextStyle(fontSize: 12)),
                ),
                Expanded(
                  child: Text(
                    '上下左右用方向键微调：先点一下画布',
                    style: TextStyle(fontSize: 10.5, color: c.muted),
                  ),
                ),
              ],
            ),
            if (_traceSwatches.isNotEmpty)
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: [
                  for (final col in _traceSwatches)
                    InkWell(
                      onTap: () => setState(() {
                        _brush = col;
                        _rememberColor(col);
                      }),
                      child: Container(
                        width: 24,
                        height: 24,
                        decoration: BoxDecoration(
                          color: col,
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(color: c.line),
                        ),
                      ),
                    ),
                ],
              ),
          ],
        ],
      ),
    );
  }

  /// 3D 落点面板：部件从货架长按拖到模型上，松手贴在命中的那一面里；
  /// 三期起也是 3D 涂画画布（左键在模型上落笔，右键拖动旋转）。
  Widget _build3dPanel(McColors c) {
    final hit = _drag3dHit;
    final note = _pick3dNote;
    final paintHit = _paint3dHit;
    final String noteText;
    if (hit != null) {
      noteText = '将贴入：${uvFaceAt(hit.gx, hit.gy, outer: hit.outer)?.label ?? ''} '
          '(${hit.gx}, ${hit.gy})';
    } else if (_paint3d && paintHit != null) {
      noteText = '3D 涂画：${uvFaceAt(paintHit.gx, paintHit.gy, outer: paintHit.outer)?.label ?? ''} '
          '(${paintHit.gx}, ${paintHit.gy}) · 右键拖动旋转';
    } else if (note.isNotEmpty) {
      noteText = note;
    } else if (_paint3d) {
      noteText = '3D 涂画中：左键在模型上落笔，右键拖动旋转，滚轮缩放';
    } else {
      noteText = '提示：打开「3D 涂画」可直接在模型上落笔；不开时把部件拖到模型上可贴入';
    }
    return Container(
      key: const Key('manual_3d_panel'),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(
            color: _paint3d ? c.diamond.withValues(alpha: 0.7) : c.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.threed_rotation, size: 15, color: c.grass),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  _paint3d
                      ? '3D 涂画中：左键落笔 · 右键旋转 · 滚轮缩放'
                      : '左键拖动旋转；把部件拖到模型上可贴入',
                  style: TextStyle(
                      fontSize: 11.5,
                      color: _paint3d ? c.diamond : c.muted),
                ),
              ),
              TextButton(
                key: const Key('manual_3d_outer'),
                onPressed: () async {
                  final next = !_view3dOuter;
                  await _view3dKey.currentState?.setOuter(next);
                  if (mounted) setState(() => _view3dOuter = next);
                },
                child: Text(_view3dOuter ? '外层·显示' : '外层·隐藏',
                    style: const TextStyle(fontSize: 12)),
              ),
              TextButton(
                key: const Key('manual_3d_selftest'),
                onPressed: () async {
                  final r = await _view3dKey.currentState?.selfTest() ?? '视图未就绪';
                  if (mounted) setState(() => _pick3dNote = '自检：$r');
                },
                child: const Text('自检', style: TextStyle(fontSize: 12)),
              ),
            ],
          ),
          const SizedBox(height: 2),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilterChip(
                key: const Key('manual_3d_paint'),
                avatar: Icon(Icons.brush, size: 14, color: c.grass),
                label: Text(
                  '3D 涂画',
                  style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                      color: c.grass),
                ),
                backgroundColor: c.grass.withValues(alpha: 0.12),
                side: BorderSide(color: c.grass.withValues(alpha: 0.45)),
                selected: _paint3d,
                selectedColor: c.diamond.withValues(alpha: 0.18),
                visualDensity: VisualDensity.compact,
                onSelected: (v) => _set3dPaint(v),
              ),
              Text(
                _paint3d
                    ? '当前工具：${_tool.label} · 笔刷 $_brushSize · 写满一笔可 Ctrl+Z 撤销'
                    : '开启后左键在模型上直接画（与 2D 画布逐格一致），右键拖动旋转',
                style: TextStyle(fontSize: 11, color: c.muted),
              ),
            ],
          ),
          const SizedBox(height: 6),
          DragTarget<_PartDragData>(
            onWillAcceptWithDetails: (d) => _layer == SkinEditLayer.skin,
            onMove: (d) => _hover3dDuringDrag(d.offset),
            onLeave: (_) {
              _view3dKey.currentState?.clearHover();
              if (mounted) setState(() => _drag3dHit = null);
            },
            onAcceptWithDetails: _dropOn3d,
            builder: (ctx, candidates, rejected) {
              return KeyedSubtree(
                key: _view3dBoxKey,
                child: IgnorePointer(
                  // 拖动经过时把 WebView 的指针通道关掉：它在收 pointermove，
                  // 不然一边拖部件模型一边跟着转，落点根本瞄不准。
                  ignoring: candidates.isNotEmpty,
                  child: Listener(
                    // 独占滚轮（与 2D 画布同一套路）：webview 插件把滚轮直接
                    // 转发给页面（不经 resolver），外层 Scrollable 又会经
                    // resolver 抢同一事件 → 鼠标停在 3D 上滚动时模型缩了、
                    // 整页也跟着滚走。这里空注册抢在 Scrollable 之前
                    // （resolver 只有第一个注册者生效），页面不再动；
                    // WebView 的缩放走插件的直接转发，不受影响。
                    onPointerSignal: (e) {
                      if (e is PointerScrollEvent) {
                        GestureBinding.instance.pointerSignalResolver
                            .register(e, (_) {});
                      }
                    },
                    child: SkinPaint3dView(
                    key: _view3dKey,
                    skinPng: _previewPng,
                    capePng: _capePreviewPng,
                    slim: _model == SkinModel.slim,
                    height: 340,
                    brushSize: _brushSize,
                    onPaint: _on3dPaint,
                    onUnavailable: (reason) {
                      if (mounted) {
                        setState(() {
                          _pick3dNote = '3D 落点不可用：$reason';
                          // WebView2 不可用：退掉涂画模式，2D 画布照常可用。
                          _paint3d = false;
                          _paint3dHit = null;
                        });
                      }
                    },
                  ),
                  ),
                ),
              );
            },
          ),
          const SizedBox(height: 6),
          Text(
            noteText,
            key: const Key('manual_3d_note'),
            style: TextStyle(
                fontSize: 11, color: _paint3d ? c.diamond : c.muted),
          ),
        ],
      ),
    );
  }

  Widget _chipToggle({
    required Key key,
    required String label,
    required bool on,
    required VoidCallback onTap,
  }) =>
      InkWell(
        key: key,
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          decoration: BoxDecoration(
            color: on ? const Color(0x2A4AA8FF) : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
            border: Border.all(
                color: on ? const Color(0x8C4AA8FF) : const Color(0x33FFFFFF)),
          ),
          child: Text(label,
              style: TextStyle(
                  fontSize: 11.5,
                  color: on ? const Color(0xFFB9DCFF) : const Color(0xFF9AA0AD))),
        ),
      );

  Widget _manualLayerChip(McColors c, SkinEditLayer layer) {
    final on = _layer == layer;
    final disabled = layer == SkinEditLayer.cape && !_hasCape;
    return InkWell(
      key: Key('manual_layer_${layer.name}'),
      onTap: disabled ? null : () => _switchLayer(layer),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10),
        decoration: BoxDecoration(
          color: on
              ? c.diamond.withValues(alpha: 0.18)
              : disabled
                  ? c.card2.withValues(alpha: 0.5)
                  : c.card,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: on ? c.diamond : c.line),
        ),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(layer == SkinEditLayer.skin
                ? Icons.person_outline
                : Icons.flag_outlined,
                size: 15,
                color: on ? c.diamond : c.muted),
            const SizedBox(width: 6),
            Text(
              disabled ? '无披风' : layer.label,
              style: TextStyle(fontSize: 12, color: on ? c.diamond : c.muted),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildToolbar(McColors c) => Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── 第一行：工具 ──
          Wrap(
            spacing: 6,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final t in PaintTool.values)
                _toolChip(c, t),
            ],
          ),
          const SizedBox(height: 10),
          // ── 第二行：颜色 + 调色板 ──
          Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              InkWell(
                key: const Key('manual_color'),
                onTap: () async {
                  final picked = await ColorPickerDialog.show(
                    context,
                    initialColor: _brush,
                    title: '笔刷颜色',
                  );
                  if (picked != null) {
                    setState(() {
                      _brush = picked;
                      _rememberColor(picked);
                      if (_tool == PaintTool.picker ||
                          _tool == PaintTool.eraser) {
                        _tool = PaintTool.brush;
                      }
                    });
                  }
                },
                borderRadius: BorderRadius.circular(8),
                child: Container(
                  width: 44,
                  height: 44,
                  decoration: BoxDecoration(
                    color: _brush,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: c.line),
                  ),
                ),
              ),
              // 第二颜色（背景色）：X 键与主色互换。
              Tooltip(
                message: '第二颜色（按 X 与主色互换）',
                child: InkWell(
                  key: const Key('manual_color2'),
                  onTap: () async {
                    final picked = await ColorPickerDialog.show(
                      context,
                      initialColor: _brush2,
                      title: '第二颜色（X 互换）',
                    );
                    if (picked != null) setState(() => _brush2 = picked);
                  },
                  borderRadius: BorderRadius.circular(8),
                  child: Container(
                    width: 30,
                    height: 44,
                    decoration: BoxDecoration(
                      color: _brush2,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: c.line),
                    ),
                  ),
                ),
              ),
              IconButton(
                key: const Key('manual_swap_colors'),
                tooltip: '交换主色/第二色（X）',
                onPressed: _swapBrushColors,
                icon: const Icon(Icons.swap_vert, size: 18),
                visualDensity: VisualDensity.compact,
              ),
              // 最近用色：手绘时反复在两三个颜色之间切换，比每次开调色盘快得多。
              if (_recentColors.isNotEmpty)
                Wrap(
                  spacing: 4,
                  runSpacing: 4,
                  children: [
                    for (final col in _recentColors)
                      InkWell(
                        key: Key('manual_swatch_${col.toARGB32()}'),
                        onTap: () => setState(() {
                          _brush = col;
                          if (_tool == PaintTool.picker ||
                              _tool == PaintTool.eraser) {
                            _tool = PaintTool.brush;
                          }
                        }),
                        borderRadius: BorderRadius.circular(5),
                        child: Container(
                          width: 26,
                          height: 26,
                          decoration: BoxDecoration(
                            color: col,
                            borderRadius: BorderRadius.circular(5),
                            border: Border.all(
                              color: col.toARGB32() == _brush.toARGB32()
                                  ? c.diamond
                                  : c.line,
                              width: col.toARGB32() == _brush.toARGB32()
                                  ? 2
                                  : 1,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
            ],
          ),
          const SizedBox(height: 10),
          // ── 第三行：笔刷尺寸 / 明暗方向 / 开关 / 撤销重做 ──
          Wrap(
            spacing: 12,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              // 笔刷尺寸只在连续笔与形状工具上有效
              if (_tool != PaintTool.picker &&
                  _tool != PaintTool.fill &&
                  _tool != PaintTool.gradient &&
                  !_tool.isSelection)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('笔刷', style: TextStyle(fontSize: 12, color: c.muted)),
                    const SizedBox(width: 6),
                    for (final s in [1, 2, 3, 4])
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: ChoiceChip(
                          key: Key('manual_size_$s'),
                          label: Text('$s', style: const TextStyle(fontSize: 12)),
                          selected: _brushSize == s,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) => setState(() => _brushSize = s),
                        ),
                      ),
                  ],
                ),
              // 四期：形状 / 不透明度 / 抖动收在可展开面板里，默认不占工具栏高度
              // （手绘页是纵向滚动的，工具栏多一行会把下方部件货架顶出首屏）。
              if (_tool == PaintTool.brush ||
                  _tool == PaintTool.eraser ||
                  _tool == PaintTool.shade)
                FilterChip(
                  key: const Key('manual_brush_adv_toggle'),
                  avatar: const Icon(Icons.tune, size: 14),
                  label: const Text('笔刷高级', style: TextStyle(fontSize: 11.5)),
                  selected: _brushAdvOpen,
                  visualDensity: VisualDensity.compact,
                  onSelected: (v) => setState(() => _brushAdvOpen = v),
                ),
              if (_tool == PaintTool.gradient) ...[
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('渐变', style: TextStyle(fontSize: 12, color: c.muted)),
                    const SizedBox(width: 4),
                    ChoiceChip(
                      key: const Key('manual_gradient_linear'),
                      label:
                          const Text('线性', style: TextStyle(fontSize: 11.5)),
                      selected: !_gradientRadial,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) =>
                          setState(() => _gradientRadial = false),
                    ),
                    const SizedBox(width: 4),
                    ChoiceChip(
                      key: const Key('manual_gradient_radial'),
                      label:
                          const Text('径向', style: TextStyle(fontSize: 11.5)),
                      selected: _gradientRadial,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) =>
                          setState(() => _gradientRadial = true),
                    ),
                  ],
                ),
                FilterChip(
                  key: const Key('manual_gradient_palette'),
                  label: const Text('限定主色板', style: TextStyle(fontSize: 11.5)),
                  selected: _gradientPalette,
                  visualDensity: VisualDensity.compact,
                  onSelected: (v) => setState(() => _gradientPalette = v),
                ),
                Text('主色 → 第二色 · 点画布应用（有选区只填选区，否则填当前 UV 面）',
                    style: TextStyle(fontSize: 11, color: c.muted)),
              ],
              if (_tool == PaintTool.shade)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('方向', style: TextStyle(fontSize: 12, color: c.muted)),
                    const SizedBox(width: 6),
                    for (final d in ShadeDirection.values)
                      Padding(
                        padding: const EdgeInsets.only(right: 4),
                        child: ChoiceChip(
                          key: Key('manual_shade_${d.name}'),
                          avatar: Icon(
                            d == ShadeDirection.darken
                                ? Icons.dark_mode
                                : Icons.light_mode,
                            size: 14,
                          ),
                          label: Text(
                            d == ShadeDirection.darken ? '加深' : '提亮',
                            style: const TextStyle(fontSize: 12),
                          ),
                          selected: _shadeDir == d,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) => setState(() => _shadeDir = d),
                        ),
                      ),
                  ],
                ),
              if (_tool == PaintTool.fill) ...[
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('容差', style: TextStyle(fontSize: 12, color: c.muted)),
                    SizedBox(
                      width: 110,
                      child: Slider(
                        key: const Key('manual_fill_tolerance'),
                        value: _fillTolerance.clamp(0, 48),
                        min: 0,
                        max: 48,
                        onChanged: (v) =>
                            setState(() => _fillTolerance = v.roundToDouble()),
                      ),
                    ),
                    Text('${_fillTolerance.round()}',
                        style: TextStyle(fontSize: 11, color: c.text)),
                  ],
                ),
                FilterChip(
                  key: const Key('manual_fill_limit_face'),
                  label: const Text('只填当前 UV 面', style: TextStyle(fontSize: 11.5)),
                  selected: _fillLimitFace,
                  visualDensity: VisualDensity.compact,
                  onSelected: (v) => setState(() => _fillLimitFace = v),
                ),
              ],
              if (_skinPalette.isNotEmpty)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text('主色', style: TextStyle(fontSize: 11.5, color: c.muted)),
                    const SizedBox(width: 4),
                    for (final d in _skinPalette.take(8))
                      Padding(
                        padding: const EdgeInsets.only(right: 3),
                        child: Tooltip(
                          message:
                              '#${(d.color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()} · ${d.count} 格',
                          child: InkWell(
                            key: Key('manual_skin_color_${d.color.toARGB32()}'),
                            onTap: () => _selectBrushColor(d.color),
                            borderRadius: BorderRadius.circular(4),
                            child: Container(
                              width: 20,
                              height: 20,
                              decoration: BoxDecoration(
                                color: d.color,
                                borderRadius: BorderRadius.circular(4),
                                border: Border.all(
                                  color: d.color.toARGB32() == _brush.toARGB32()
                                      ? c.diamond
                                      : c.line,
                                  width: d.color.toARGB32() == _brush.toARGB32()
                                      ? 2
                                      : 1,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              OutlinedButton.icon(
                key: const Key('manual_tone_ramp'),
                onPressed: () => setState(() =>
                    _toneRamp = toneRampColors(_brush, steps: 5)),
                icon: const Icon(Icons.gradient, size: 15),
                label: const Text('自动色阶', style: TextStyle(fontSize: 11.5)),
                style: OutlinedButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
              ),
              for (var i = 0; i < _toneRamp.length; i++)
                InkWell(
                  key: Key('manual_ramp_$i'),
                  onTap: () => _selectBrushColor(_toneRamp[i]),
                  borderRadius: BorderRadius.circular(4),
                  child: Container(
                    width: 20,
                    height: 20,
                    decoration: BoxDecoration(
                      color: _toneRamp[i],
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(color: c.line),
                    ),
                  ),
                ),
              FilterChip(
                key: const Key('manual_recolor_toggle'),
                avatar: const Icon(Icons.palette_outlined, size: 14),
                label: const Text('按色系替换', style: TextStyle(fontSize: 11.5)),
                selected: _recolorPanelOpen,
                visualDensity: VisualDensity.compact,
                onSelected: (v) {
                  setState(() {
                    _recolorPanelOpen = v;
                    if (v) _recolorSrc = _brush;
                    _recomputeRecolorMask();
                  });
                },
              ),
              // 二期②：一键把「当前色系」整图换成第二色（可撤销）。
              Tooltip(
                message: '整图换色系：把与主色同色系的像素（含阴影/高光）换成第二色，保留明暗层次；容差沿用「按色系替换」面板',
                child: OutlinedButton.icon(
                  key: const Key('manual_quick_recolor'),
                  onPressed: _quickRecolorFamily,
                  icon: const Icon(Icons.swap_horiz, size: 15),
                  label: const Text('整图换色系', style: TextStyle(fontSize: 11.5)),
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                ),
              ),
              // 镜像开关
              FilterChip(
                key: const Key('manual_mirror'),
                avatar: const Icon(Icons.flip, size: 14),
                label: const Text('左右镜像', style: TextStyle(fontSize: 12)),
                selected: _mirror,
                visualDensity: VisualDensity.compact,
                onSelected: (v) => setState(() => _mirror = v),
              ),
              // 撤销 / 重做（AppBar 里也有；这里放在工具栏方便就近点）
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    key: const Key('manual_undo_bar'),
                    onPressed: _undo.isEmpty ? null : _undoStep,
                    icon: const Icon(Icons.undo, size: 18),
                    tooltip: '撤销（Ctrl+Z）',
                    visualDensity: VisualDensity.compact,
                  ),
                  IconButton(
                    key: const Key('manual_redo_bar'),
                    onPressed: _redo.isEmpty ? null : _redoStep,
                    icon: const Icon(Icons.redo, size: 18),
                    tooltip: '重做（Ctrl+Y）',
                    visualDensity: VisualDensity.compact,
                  ),
                ],
              ),
            ],
          ),
        ],
      );

  /// 四期：笔刷增强（形状 / 不透明度 / 抖动）的可展开面板。
  Widget _buildBrushAdvPanel(McColors c) {
    return Container(
      key: const Key('manual_brush_adv_panel'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.line),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (_tool == PaintTool.brush || _tool == PaintTool.eraser)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('形状', style: TextStyle(fontSize: 12, color: c.muted)),
                const SizedBox(width: 4),
                for (final s in BrushShape.values)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: ChoiceChip(
                      key: Key('manual_shape_${s.name}'),
                      label:
                          Text(s.label, style: const TextStyle(fontSize: 11.5)),
                      selected: _brushShape == s,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => setState(() => _brushShape = s),
                    ),
                  ),
              ],
            ),
          if (_tool == PaintTool.brush)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('不透明度',
                    style: TextStyle(fontSize: 12, color: c.muted)),
                SizedBox(
                  width: 110,
                  child: Slider(
                    key: const Key('manual_brush_opacity'),
                    value: _brushOpacity.clamp(0.1, 1.0),
                    min: 0.1,
                    max: 1.0,
                    divisions: 9,
                    onChanged: (v) => setState(() => _brushOpacity = v),
                  ),
                ),
                Text('${(_brushOpacity * 100).round()}%',
                    style: TextStyle(fontSize: 11, color: c.text)),
              ],
            ),
          if (_tool == PaintTool.brush || _tool == PaintTool.shade) ...[
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('抖动', style: TextStyle(fontSize: 12, color: c.muted)),
                const SizedBox(width: 4),
                for (final d in DitherMode.values)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: ChoiceChip(
                      key: Key('manual_dither_${d.name}'),
                      label:
                          Text(d.label, style: const TextStyle(fontSize: 11.5)),
                      selected: _dither == d,
                      visualDensity: VisualDensity.compact,
                      onSelected: (_) => setState(() => _dither = d),
                    ),
                  ),
              ],
            ),
            if (_dither != DitherMode.none)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('抖动密度',
                      style: TextStyle(fontSize: 12, color: c.muted)),
                  SizedBox(
                    width: 100,
                    child: Slider(
                      key: const Key('manual_dither_density'),
                      value: _ditherDensity.clamp(0.05, 0.95),
                      min: 0.05,
                      max: 0.95,
                      onChanged: (v) => setState(() => _ditherDensity = v),
                    ),
                  ),
                  Text('${(_ditherDensity * 100).round()}%',
                      style: TextStyle(fontSize: 11, color: c.text)),
                ],
              ),
          ],
          Text('形状作用于画笔/橡皮；不透明度按 source-over 混合，整条笔触只混一次；抖动用两色错位过渡，可配合明暗工具',
              style: TextStyle(fontSize: 11, color: c.muted)),
        ],
      ),
    );
  }

  /// 一个工具按钮。
  Widget _toolChip(McColors c, PaintTool t) {
    final on = _tool == t;
    return InkWell(
      key: Key('manual_tool_${t.name}'),
      onTap: () => _selectTool(t),
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
        decoration: BoxDecoration(
          color: on ? c.diamond.withValues(alpha: 0.18) : c.card,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: on ? c.diamond : c.line),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(t.icon, size: 15, color: on ? c.diamond : c.muted),
            const SizedBox(width: 5),
            Text(
              t.label,
              style: TextStyle(
                fontSize: 12,
                color: on ? c.diamond : c.text,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildCanvas(McColors c, double side) {
    // 聚焦某个部位时把该区域放大到整块画布尺寸，便于逐格画。
    final region = _focus;
    final viewW = region?.w ?? 64;
    final viewH = region?.h ?? _layer.bufferRows;

    // 视图边长按区域长宽比计算，保证格子是正方形。
    final cell = side / (viewW > viewH ? viewW : viewH);
    final canvasW = cell * viewW;
    final canvasH = cell * viewH;
    // 画布显示合成结果：隐藏的层不参与，改透明度/切层立刻可见。
    final shownPixels = _displayPixels;

  Offset clampPan(Offset p, double z) {
    // 缩小态（z<=1）内容小于画布、居中显示，没有可平移余量；
    // 且 z<1 时 maxD 为负，clamp(min>max) 会抛 RangeError，直接归零。
    if (z <= 1.0) return Offset.zero;
    final maxDx = (canvasW * z - canvasW) / 2;
    final maxDy = (canvasH * z - canvasH) / 2;
      return Offset(
        p.dx.clamp(-maxDx, maxDx).toDouble(),
        p.dy.clamp(-maxDy, maxDy).toDouble(),
      );
    }

    final canvas = Container(
      key: _canvasKey,
      decoration: BoxDecoration(
        border: Border.all(color: c.line),
        borderRadius: BorderRadius.circular(4),
      ),
      width: canvasW,
      height: canvasH,
      clipBehavior: Clip.hardEdge,
      child: Listener(
        onPointerSignal: (e) {
          if (e is! PointerScrollEvent) return;
          // 独占滚轮：注册到 pointerSignalResolver（同一事件全局只有一个
          // 回调生效，见 wheel_scroll.dart 同款机制）。画布比外层页面更深、
          // 先注册者赢——鼠标停在画布上滚动时页面不再跟着滚走，画布位置
          // 保持不动。缩放到边界也照常吃掉事件，不让页面「接盘」。
          GestureBinding.instance.pointerSignalResolver.register(e, (event) {
            final scroll = event as PointerScrollEvent;
            final oldZoom = _zoom;
            final factor = scroll.scrollDelta.dy > 0 ? 0.88 : 1.14;
            final next =
                (oldZoom * factor).clamp(_minZoom, _maxZoom).toDouble();
            if (next == oldZoom) return;
            setState(() {
              _zoom = next;
              _pan = next <= 1.001 ? Offset.zero : clampPan(_pan, next);
            });
          });
        },
        child: MouseRegion(
          onHover: (e) {
            final p = _toGrid(e.localPosition, cell, region, viewW);
            if (p != _hoverCell) {
              setState(() => _hoverCell = p);
            }
          },
          onExit: (_) {
            if (_hoverCell != null) setState(() => _hoverCell = null);
          },
          child: GestureDetector(
            key: const Key('manual_canvas'),
            // 所有手势统一走 _toGrid：把画布局部坐标换成全图 64×64 坐标。
            onPanStart: (d) {
              if (_spaceDown) {
                setState(() {
                  _panning = true;
                  _panStartLocal = d.localPosition;
                  _panStartOffset = _pan;
                });
                return;
              }
              final p = _toGrid(d.localPosition, cell, region, viewW);
              if (p != null) _strokeBegin(p);
            },
            onPanUpdate: (d) {
              if (_panning) {
                final delta = d.localPosition - _panStartLocal;
                setState(() {
                  _pan = clampPan(_panStartOffset + delta, _zoom);
                });
                return;
              }
              final p = _toGrid(d.localPosition, cell, region, viewW);
              if (p != null) _strokeContinue(p);
            },
            onPanEnd: (_) {
              if (_panning) {
                setState(() => _panning = false);
                return;
              }
              _strokeEnd();
            },
            onPanCancel: () {
              if (_panning) {
                setState(() => _panning = false);
                return;
              }
              _strokeEnd();
            },
            onLongPressStart: (d) {
              // 长按取色：手绘时最常用的动作——「把这块的颜色拿来接着画」。
              if (_showOriginal) return;
              final p = _toGrid(d.localPosition, cell, region, viewW);
              if (p == null) return;
              HapticFeedback.mediumImpact();
              _pickColor(p.$1, p.$2);
            },
            child: CustomPaint(
              painter: _SkinCanvasPainter(
                pixels: shownPixels,
                region: region,
                bufferHeight: _layer.bufferRows,
                gridLine: c.line.withValues(alpha: 0.35),
                focusRing: c.diamond,
                zoom: _zoom,
                pan: _pan,
                // 形状工具的实时预览：只画在预览层，抬手才写进像素。
                shapeStart: _shapeStart,
                shapeEnd: _shapeEnd,
                shapeTool: _tool,
                shapeColor: _brush,
                mirrorAxisX: _mirror
                    ? (region?.x ?? 0) + ((region?.w ?? 64) / 2)
                    : null,
                selectionMask: _showOriginal ? null : _selectionMask,
                previewMask: _showOriginal
                    ? null
                    : (_recolorMask ?? (_tool.isSelection ? null : null)),
                previewColor: _recolorDst,
                selStart: _selStart,
                selEnd: _selEnd,
                lassoPoints: _lassoPoints,
                hoverCell: _hoverCell,
                layerView: _layerView,
                showSeams: _showSeams,
                showOuterOnlySkin: _layer == SkinEditLayer.skin,
                ghostCell: _ghostCell,
                ghostData: _ghostData,
                ghostColor: _brush,
                traceImage: _traceImage,
                traceOpacity: _traceOpacity,
                traceFlip: _traceFlip,
                traceDest: _traceGeometry(canvasW, canvasH)?.dest,
                traceClip: _traceGeometry(canvasW, canvasH)?.clip,
              ),
            ),
          ),
        ),
      ),
    );

    // 重置缩放按钮浮在画布右上角（用户要求从下方信息行移过来）：
    // 缩放态常驻可见，随改随点，不用眼睛离开画布去找。
    final canvasWithZoomReset = Stack(
      alignment: Alignment.center,
      children: [
        canvas,
        if (_zoom != 1.0)
          Positioned(
            top: 6,
            right: 6,
            child: Tooltip(
              message: '恢复 1:1 视图（滚轮缩放 0.25–6.0×）',
              child: InkWell(
                key: const Key('manual_zoom_reset'),
                onTap: _resetZoom,
                borderRadius: BorderRadius.circular(6),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                  decoration: BoxDecoration(
                    color: c.card.withValues(alpha: 0.85),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: c.line2.withValues(alpha: 0.7)),
                  ),
                  child: Text(
                    '重置缩放 ${_zoom.toStringAsFixed(1)}×',
                    style: TextStyle(fontSize: 10.5, color: c.muted),
                  ),
                ),
              ),
            ),
          ),
      ],
    );

    // 拖放部件到画布：长按货架部件拖进来，松手即按落点贴入。
    return DragTarget<_PartDragData>(
      onWillAcceptWithDetails: (d) => _layer == SkinEditLayer.skin,
      onMove: (d) {
        final box = _canvasKey.currentContext?.findRenderObject();
        if (box is! RenderBox) return;
        final p = _toGrid(
            box.globalToLocal(d.offset), cell, region, viewW);
        if (p != null) {
          setState(() {
            _ghostCell = p;
            _ghostData = d.data;
          });
        }
      },
      onLeave: (_) {
        if (_ghostCell != null) {
          setState(() {
            _ghostCell = null;
            _ghostData = null;
          });
        }
      },
      onAcceptWithDetails: (d) {
        final box = _canvasKey.currentContext?.findRenderObject();
        setState(() {
          _ghostCell = null;
          _ghostData = null;
        });
        if (box is! RenderBox) return;
        final p = _toGrid(box.globalToLocal(d.offset), cell, region, viewW);
        if (p != null) _placeDropped(d.data, p);
      },
      builder: (ctx, candidates, rejected) {
        return MouseRegion(
          cursor: _spaceDown
              ? SystemMouseCursors.grab
              : (candidates.isNotEmpty
                  ? SystemMouseCursors.alias
                  : MouseCursor.defer),
          child: canvasWithZoomReset,
        );
      },
    );
  }

  /// 当前聚焦区恰好是**一个** UV 面时返回该面（外层聚焦是 3 面合并的宽矩形，
  /// 返回 null，由起笔落点决定源面）。
  UvFace? _faceForFocus() {
    final f = _focus;
    if (f == null) return null;
    return uvFaceByRect(UvRect(f.x, f.y, f.w, f.h), outer: f.outer);
  }

  /// 画布局部坐标 → 全图网格坐标。聚焦态加上区域偏移，缩放/平移按当前视图换算。
  ///
  /// 跨面续笔：聚焦单面（或起笔后）且工具是连续笔时，指针越出源面矩形不乱落
  /// 到图集里的邻居，而是按立方体几何折叠到相邻面（见 skin_uv_wrap.dart）。
  (int, int)? _toGrid(
    Offset local,
    double cell,
    PaintRegion? region,
    int viewW,
  ) {
    final ox = region?.x ?? 0;
    final oy = region?.y ?? 0;
    final vw = region?.w ?? 64;
    final vh = region?.h ?? _layer.bufferRows;
    final z = cell * _zoom;
    final originX = -(vw * cell * (_zoom - 1)) / 2 + _pan.dx;
    final originY = -(vh * cell * (_zoom - 1)) / 2 + _pan.dy;
    var gx = ((local.dx - originX) / z).floor() + ox;
    var gy = ((local.dy - originY) / z).floor() + oy;
    if (_crossFace && region != null && _tool.isContinuous) {
      final src = _strokeFace ?? _faceForFocus();
      if (src != null && !src.rect.contains(gx, gy)) {
        final wrapped = wrapAcrossFaces(src, gx, gy);
        if (wrapped != null) {
          gx = wrapped.gx;
          gy = wrapped.gy;
        }
      }
    }
    if (gx < 0 || gy < 0 || gx >= 64 || gy >= _layer.bufferRows) return null;
    return (gx, gy);
  }

  /// 起笔。
  ///
  /// 分多条路：连续笔立刻落格；形状工具只记起点预览；选区工具建立/移动选区。
  void _strokeBegin((int, int) p) {
    HapticFeedback.selectionClick();
    _strokeFace = null;
    _strokeBase = null;

    if (_showOriginal) {
      widget.onWarn?.call('当前显示原图（对比模式），关闭对比后再编辑。');
      return;
    }

    // Alt+左键：临时吸管取色，不改变当前工具。
    if (HardwareKeyboard.instance.isAltPressed) {
      _pickColor(p.$1, p.$2, keepTool: true);
      return;
    }

    // 五期：锁定 / 隐藏的图层不接收任何写入（取色、选区仍可用）。
    if (_tool != PaintTool.picker &&
        _tool != PaintTool.select &&
        _tool != PaintTool.lasso &&
        !_ensureEditable()) {
      return;
    }

    // 渐变填充：一次点击即落一次（选区优先，否则点击处所在 UV 面）。
    if (_tool == PaintTool.gradient) {
      setState(() {
        _pushUndo();
        final n = _applyGradientAt(p.$1, p.$2);
        _statusHint = n == 0 ? '渐变没有落到任何格子' : '已渐变填充 $n 格';
        _afterEdit(preview: false);
      });
      _refreshPreview(only: _layer);
      return;
    }

    // 跨面续笔：连续笔起笔时记下「源面」——聚焦区是单面就是它；外层宽矩形
    // 聚焦时按落点所在的面。
    if (_crossFace && _tool.isContinuous && _focus != null) {
      _strokeFace = _faceForFocus() ??
          uvFaceAt(p.$1, p.$2, outer: _focus!.outer);
    }

    // 选区工具：选框拖拽新建/移动；套索拖拽手绘多边形。
    if (_tool == PaintTool.select) {
      final mask = _selectionMask;
      if (mask != null && mask[p.$2 * 64 + p.$1] != 0) {
        // 点在选区内：拖动移动选区内容。
        _pushUndo();
        setState(() {
          _movingSelection = true;
          _moveStart = p;
          _moveBeforePixels = Uint8List.fromList(_pixels);
          _moveBeforeMask = Uint8List.fromList(mask);
          _selStart = null;
          _selEnd = null;
        });
        return;
      }
      setState(() {
        _selectionMask = null;
        _movingSelection = false;
        _selStart = p;
        _selEnd = p;
        _lassoPoints = [];
      });
      return;
    }
    if (_tool == PaintTool.lasso) {
      setState(() {
        _selectionMask = null;
        _selStart = p;
        _selEnd = p;
        _lassoPoints = [p];
      });
      return;
    }

    // 吸管不写像素，也就没有"撤销"可言——单独处理，不压栈。
    if (_tool == PaintTool.picker) {
      _pickColor(p.$1, p.$2);
      return;
    }

    setState(() {
      if (_tool.isShape) {
        _shapeStart = p;
        _shapeEnd = p;
        return;
      }
      _pushUndo();
      if (_tool == PaintTool.fill) {
        final bounds = _fillLimitFace
            ? (_faceRectAt(p.$1, p.$2) ?? _viewBounds)
            : _viewBounds;
        floodFill(_pixels, p.$1, p.$2, _brush,
            bounds: bounds, tolerance: _fillTolerance.round());
      } else {
        // 半透明画笔：起笔前先留一份快照，同一笔里重复经过同一格时以快照为底
        // 只混一次，不会越描越实。
        if (_tool == PaintTool.brush && _brushOpacity < 0.999) {
          _strokeBase = Uint8List.fromList(_pixels);
        }
        _stampCell(p.$1, p.$2);
      }
      _dragKey = p.$2 * 64 + p.$1;
    });
  }

  /// 拖动。
  void _strokeContinue((int, int) p) {
    if (_showOriginal) return;
    // 起笔时被锁/隐藏拦下（或中途被锁）：拖动也不能隔空写像素（静默，不刷提示）。
    if (!_activeLayerWritable &&
        _tool != PaintTool.select &&
        _tool != PaintTool.lasso) {
      return;
    }
    if (_tool == PaintTool.select) {
      if (_movingSelection) {
        final before = _moveBeforePixels;
        final beforeMask = _moveBeforeMask;
        final start = _moveStart;
        if (before == null || beforeMask == null || start == null) return;
        final dx = p.$1 - start.$1;
        final dy = p.$2 - start.$2;
        setState(() {
          _pixels.setAll(0, before);
          _selectionMask = moveSelection(_pixels, beforeMask, dx, dy);
        });
        return;
      }
      if (_selStart != null) {
        if (_selEnd == p) return;
        setState(() => _selEnd = p);
      }
      return;
    }
    if (_tool == PaintTool.lasso) {
      if (_lassoPoints.isNotEmpty && _lassoPoints.last == p) return;
      setState(() {
        _lassoPoints.add(p);
        _selEnd = p;
      });
      return;
    }
    if (_tool.isShape) {
      if (_shapeEnd == p) return;
      setState(() => _shapeEnd = p);
      return;
    }
    if (_tool == PaintTool.picker || _tool == PaintTool.fill) {
      // 取色/填充是一次性动作，拖着不该连续触发。
      return;
    }
    if (_tool == PaintTool.gradient) return;
    final key = p.$2 * 64 + p.$1;
    if (key == _dragKey) return;
    setState(() {
      _stampCell(p.$1, p.$2);
      _dragKey = key;
    });
  }

  /// 抬手：形状/选区到这里才真正完成。
  void _strokeEnd() {
    if (_showOriginal) return;
    if (_tool == PaintTool.select) {
      if (_movingSelection) {
        setState(() {
          _movingSelection = false;
          _moveBeforePixels = null;
          _moveBeforeMask = null;
          _moveStart = null;
        });
        _afterEdit();
        return;
      }
      final a = _selStart;
      final b = _selEnd;
      if (a != null && b != null) {
        final left = a.$1 < b.$1 ? a.$1 : b.$1;
        final top = a.$2 < b.$2 ? a.$2 : b.$2;
        final w = (a.$1 - b.$1).abs() + 1;
        final h = (a.$2 - b.$2).abs() + 1;
        setState(() {
          _selectionMask = selectionMaskFromRect(UvRect(left, top, w, h));
          _selStart = null;
          _selEnd = null;
        });
      }
      return;
    }
    if (_tool == PaintTool.lasso) {
      final pts = List<(int, int)>.of(_lassoPoints);
      setState(() {
        if (pts.length >= 3) {
          _selectionMask = selectionMaskFromPolygon(pts);
        }
        _selStart = null;
        _selEnd = null;
        _lassoPoints = [];
      });
      return;
    }
    final start = _shapeStart;
    final end = _shapeEnd;
    var edited = false;
    if (_tool.isShape && start != null && end != null) {
      setState(() {
        _pushUndo();
        _commitShape(start.$1, start.$2, end.$1, end.$2);
        _shapeStart = null;
        _shapeEnd = null;
      });
      edited = true;
    } else if (_dragKey != null) {
      edited = true;
    }
    _dragKey = null;
    _strokeBase = null;
    _strokeFace = null;
    if (edited) {
      // 抬笔后：更新主色/换色掩码、安排防抖预览与草稿保存。
      setState(() => _afterEdit());
    }
  }

  Widget _miniColor({
    required McColors c,
    required Key key,
    required Color color,
    required String label,
    required Future<void> Function() onPick,
  }) {
    return InkWell(
      key: key,
      onTap: onPick,
      borderRadius: BorderRadius.circular(6),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 26,
            height: 26,
            decoration: BoxDecoration(
              color: color,
              borderRadius: BorderRadius.circular(5),
              border: Border.all(color: c.line),
            ),
          ),
          const SizedBox(width: 5),
          Text(label, style: TextStyle(fontSize: 11.5, color: c.muted)),
        ],
      ),
    );
  }

  Widget _buildRecolorPanel(McColors c) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.palette_outlined, size: 15, color: c.grass),
              const SizedBox(width: 6),
              Text('按色系替换（保留明暗层次）',
                  style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: c.text)),
              const Spacer(),
              TextButton(
                onPressed: () => setState(() {
                  _recolorPanelOpen = false;
                  _recomputeRecolorMask();
                }),
                child: const Text('收起', style: TextStyle(fontSize: 11.5)),
              ),
            ],
          ),
          Wrap(
            spacing: 12,
            runSpacing: 6,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              _miniColor(
                c: c,
                key: const Key('manual_recolor_src'),
                color: _recolorSrc,
                label: '源色',
                onPick: () async {
                  final picked = await ColorPickerDialog.show(context,
                      initialColor: _recolorSrc, title: '要替换的源色');
                  if (picked != null) {
                    setState(() {
                      _recolorSrc = picked;
                      _recomputeRecolorMask();
                    });
                  }
                },
              ),
              TextButton(
                key: const Key('manual_recolor_use_brush'),
                onPressed: () => setState(() {
                  _recolorSrc = _brush;
                  _recomputeRecolorMask();
                }),
                child: const Text('用画笔色作源色', style: TextStyle(fontSize: 11)),
              ),
              _miniColor(
                c: c,
                key: const Key('manual_recolor_dst'),
                color: _recolorDst,
                label: '目标色',
                onPick: () async {
                  final picked = await ColorPickerDialog.show(context,
                      initialColor: _recolorDst, title: '换成的新颜色');
                  if (picked != null) {
                    setState(() {
                      _recolorDst = picked;
                      _recomputeRecolorMask();
                    });
                  }
                },
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('色相容差', style: TextStyle(fontSize: 11.5, color: c.muted)),
                  SizedBox(
                    width: 120,
                    child: Slider(
                      key: const Key('manual_recolor_hue'),
                      value: _recolorHue.clamp(5, 60),
                      min: 5,
                      max: 60,
                      onChanged: (v) => setState(() {
                        _recolorHue = v;
                        _recomputeRecolorMask();
                      }),
                    ),
                  ),
                  Text(_recolorHue.round().toString(),
                      style: TextStyle(fontSize: 11, color: c.text)),
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text('饱和容差', style: TextStyle(fontSize: 11.5, color: c.muted)),
                  SizedBox(
                    width: 110,
                    child: Slider(
                      key: const Key('manual_recolor_sat'),
                      value: _recolorSat.clamp(0.05, 0.5),
                      min: 0.05,
                      max: 0.5,
                      onChanged: (v) => setState(() {
                        _recolorSat = v;
                        _recomputeRecolorMask();
                      }),
                    ),
                  ),
                ],
              ),
              FilterChip(
                key: const Key('manual_recolor_limit'),
                label: const Text('限当前视图', style: TextStyle(fontSize: 11.5)),
                selected: _recolorLimitFocus,
                visualDensity: VisualDensity.compact,
                onSelected: (v) => setState(() {
                  _recolorLimitFocus = v;
                  _recomputeRecolorMask();
                }),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text(
                  '预览：将替换 $_recolorCount 格（画布高亮处）',
                  key: const Key('manual_recolor_count'),
                  style: TextStyle(
                      fontSize: 11.5,
                      color: _recolorCount > 0 ? c.grass : c.muted),
                ),
              ),
              TextButton(
                key: const Key('manual_recolor_exact'),
                onPressed: _applyExactReplace,
                child: const Text('精确替换同色', style: TextStyle(fontSize: 11.5)),
              ),
              FilledButton(
                key: const Key('manual_recolor_apply'),
                onPressed: _applyRecolorPanel,
                style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact),
                child: const Text('应用替换', style: TextStyle(fontSize: 11.5)),
              ),
            ],
          ),
        ],
      ),
    );
  }

  PaintRegion? _regionForSelection() {
    final mask = _selectionMask;
    if (mask == null) return null;
    final b = selectionBounds(mask);
    if (b == null) return null;
    for (final r in kBaseRegions) {
      final rect = UvRect(r.x, r.y, r.w, r.h);
      if (rect.x <= b.x &&
          rect.y <= b.y &&
          rect.right >= b.right &&
          rect.bottom >= b.bottom) {
        return r;
      }
    }
    return null;
  }

  void _pasteClipboard() {
    final clip = _clipboard;
    if (clip == null || _showOriginal) return;
    if (!_ensureEditable()) return;
    _pushUndo();
    setState(() {
      final out = pasteSelection(_pixels, clip);
      if (countMask(out) > 0) _selectionMask = out;
      _statusHint = '已粘贴 ${countMask(out)} 格';
      _afterEdit(preview: false);
    });
    _refreshPreview(only: _layer);
  }

  void _copySelectionToOpposite() {
    final srcReg = _regionForSelection();
    final mask = _selectionMask;
    if (srcReg == null || mask == null) {
      setState(() => _statusHint = '先把选区完整放在一个部位面内（如右臂·前）再复制到对侧');
      return;
    }
    final oppName = _oppositeRegionName(srcReg.name);
    if (oppName == null) {
      setState(() => _statusHint = '「${srcReg.name}」没有对侧部位');
      return;
    }
    final tgtReg = _regionByName(oppName);
    if (tgtReg == null) return;
    _selectionAction(() {
      final out = copySelectionToRegion(
        _pixels,
        mask,
        source: UvRect(srcReg.x, srcReg.y, srcReg.w, srcReg.h),
        target: UvRect(tgtReg.x, tgtReg.y, tgtReg.w, tgtReg.h),
      );
      if (countMask(out) > 0) _selectionMask = out;
      _statusHint = '已镜像复制「${srcReg.name}」到「${tgtReg.name}」';
    });
  }

  Widget _selButton(McColors c, String key, String label, VoidCallback? onTap,
      {IconData? icon}) {
    return OutlinedButton.icon(
      key: Key(key),
      onPressed: onTap,
      icon: icon == null ? const SizedBox.shrink() : Icon(icon, size: 14),
      label: Text(label, style: const TextStyle(fontSize: 11)),
      style: OutlinedButton.styleFrom(
        visualDensity: VisualDensity.compact,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        minimumSize: const Size(0, 32),
      ),
    );
  }

  Widget _buildSelectionBar(McColors c) {
    final mask = _selectionMask;
    final n = mask == null ? 0 : countMask(mask);
    final enabled = mask != null && !_showOriginal;
    final canOpposite = _regionForSelection() != null &&
        _oppositeRegionName(_regionForSelection()!.name) != null;
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            n > 0
                ? '选区：$n 格 · 选框内拖动可移动；Esc 取消；Delete 清除像素'
                : '拖动创建选区：选框=矩形，套索=自由多边形',
            style: TextStyle(fontSize: 11.5, color: n > 0 ? c.grass : c.muted),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              _selButton(c, 'manual_sel_copy', '复制', enabled
                  ? () {
                      final clip = copySelection(_pixels, mask);
                      setState(() {
                        _clipboard = clip;
                        _statusHint = '已复制选区';
                      });
                    }
                  : null, icon: Icons.copy),
              _selButton(c, 'manual_sel_cut', '剪切', enabled
                  ? () => _selectionAction(() {
                        _clipboard = copySelection(_pixels, mask);
                        clearSelectionPixels(_pixels, mask);
                        _selectionMask = null;
                        _statusHint = '已剪切选区';
                      })
                  : null, icon: Icons.content_cut),
              _selButton(c, 'manual_sel_paste', '粘贴',
                  _clipboard != null && !_showOriginal ? _pasteClipboard : null,
                  icon: Icons.content_paste),
              _selButton(c, 'manual_sel_flip_h', '左右翻转', enabled
                  ? () => _selectionAction(() => flipSelection(_pixels, mask,
                      horizontal: true))
                  : null, icon: Icons.flip),
              _selButton(c, 'manual_sel_flip_v', '上下翻转', enabled
                  ? () => _selectionAction(() => flipSelection(_pixels, mask,
                      horizontal: false))
                  : null, icon: Icons.swap_vert),
              _selButton(c, 'manual_sel_mirror', '镜像复制', enabled
                  ? () => _selectionAction(() {
                        final out = mirrorSelectionCopy(
                            _pixels, mask, _viewBounds);
                        _selectionMask = out;
                      })
                  : null, icon: Icons.auto_fix_high),
              _selButton(c, 'manual_sel_opposite', '复制到对侧', canOpposite && !_showOriginal
                  ? _copySelectionToOpposite
                  : null, icon: Icons.compare_arrows),
              _selButton(c, 'manual_sel_fill', '填充选区', enabled
                  ? () => _selectionAction(
                      () => fillSelection(_pixels, mask, _brush))
                  : null, icon: Icons.format_color_fill),
              _selButton(c, 'manual_sel_delete', '清除像素', enabled
                  ? () => _selectionAction(
                      () => clearSelectionPixels(_pixels, mask))
                  : null, icon: Icons.backspace_outlined),
              _selButton(c, 'manual_sel_clear', '取消选区', mask != null
                  ? _clearSelection
                  : null, icon: Icons.close),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildViewControls(McColors c) {
    final opts = <(int, String, Key)>[
      (0, '全部', const Key('manual_view_all')),
      (1, '只看内层', const Key('manual_view_inner')),
      (2, '只看外层', const Key('manual_view_outer')),
    ];
    return Wrap(
      spacing: 6,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text('UV 视图', style: TextStyle(fontSize: 12, color: c.muted)),
        for (final (v, label, key) in opts)
          ChoiceChip(
            key: key,
            label: Text(label, style: const TextStyle(fontSize: 11)),
            selected: _layerView == v,
            visualDensity: VisualDensity.compact,
            onSelected: (_) => setState(() => _layerView = v),
          ),
        FilterChip(
          key: const Key('manual_show_seams'),
          label: const Text('UV 接缝', style: TextStyle(fontSize: 11)),
          selected: _showSeams,
          visualDensity: VisualDensity.compact,
          onSelected: (v) => setState(() => _showSeams = v),
        ),
        FilterChip(
          key: const Key('manual_cross_face'),
          label: const Text('跨面续笔', style: TextStyle(fontSize: 11)),
          tooltip: '聚焦单面时，笔拖出边缘自动续到同一立方体的相邻面（画笔/橡皮/明暗）',
          selected: _crossFace,
          visualDensity: VisualDensity.compact,
          onSelected: (v) => setState(() => _crossFace = v),
        ),
      ],
    );
  }

  /// 部件侧栏：类别切换 + 候选网格 + 落笔联想高亮。
  /// 候选按「当前部位是否适用 + 画笔色相接近」排序，匹配的加草绿边框。
  Widget _buildPartShelf(McColors c) {
    final pool = _partPool;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(Icons.auto_awesome_outlined, size: 16, color: c.grass),
            const SizedBox(width: 8),
            Text('部件联想 · 真实皮肤提取',
                style: TextStyle(
                    fontSize: 13, fontWeight: FontWeight.w600, color: c.text)),
            const Spacer(),
            if (_statusHint.isNotEmpty)
              Flexible(
                child: Text(_statusHint,
                    style: TextStyle(fontSize: 10, color: c.grass),
                    overflow: TextOverflow.ellipsis),
              ),
          ],
        ),
        const SizedBox(height: 8),
        // 形态切换：贴片（透明不覆盖）/ 整面（整块替换）/ 联动壳（六面配套）。
        WheelScrollView(
          axis: Axis.horizontal,
          extent: 30,
          child: Row(
            children: [
              for (final mode in _PartMode.values)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    key: Key('manual_part_mode_${mode.name}'),
                    label: Text(
                      switch (mode) {
                        _PartMode.patch => '贴片',
                        _PartMode.panel => '整面替换',
                        _PartMode.shell => '联动壳',
                      },
                      style: const TextStyle(fontSize: 11),
                    ),
                    selected: _partMode == mode,
                    onSelected: (_) => setState(() {
                      _partMode = mode;
                      _selectedPart = null;
                      _selectedKit = null;
                      _clearRegionPending = false;
                      if (mode == _PartMode.panel) {
                        _partCategory = SkinPartCategory.headFace;
                      } else if (mode == _PartMode.patch &&
                          _partCategory.isPanel) {
                        _partCategory = SkinPartCategory.eye;
                      }
                    }),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 6),
        // 类别行（贴片/整面共用类别 chip；壳用套装名）。
        // 改成 Wrap 自动折成两排：类别有 23 个，单行要横向滚动才能看全，
        // 两排一屏就能扫完，切类别不用先横向拖。chip 自带 right:6 间距。
        Wrap(
          spacing: 0,
          runSpacing: 4,
          children: _categoryItems,
        ),
        const SizedBox(height: 8),
        if (pool == null)
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 10),
                  child: Text(
                    _partPoolFailed
                        ? '部件池读取失败，绘制功能不受影响。'
                        : '部件池加载中…',
                    style: TextStyle(fontSize: 11, color: c.muted),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              // 按钮常驻：池子没加载完也能看到（此时为禁用态）。
              _buildApplyButton(c),
            ],
          )
        else ...[
          Text(
            '${_partMode == _PartMode.shell ? "联动壳：帽/外套/外袖/外裤各六面从同一套皮肤挖出，贴入时六面成套换色（可撤销）。" : (_partMode == _PartMode.panel ? "整面替换：用真实皮肤的整块面替换当前面（全不透明，整块覆盖，可撤销）。" : (_activeRegion == null ? "在画布上落笔后，会按部位和当前颜色把最合适的部件标为推荐。" : "当前落笔部位：${_regionCn(_activeRegion!)} · 绿色描边为推荐，点一下贴入（可撤销）。"))}'
            ' 最前面「无」= 取消选择、不贴部件。',
            style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.4),
          ),
          const SizedBox(height: 8),
          // 网格在左、确认按钮在右：把按钮放进右侧空白，和缩略图并排，
          // 不用再滚到网格下方才够得到。
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: _PartGrid(
            layoutKey: Object.hash(_partMode, _partCategory, _shellName),
            itemCount: (_partMode == _PartMode.shell
                    ? pool.shells(_shellName).length
                    : _orderedParts(pool).length) +
                1,
            itemBuilder: (ctx, i) {
              // 第 0 格固定为"无"：取消当前选择，不贴任何部件。
              if (i == 0) {
                return _noneSlot(
                  c: c,
                  selected: _clearRegionPending,
                  onTap: () => setState(() {
                    // 点「无」= 进入「清除当前部位部件贴图」待确认态，
                    // 再点确认按钮才真正清除。普通未选中不会误触清除。
                    _selectedPart = null;
                    _selectedKit = null;
                    _clearRegionPending = true;
                  }),
                );
              }
              final index = i - 1;
              final bool recommended;
              final bool selected;
              final Widget thumb;
              final String label;
              late final _PartDragData dragData;
              if (_partMode == _PartMode.shell) {
                final kit = pool.shells(_shellName)[index];
                selected = _selectedKit?.id == kit.id;
                recommended = false;
                label = kit.id.split('_').last;
                dragData = _PartDragData(
                    kit: kit, shellName: _shellName, key: 'kit_${kit.id}');
                thumb = kit.faces.isEmpty
                    ? const SizedBox()
                    : CustomPaint(
                        // 无 child 时尺寸取 constraints.constrain(preferredSize)，
                        // Expanded 给的宽度是宽松约束会塌成 0，缩略图就空白了。
                        size: Size.infinite,
                        painter: _KitThumbPainter(
                          face: kit.faces.first,
                          pixels: kit.faces.first.pixels,
                          color: _brush.toARGB32(),
                        ),
                      );
              } else {
                final p = _orderedParts(pool)[index];
                recommended = _isRecommended(p);
                selected = _selectedPart?.id == p.id;
                label = recommended ? '推荐' : p.id.split('_').last;
                dragData = _PartDragData(part: p, key: p.id);
                thumb = CustomPaint(
                  size: Size.infinite,
                  painter: _PartThumbPainter(
                    part: p,
                    color: _brush.toARGB32(),
                    mirror: _partMirror,
                  ),
                );
              }
              Widget buildTile() => GestureDetector(
                    key: Key('manual_part_slot_$index'),
                    // deferToChild 只有点到文字/图标才算命中，格子空白处点不动；
                    // opaque 让整格 68×72 都是可点区域。
                    behavior: HitTestBehavior.opaque,
                    onTap: () => setState(() {
                      if (_partMode == _PartMode.shell) {
                        _selectedKit = pool.shells(_shellName)[index];
                      } else {
                        _selectedPart = _orderedParts(pool)[index];
                      }
                      _clearRegionPending = false;
                    }),
                    child: Container(
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                        color: selected
                            ? c.diamond.withValues(alpha: 0.18)
                            : c.card2,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: selected
                              ? c.diamond
                              : (recommended ? c.grass : c.line2),
                          width: selected || recommended ? 2 : 1,
                        ),
                      ),
                      child: Column(
                        children: [
                          Expanded(child: thumb),
                          Text(
                            label,
                            style: TextStyle(
                                fontSize: 9,
                                color: recommended ? c.grass : c.muted),
                          ),
                        ],
                      ),
                    ),
                  );
              // 长按拖到画布上可按落点贴入；普通点选仍走 onTap。
              return LongPressDraggable<_PartDragData>(
                data: dragData,
                delay: const Duration(milliseconds: 280),
                feedback: Material(
                  color: Colors.transparent,
                  child: Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
                    decoration: BoxDecoration(
                      color: c.card,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(color: c.diamond),
                    ),
                    child: Text('拖到画布放置 · $label',
                        style: TextStyle(fontSize: 11, color: c.text)),
                  ),
                ),
                childWhenDragging: Opacity(opacity: 0.35, child: buildTile()),
                child: buildTile(),
              );
            },
                ), // _PartGrid
              ), // Expanded
              const SizedBox(width: 12),
              _buildApplyButton(c),
            ],
          ),
        ],
      ],
    );
  }

  /// 部件区确认按钮：贴入部件 / 点「无」后清除当前部位部件贴图。
  /// 按文案自适应、收紧到内容宽度，不横贯整行。
  Widget _buildApplyButton(McColors c) => FilledButton.icon(
        key: const Key('manual_part_apply'),
        onPressed: _canApplyPart && !_busyForPart ? _onApplyTap : null,
        icon: Icon(
          _clearRegionPending
              ? Icons.cleaning_services_outlined
              : Icons.add_photo_alternate_outlined,
          size: 16,
        ),
        label: Text(_applyLabel),
        style: FilledButton.styleFrom(
            minimumSize: const Size(160, 34),
            padding: const EdgeInsets.symmetric(horizontal: 16)),
      );

  /// 货架第 0 格"无"：点它取消当前部件/联动壳选择，表示不贴任何部件。
  Widget _noneSlot({
    required McColors c,
    required bool selected,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      key: const Key('manual_part_slot_none'),
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: selected ? c.diamond.withValues(alpha: 0.18) : c.card2,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(
            color: selected ? c.diamond : c.line2,
            width: selected ? 2 : 1,
          ),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.block_outlined,
                size: 20, color: selected ? c.diamond : c.muted),
            const SizedBox(height: 2),
            Text('无',
                style: TextStyle(
                    fontSize: 10,
                    color: selected ? c.diamond : c.muted)),
          ],
        ),
      ),
    );
  }

  /// 侧栏忙标识：部件贴入走 _refreshPreview，复用 _saving 避免并发。
  bool get _busyForPart => _saving;

  bool get _partHasSelection => switch (_partMode) {
        _PartMode.shell => _selectedKit != null,
        _ => _selectedPart != null,
      };

  /// 确认按钮可点：选中了部件，或点了「无」进入清除待确认态。
  bool get _canApplyPart => _clearRegionPending || _partHasSelection;

  /// 确认按钮的实际动作：清除态走按部位清除，否则正常贴入。
  Future<void> _onApplyTap() =>
      _clearRegionPending ? _clearRegionParts() : _applyPart();

  String get _applyLabel {
    if (_clearRegionPending) {
      return '清除「${_regionCn(_activeRegion ?? 'arms')}」部件贴图';
    }
    if (_partMode == _PartMode.shell) {
      return _selectedKit == null
          ? '先选一套联动壳'
          : '换「${_shellLabel(_selectedKit!.name)}」整套六面并着色';
    }
    if (_selectedPart == null) return '先点一个部件';
    final verb = _selectedPart!.category.isPanel ? '替换整面' : '贴入';
    return '$verb「${_selectedPart!.category.label}」并换成当前色';
  }

  /// 贴片模式只看非整面类别；整面模式只看整面类别。
  List<SkinPartCategory> get _visibleCategories => SkinPartCategory.values
      .where((c) => _partMode == _PartMode.panel ? c.isPanel : !c.isPanel)
      .toList(growable: false);

  /// 类别行 chip（壳名或部件类别 + 末尾镜像开关），供横向滚动容器按 index 取。
  List<Widget> get _categoryItems => [
        if (_partMode == _PartMode.shell)
          for (final name in _shellNames)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                key: Key('manual_part_cat_$name'),
                label:
                    Text(_shellLabel(name), style: const TextStyle(fontSize: 11)),
                selected: _shellName == name,
                onSelected: (_) => setState(() {
                  _shellName = name;
                  _selectedKit = null;
                  _clearRegionPending = false;
                }),
              ),
            )
        else
          for (final cat in _visibleCategories)
            Padding(
              padding: const EdgeInsets.only(right: 6),
              child: ChoiceChip(
                key: Key('manual_part_cat_${cat.wire}'),
                label: Text(cat.label, style: const TextStyle(fontSize: 11)),
                selected: _partCategory == cat,
                onSelected: (_) => setState(() {
                  _partCategory = cat;
                  _selectedPart = null;
                  _clearRegionPending = false;
                }),
              ),
            ),
        FilterChip(
          key: const Key('manual_part_mirror'),
          label: const Text('镜像', style: TextStyle(fontSize: 11)),
          selected: _partMirror,
          onSelected: (v) => setState(() => _partMirror = v),
        ),
      ];

  static const List<String> _shellNames = [
    'hat', 'jacket', 'outerSleeve', 'pants',
    'baseRightArm', 'baseLeftArm', 'baseRightLeg', 'baseLeftLeg',
  ];

  String _shellLabel(String name) => switch (name) {
        'hat' => '帽子',
        'jacket' => '外套',
        'outerSleeve' => '外袖',
        'pants' => '外裤',
        'baseRightArm' => '整肢·右臂',
        'baseLeftArm' => '整肢·左臂',
        'baseRightLeg' => '整肢·右腿',
        'baseLeftLeg' => '整肢·左腿',
        _ => name,
      };

  String _regionCn(String r) => switch (r) {
        'head' => '头部',
        'body' => '上身',
        'arms' => '手臂',
        'legs' => '腿部',
        _ => r,
      };

  /// 当前聚焦部位对应的身体 wire（用于候选排序）。
  String? _focusRegionWire() {
    final f = _focus;
    if (f == null) return null;
    if (f.name.startsWith('头')) return 'head';
    if (f.name.startsWith('身')) return 'body';
    if (f.name.contains('臂')) return 'arms';
    if (f.name.contains('腿')) return 'legs';
    return null;
  }

  /// 当前类别部件：最近用过的置顶，其次匹配聚焦部位，再按色相接近画笔色。
  List<SkinPart> _orderedParts(SkinPartPool pool) {
    final list = List<SkinPart>.of(pool.get(_partCategory));
    final brushHue = HSLColor.fromColor(_brush).hue;
    final region = _focusRegionWire() ?? _activeRegion;
    int recentRank(SkinPart p) {
      final i = _recentPartIds.indexOf(p.id);
      return i < 0 ? 999 : i;
    }

    double hueGap(SkinPart p) {
      final d = (p.baseHue - brushHue).abs();
      return d > 180 ? 360 - d : d;
    }

    list.sort((a, b) {
      final ra = recentRank(a), rb = recentRank(b);
      if (ra != rb) return ra.compareTo(rb);
      if (region != null) {
        final aa = a.category.regions.contains(region) ? 0 : 1;
        final ab = b.category.regions.contains(region) ? 0 : 1;
        if (aa != ab) return aa.compareTo(ab);
      }
      return hueGap(a).compareTo(hueGap(b));
    });
    return list;
  }

  /// 是否推荐：部件适用当前落笔部位且色相与画笔接近。
  bool _isRecommended(SkinPart p) {
    final region = _activeRegion;
    if (region == null || !p.category.regions.contains(region)) return false;
    final brushHue = HSLColor.fromColor(_brush).hue;
    final gap = (p.baseHue - brushHue).abs();
    return (gap > 180 ? 360 - gap : gap) <= 40;
  }

  Widget _buildRegionJumper(McColors c) {
    // 部位按钮很多，横向滚动避免撑爆布局。
    final all = <PaintRegion>[
      ...kBaseRegions,
      for (final e in kOuterBlocks.entries)
        PaintRegion('外层·${_cnPart(e.key)}', e.value[0], e.value[1],
            e.value[2] + e.value[2] + e.value[2], e.value[4],
            outer: true),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Text('部位定位', style: TextStyle(fontSize: 12, color: c.muted)),
            const SizedBox(width: 6),
            const Tooltip(
              message: kOuterLayerHint,
              child: Icon(Icons.info_outline, size: 14),
            ),
            const SizedBox(width: 8),
            if (_focus != null)
              TextButton.icon(
                key: const Key('manual_focus_clear'),
                onPressed: () => setState(() => _focus = null),
                icon: const Icon(Icons.fullscreen_exit, size: 15),
                label: const Text('看全图', style: TextStyle(fontSize: 12)),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final r in all)
              Tooltip(
                message: r.outer ? kOuterLayerHint : '内层：角色本体。',
                child: InkWell(
                  key: Key('manual_region_${r.name}'),
                  onTap: () => setState(() => _focus = r),
                  borderRadius: BorderRadius.circular(6),
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                        horizontal: 8, vertical: 5),
                    decoration: BoxDecoration(
                      color: _focus?.name == r.name
                          ? c.diamond.withValues(alpha: 0.18)
                          : c.card,
                      borderRadius: BorderRadius.circular(6),
                      border: Border.all(
                        color: _focus?.name == r.name ? c.diamond : c.line,
                      ),
                    ),
                    child: Text(
                      r.name,
                      style: TextStyle(
                        fontSize: 11,
                        color: r.outer ? c.grass : c.text,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ],
    );
  }

  String _cnPart(String key) => switch (key) {
        'head' => '帽子',
        'body' => '上身',
        'rightArm' => '右袖',
        'leftArm' => '左袖',
        'rightLeg' => '右裤',
        'leftLeg' => '左裤',
        _ => key,
      };
}

/// 画布绘制：像素块 + 网格线 + 聚焦框 + 形状/选区/替换预览 + 缩放平移。
class _SkinCanvasPainter extends CustomPainter {
  _SkinCanvasPainter({
    required this.pixels,
    required this.region,
    required this.gridLine,
    required this.focusRing,
    this.bufferHeight = 64,
    this.zoom = 1.0,
    this.pan = Offset.zero,
    this.shapeStart,
    this.shapeEnd,
    this.shapeTool = PaintTool.brush,
    this.shapeColor = const Color(0xFF3A6EA5),
    this.mirrorAxisX,
    this.selectionMask,
    this.previewMask,
    this.previewColor,
    this.selStart,
    this.selEnd,
    this.lassoPoints = const [],
    this.hoverCell,
    this.layerView = 0,
    this.showSeams = false,
    this.showOuterOnlySkin = true,
    this.ghostCell,
    this.ghostData,
    this.ghostColor = const Color(0xFF3A6EA5),
    this.traceImage,
    this.traceOpacity = 0.35,
    this.traceFlip = false,
    this.traceDest,
    this.traceClip,
  });

  final Uint8List pixels;
  final PaintRegion? region;
  final Color gridLine;
  final Color focusRing;
  final int bufferHeight;
  final double zoom;
  final Offset pan;

  /// 形状预览的起止点（网格坐标）。
  final (int, int)? shapeStart;
  final (int, int)? shapeEnd;
  final PaintTool shapeTool;
  final Color shapeColor;

  /// 镜像轴所在的网格 x（可含 .5），null 表示不画轴线。
  final double? mirrorAxisX;

  final Uint8List? selectionMask;
  final Uint8List? previewMask;
  final Color? previewColor;
  final (int, int)? selStart;
  final (int, int)? selEnd;
  final List<(int, int)> lassoPoints;
  final (int, int)? hoverCell;
  final int layerView; // 0 全部 / 1 内层 / 2 外层
  final bool showSeams;
  final bool showOuterOnlySkin;
  final (int, int)? ghostCell;
  final _PartDragData? ghostData;
  final Color ghostColor;

  /// 描摹底图：画在棋盘底之上、像素层之下，不参与任何像素运算。
  final ui.Image? traceImage;
  final double traceOpacity;
  final bool traceFlip;
  final Rect? traceDest;
  final Rect? traceClip;

  bool _isOuterCell(int x, int y) {
    for (final v in kOuterBlocks.values) {
      final xx = v[0], yy = v[1];
      final ww = 2 * v[2] + 2 * v[3];
      final hh = v[3] + v[4];
      if (x >= xx && x < xx + ww && y >= yy && y < yy + hh) return true;
    }
    return false;
  }

  @override
  void paint(Canvas canvas, Size size) {
    final r = region;
    final viewX = r?.x ?? 0;
    final viewY = r?.y ?? 0;
    final viewW = r?.w ?? 64;
    final viewH = r?.h ?? bufferHeight;

    final baseCellX = size.width / viewW;
    final baseCellY = size.height / viewH;
    final cell = baseCellX * zoom;
    final cellY = baseCellY * zoom;
    final originX = -(viewW * baseCellX * (zoom - 1)) / 2 + pan.dx;
    final originY = -(viewH * baseCellY * (zoom - 1)) / 2 + pan.dy;

    // 透明棋盘底，才能看清「哪里是空的」。
    final checker = Paint();
    final cw = baseCellX * 2;
    for (var y = 0; y < viewH; y += 2) {
      for (var x = 0; x < viewW; x += 2) {
        checker.color = ((x ~/ 2 + y ~/ 2) % 2 == 0)
            ? const Color(0xFF2A2A2E)
            : const Color(0xFF1E1E22);
        canvas.drawRect(
          Rect.fromLTWH(x * baseCellX, y * baseCellY, cw, baseCellY * 2),
          checker,
        );
      }
    }

    canvas.save();
    canvas.clipRect(Offset.zero & size);

    // 描摹底图：夹在棋盘底和像素之间，且裁在当前视图范围内。
    // 位置由外面算好传进来（traceDest），这里只负责画和翻转——画布 painter
    // 里再算一遍缩放/平移，必然和交互层算出两个不同结果。
    final trace = traceImage;
    final dest = traceDest;
    if (trace != null && dest != null && traceOpacity > 0.01) {
      final clip = traceClip ?? (Offset.zero & size);
      canvas.save();
      canvas.clipRect(clip);
      final paint = Paint()
        ..filterQuality = FilterQuality.none
        ..color = Color.fromRGBO(255, 255, 255, traceOpacity);
      if (traceFlip) {
        canvas.translate(dest.center.dx * 2, 0);
        canvas.scale(-1, 1);
      }
      canvas.drawImageRect(
        trace,
        Rect.fromLTWH(0, 0, trace.width.toDouble(), trace.height.toDouble()),
        dest,
        paint,
      );
      canvas.restore();
    }

    bool visibleCell(int gx, int gy) {
      if (!showOuterOnlySkin) return true;
      if (layerView == 0) return true;
      final outer = _isOuterCell(gx, gy);
      return layerView == 1 ? !outer : outer;
    }

    Rect cellRect(int gx, int gy) => Rect.fromLTWH(
          originX + (gx - viewX) * cell,
          originY + (gy - viewY) * cellY,
          cell,
          cellY,
        );

    // 像素。
    final p = Paint()..isAntiAlias = false;
    for (var y = 0; y < viewH; y++) {
      for (var x = 0; x < viewW; x++) {
        final gx = viewX + x, gy = viewY + y;
        if (gx >= 64 || gy >= bufferHeight) continue;
        if (!visibleCell(gx, gy)) continue;
        final i = (gy * 64 + gx) * 4;
        if (pixels[i + 3] == 0) continue;
        p.color = Color.fromARGB(
          pixels[i + 3],
          pixels[i],
          pixels[i + 1],
          pixels[i + 2],
        );
        canvas.drawRect(cellRect(gx, gy), p);
      }
    }

    // 按色系替换预览高亮。
    final pm = previewMask;
    final pc = previewColor;
    if (pm != null && pc != null) {
      final fill = Paint()
        ..color = pc.withValues(alpha: 0.5)
        ..isAntiAlias = false;
      final edge = Paint()
        ..color = const Color(0xFFFFFFFF).withValues(alpha: 0.85)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.0
        ..isAntiAlias = false;
      bool inMask(int ax, int ay) =>
          ax >= 0 &&
          ay >= 0 &&
          ax < 64 &&
          ay < bufferHeight &&
          pm[ay * 64 + ax] != 0;
      for (var y = 0; y < viewH; y++) {
        for (var x = 0; x < viewW; x++) {
          final gx = viewX + x, gy = viewY + y;
          if (gx >= 64 || gy >= bufferHeight) continue;
          if (!visibleCell(gx, gy) || pm[gy * 64 + gx] == 0) continue;
          final rect = cellRect(gx, gy);
          canvas.drawRect(rect, fill);
          if (!inMask(gx, gy - 1)) {
            canvas.drawLine(rect.topLeft, rect.topRight, edge);
          }
          if (!inMask(gx, gy + 1)) {
            canvas.drawLine(rect.bottomLeft, rect.bottomRight, edge);
          }
          if (!inMask(gx - 1, gy)) {
            canvas.drawLine(rect.topLeft, rect.bottomLeft, edge);
          }
          if (!inMask(gx + 1, gy)) {
            canvas.drawLine(rect.topRight, rect.bottomRight, edge);
          }
        }
      }
    }

    // 选区高亮与边界。
    final sel = selectionMask;
    if (sel != null) {
      final fill = Paint()
        ..color = focusRing.withValues(alpha: 0.22)
        ..isAntiAlias = false;
      final edge = Paint()
        ..color = focusRing
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..isAntiAlias = false;
      bool inSel(int ax, int ay) =>
          ax >= 0 &&
          ay >= 0 &&
          ax < 64 &&
          ay < bufferHeight &&
          sel[ay * 64 + ax] != 0;
      for (var y = 0; y < viewH; y++) {
        for (var x = 0; x < viewW; x++) {
          final gx = viewX + x, gy = viewY + y;
          if (gx >= 64 || gy >= bufferHeight) continue;
          if (sel[gy * 64 + gx] == 0) continue;
          final rect = cellRect(gx, gy);
          canvas.drawRect(rect, fill);
          if (!inSel(gx, gy - 1)) {
            canvas.drawLine(rect.topLeft, rect.topRight, edge);
          }
          if (!inSel(gx, gy + 1)) {
            canvas.drawLine(rect.bottomLeft, rect.bottomRight, edge);
          }
          if (!inSel(gx - 1, gy)) {
            canvas.drawLine(rect.topLeft, rect.bottomLeft, edge);
          }
          if (!inSel(gx + 1, gy)) {
            canvas.drawLine(rect.topRight, rect.bottomRight, edge);
          }
        }
      }
    }

    // UV 接缝提示。
    if (showSeams) {
      final seam = Paint()
        ..color = focusRing.withValues(alpha: 0.65)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1;
      void strokeGridRect(int gx, int gy, int w, int h) {
        final rect = Rect.fromLTWH(
          originX + (gx - viewX) * cell,
          originY + (gy - viewY) * cellY,
          w * cell,
          h * cellY,
        );
        canvas.drawRect(rect, seam);
      }

      for (final reg in kBaseRegions) {
        strokeGridRect(reg.x, reg.y, reg.w, reg.h);
      }
      if (showOuterOnlySkin) {
        final outerPaint = Paint()
          ..color = const Color(0xFF6FCF97).withValues(alpha: 0.65)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1;
        for (final v in kOuterBlocks.values) {
          final rect = Rect.fromLTWH(
            originX + (v[0] - viewX) * cell,
            originY + (v[1] - viewY) * cellY,
            (2 * v[2] + 2 * v[3]) * cell,
            (v[3] + v[4]) * cellY,
          );
          canvas.drawRect(rect, outerPaint);
        }
      }
    }

    // 网格：格子足够大时才画，否则糊成一片。
    if (cell >= 5) {
      final g = Paint()
        ..color = gridLine
        ..strokeWidth = 0.6;
      for (var x = 0; x <= viewW; x++) {
        final px = originX + x * cell;
        canvas.drawLine(
            Offset(px, originY), Offset(px, originY + viewH * cellY), g);
      }
      for (var y = 0; y <= viewH; y++) {
        final py = originY + y * cellY;
        canvas.drawLine(
            Offset(originX, py), Offset(originX + viewW * cell, py), g);
      }
    }

    // 镜像轴线：让用户明确知道对称是绕哪条线做的。
    final axis = mirrorAxisX;
    if (axis != null) {
      final ax = originX + (axis - viewX) * cell;
      final a = Paint()
        ..color = focusRing.withValues(alpha: 0.55)
        ..strokeWidth = 1
        ..style = PaintingStyle.stroke;
      for (var y = originY; y < originY + viewH * cellY; y += 6) {
        canvas.drawLine(
            Offset(ax, y),
            Offset(ax, (y + 3).clamp(originY, originY + viewH * cellY)),
            a);
      }
    }

    // 形状预览：半透明描出即将落笔的区域。
    final s = shapeStart;
    final e = shapeEnd;
    if (s != null && e != null && shapeTool.isShape) {
      final pv = Paint()
        ..color = shapeColor.withValues(alpha: 0.85)
        ..isAntiAlias = false;
      final ghost = Paint()
        ..color = shapeColor.withValues(alpha: 0.30)
        ..isAntiAlias = false;

      double gxOf(int gx) => originX + (gx - viewX) * cell;
      double gyOf(int gy) => originY + (gy - viewY) * cellY;

      switch (shapeTool) {
        case PaintTool.line:
          _paintPreviewLine(canvas, pv, s, e, gxOf, gyOf, cell, cellY);
        case PaintTool.rect:
        case PaintTool.filledRect:
          final left = s.$1 < e.$1 ? s.$1 : e.$1;
          final right = s.$1 < e.$1 ? e.$1 : s.$1;
          final top = s.$2 < e.$2 ? s.$2 : e.$2;
          final bottom = s.$2 < e.$2 ? e.$2 : s.$2;
          final rect = Rect.fromLTWH(
            gxOf(left),
            gyOf(top),
            (right - left + 1) * cell,
            (bottom - top + 1) * cellY,
          );
          if (shapeTool == PaintTool.filledRect) {
            canvas.drawRect(rect, ghost);
          }
          final stroke = Paint()
            ..color = shapeColor.withValues(alpha: 0.9)
            ..style = PaintingStyle.stroke
            ..strokeWidth = 1.5;
          canvas.drawRect(rect, stroke);
        default:
          break;
      }
    }

    // 拖拽中的矩形选区 / 套索预览。
    if (selStart != null && selEnd != null && shapeTool == PaintTool.select) {
      final left = selStart!.$1 < selEnd!.$1 ? selStart!.$1 : selEnd!.$1;
      final top = selStart!.$2 < selEnd!.$2 ? selStart!.$2 : selEnd!.$2;
      final right = selStart!.$1 < selEnd!.$1 ? selEnd!.$1 : selStart!.$1;
      final bottom = selStart!.$2 < selEnd!.$2 ? selEnd!.$2 : selStart!.$2;
      final rect = Rect.fromLTWH(
        originX + (left - viewX) * cell,
        originY + (top - viewY) * cellY,
        (right - left + 1) * cell,
        (bottom - top + 1) * cellY,
      );
      final paint = Paint()
        ..color = focusRing
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5;
      canvas.drawRect(rect, paint);
    } else if (lassoPoints.length > 1) {
      final path = Path();
      final first = lassoPoints.first;
      path.moveTo(originX + (first.$1 - viewX + 0.5) * cell,
          originY + (first.$2 - viewY + 0.5) * cellY);
      for (final pt in lassoPoints.skip(1)) {
        path.lineTo(originX + (pt.$1 - viewX + 0.5) * cell,
            originY + (pt.$2 - viewY + 0.5) * cellY);
      }
      if (lassoPoints.length > 2) path.close();
      canvas.drawPath(
        path,
        Paint()
          ..color = focusRing
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
    }

    // 悬停光标格。
    final hc = hoverCell;
    if (hc != null && hc.$1 >= viewX && hc.$1 < viewX + viewW && hc.$2 >= viewY && hc.$2 < viewY + viewH) {
      final rect = cellRect(hc.$1, hc.$2);
      canvas.drawRect(
        rect,
        Paint()
          ..color = const Color(0xFFFFFFFF)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2,
      );
    }

    // 拖放部件幽灵预览。
    final gc = ghostCell;
    final gd = ghostData;
    if (gc != null) {
      final marker = cellRect(gc.$1, gc.$2);
      canvas.drawRect(
        marker,
        Paint()
          ..color = focusRing.withValues(alpha: 0.35)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
    }
    if (gc != null && gd?.part != null) {
      final part = gd!.part!;
      final ax = (gc.$1 - part.w ~/ 2).clamp(0, 63);
      final ay = (gc.$2 - part.h ~/ 2).clamp(0, 63);
      final colored = recolorPart(part, ghostColor.toARGB32());
      final ghostPaint = Paint()..isAntiAlias = false;
      for (var y = 0; y < part.h; y++) {
        for (var x = 0; x < part.w; x++) {
          final o = (y * part.w + x) * 4;
          if (colored[o + 3] == 0) continue;
          ghostPaint.color = Color.fromARGB(
            150,
            colored[o],
            colored[o + 1],
            colored[o + 2],
          );
          final gx = ax + x, gy = ay + y;
          if (gx >= 64 || gy >= bufferHeight) continue;
          canvas.drawRect(
            Rect.fromLTWH(
              originX + (gx - viewX) * cell,
              originY + (gy - viewY) * cellY,
              cell,
              cellY,
            ),
            ghostPaint,
          );
        }
      }
    }

    // 聚焦框。
    if (r != null) {
      final f = Paint()
        ..color = focusRing
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5;
      canvas.drawRect(
        Rect.fromLTWH(1, 1, size.width - 2, size.height - 2),
        f,
      );
    }

    canvas.restore();
  }

  /// 直线预览：用和 Bresenham 一致的走法画方块。
  void _paintPreviewLine(
    Canvas canvas,
    Paint pv,
    (int, int) a,
    (int, int) b,
    double Function(int) gxOf,
    double Function(int) gyOf,
    double cell,
    double cellY,
  ) {
    var x0 = a.$1, y0 = a.$2;
    final x1 = b.$1, y1 = b.$2;
    final dx = (x1 - x0).abs();
    final dy = -(y1 - y0).abs();
    final sx = x0 < x1 ? 1 : -1;
    final sy = y0 < y1 ? 1 : -1;
    var err = dx + dy;
    var guard = 0;
    while (guard++ < 4096) {
      pv.color = shapeColor.withValues(alpha: 0.85);
      canvas.drawRect(
        Rect.fromLTWH(gxOf(x0), gyOf(y0), cell, cellY),
        pv,
      );
      if (x0 == x1 && y0 == y1) break;
      final e2 = 2 * err;
      if (e2 >= dy) {
        err += dy;
        x0 += sx;
      }
      if (e2 <= dx) {
        err += dx;
        y0 += sy;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _SkinCanvasPainter old) =>
      old.pixels != pixels ||
      old.region != region ||
      old.zoom != zoom ||
      old.pan != pan ||
      old.shapeStart != shapeStart ||
      old.shapeEnd != shapeEnd ||
      old.shapeTool != shapeTool ||
      old.mirrorAxisX != mirrorAxisX ||
      old.selectionMask != selectionMask ||
      old.previewMask != previewMask ||
      old.previewColor != previewColor ||
      old.selStart != selStart ||
      old.selEnd != selEnd ||
      old.lassoPoints != lassoPoints ||
      old.hoverCell != hoverCell ||
      old.layerView != layerView ||
      old.showSeams != showSeams ||
      old.showOuterOnlySkin != showOuterOnlySkin ||
      old.ghostCell != ghostCell ||
      old.ghostData != ghostData ||
      old.ghostColor != ghostColor;
}

/// 部件缩略图：按模板 + 当前画笔色直接画像素格，不编码 PNG。
class _PartThumbPainter extends CustomPainter {
  _PartThumbPainter({required this.part, required this.color, required this.mirror});

  final SkinPart part;
  final int color;
  final bool mirror;

  @override
  void paint(Canvas canvas, Size size) {
    // 等比居中：4×12 这类竖长部件若按宽度铺满会被高度裁掉，缩略图几乎不可见。
    final cell = size.width / part.w < size.height / part.h
        ? size.width / part.w
        : size.height / part.h;
    final offX = (size.width - cell * part.w) / 2;
    final offY = (size.height - cell * part.h) / 2;
    final hsl = HSLColor.fromColor(Color(color));
    for (var y = 0; y < part.h; y++) {
      for (var x = 0; x < part.w; x++) {
        final p = part.pixels[y * part.w + x];
        if (p.transparent) continue;
        final px = mirror ? part.w - 1 - x : x;
        final c = _thumbColor(hsl, p);
        canvas.drawRect(
          Rect.fromLTWH(offX + px * cell, offY + y * cell, cell + 0.5, cell + 0.5),
          Paint()..color = c,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _PartThumbPainter old) =>
      old.part != part || old.color != color || old.mirror != mirror;
}

/// 缩略图着色：以画笔色为基调叠加部件的相对明度/色相/饱和偏移。
///
/// 画笔若为中性色（s≈0）或接近纯白（l≈1），照搬 recolor 公式会让所有像素
/// 塌成同一个白/灰色，缩略图看不出形状。这里给饱和与明度留一个可辨下限，
/// 让"深色描边 + 亮部"的层次在缩略图里依然看得见（仅影响缩略图，不影响贴入）。
Color _thumbColor(HSLColor base, SkinPartPixel p) {
  final sat = base.saturation < 0.18 ? 0.35 : base.saturation;
  final lum = base.lightness > 0.85
      ? 0.55
      : (base.lightness < 0.15 ? 0.30 : base.lightness);
  return HSLColor.fromAHSL(
    1.0,
    (base.hue + p.h + 360) % 360,
    (sat * p.s).clamp(0.0, 1.0),
    (lum + p.l * 0.12).clamp(0.06, 0.94),
  ).toColor();
}

/// 联动壳缩略图：画一个面的模板 + 当前画笔色（kit 六面共用一套基色）。
class _KitThumbPainter extends CustomPainter {
  _KitThumbPainter({
    required this.face,
    required this.pixels,
    required this.color,
  });

  final KitFace face;
  final List<SkinPartPixel> pixels;
  final int color;

  @override
  void paint(Canvas canvas, Size size) {
    // 等比居中，与 _PartThumbPainter 一致。
    final cell = size.width / face.w < size.height / face.h
        ? size.width / face.w
        : size.height / face.h;
    final offX = (size.width - cell * face.w) / 2;
    final offY = (size.height - cell * face.h) / 2;
    final hsl = HSLColor.fromColor(Color(color));
    for (var y = 0; y < face.h; y++) {
      for (var x = 0; x < face.w; x++) {
        final p = pixels[y * face.w + x];
        if (p.transparent) continue;
        final c = _thumbColor(hsl, p);
        canvas.drawRect(
          Rect.fromLTWH(offX + x * cell, offY + y * cell, cell + 0.5, cell + 0.5),
          Paint()..color = c,
        );
      }
    }
  }

  @override
  bool shouldRepaint(covariant _KitThumbPainter old) =>
      old.face != face || old.pixels != pixels || old.color != color;
}

/// 部件候选网格：每行 4~5 个，超出高度纵向滚动。
///
/// 部件扩到每类 40 款后，单行横向货架太长；改成网格后一屏能看到更多、
/// 推荐高亮对比更直观。第 0 格是"无"取消项，由 itemBuilder 负责。
/// [layoutKey] 变化时（切模式/类别/壳名）滚动位置归零，避免停在空白区。
class _PartGrid extends StatefulWidget {
  const _PartGrid({
    required this.layoutKey,
    required this.itemCount,
    required this.itemBuilder,
  });

  final Object layoutKey;
  final int itemCount;
  final Widget Function(BuildContext, int) itemBuilder;

  @override
  State<_PartGrid> createState() => _PartGridState();
}

class _PartGridState extends State<_PartGrid> {
  final ScrollController _ctrl = ScrollController();

  @override
  void didUpdateWidget(covariant _PartGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.layoutKey != widget.layoutKey && _ctrl.hasClients) {
      _ctrl.jumpTo(0);
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (ctx, cons) {
      const cellW = 68.0;
      const cellH = 72.0;
      const gap = 6.0;
      // 每行 4~5 个：窄屏至少 4 列，宽屏最多 5 列。
      // 用户要的是「一行排开看得更多」，2 列太窄要滚很久才翻完 40 款。
      final cols = (cons.maxWidth / (cellW + gap)).floor().clamp(4, 5);
      final rows = (widget.itemCount / cols).ceil();
      // 最多显示 5 行，超出纵向滚动；行数不足时按实际高度收缩。
      final shownRows = rows < 5 ? rows : 5;
      final gridH = (shownRows * (cellH + gap)).toDouble();
      // 关键：Wrap 按传入宽度排布，必须把宽度限制为 cols 列，否则它会用满
      // cons.maxWidth 排成 8-9 列，行数与 cols 脱节、也没有纵向滚动。
      final gridW = (cols * (cellW + gap) - gap).toDouble();
      return WheelScrollView(
        axis: Axis.vertical,
        extent: gridH,
        controller: _ctrl,
        thumbVisibility: rows > shownRows,
        scrollKey: const Key('manual_part_shelf'),
        child: SizedBox(
          width: gridW,
          child: Wrap(
            spacing: gap,
            runSpacing: gap,
            children: [
              for (var i = 0; i < widget.itemCount; i++)
                SizedBox(
                  width: cellW,
                  height: cellH,
                  child: widget.itemBuilder(ctx, i),
                ),
            ],
          ),
        ),
      );
    });
  }
}
