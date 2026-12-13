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

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/skin_part_pool.dart';
import '../ui/color_picker_dialog.dart';
import '../ui/draggable_app_bar.dart';
import '../ui/theme.dart';
import '../ui/wheel_scroll.dart';
import '../launcher/pixel_skin_painter.dart';
import '../launcher/skin_service.dart' show SkinModel;
import 'skin_edit_layers.dart';
import 'skin_edit_preview.dart';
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
  const ManualPaintResult(this.png, {this.capePng});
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
  line('直线', Icons.show_chart),
  rect('矩形', Icons.crop_square),
  filledRect('实心框', Icons.square),
  shade('明暗', Icons.brightness_6);

  const PaintTool(this.label, this.icon);
  final String label;
  final IconData icon;

  /// 是否是「拖拽成形」类：先预览、抬手落笔。
  bool get isShape =>
      this == PaintTool.line || this == PaintTool.rect || this == PaintTool.filledRect;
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
    this.partPoolOverride,
  });

  /// 进来时的底图（通常是当前预览里的皮肤）；为空则从透明画布开始。
  final Uint8List? initialPng;

  /// 进来时的披风底图（64×32）；为空则无披风图层。
  final Uint8List? initialCapePng;
  final SkinModel initialModel;
  final String title;
  final void Function(String)? onWarn;

  /// 仅测试注入：跳过 asset 加载直接给部件池。生产留空走 load()。
  final SkinPartPool? partPoolOverride;

  @override
  State<ManualSkinPainterPage> createState() => _ManualSkinPainterPageState();
}

class _ManualSkinPainterPageState extends State<ManualSkinPainterPage> {
  /// 64×64×4 的 RGBA 像素——始终指向**当前活动图层**的缓冲。
  /// 所有绘制函数直接改它；切层时把当前缓冲存回 [_skinPixels]/[_capePixels]
  /// 再换上目标层，绘制代码因此无需关心图层。
  late Uint8List _pixels;

  /// 两层各自的持久缓冲。皮肤永远存在；披风为 null 表示这张皮肤没有披风。
  Uint8List? _skinPixels;
  Uint8List? _capePixels;
  SkinEditLayer _layer = SkinEditLayer.skin;
  SkinModel _model = SkinModel.classic;

  // 实时预览（换笔后重新编码 PNG）。
  Uint8List? _previewPng;
  Uint8List? _capePreviewPng;
  String _previewKey = '';

  bool get _hasCape => _capePixels != null;

  Color _brush = const Color(0xFF3A6EA5);
  int _brushSize = 1;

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

  /// 撤销栈（每笔一格）。
  final List<Uint8List> _undo = [];
  static const int _undoLimit = 40;

  /// 重做栈：撤销时把当前态压进来，画新的一笔就清空。
  ///
  /// 之前只有撤销没重做，误按一次 `Ctrl+Z` 就再也回不来 —— 手绘里这很致命。
  final List<Uint8List> _redo = [];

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
    _skinPixels = newLayerBuffer();
    _pixels = _skinPixels!; // 当前活动层 = 皮肤
    if (widget.initialPng != null) {
      _loadInitial(widget.initialPng!);
    }
    if (widget.initialCapePng != null) {
      _loadCape(widget.initialCapePng!);
    }
  }

  /// 载入披风底图到独立缓冲（不影响当前皮肤画布）。
  Future<void> _loadCape(Uint8List png) async {
    final buf = await decodeLayerPng(png, SkinEditLayer.cape);
    if (buf == null || !mounted) return;
    setState(() => _capePixels = buf);
    _refreshPreview();
  }

  /// 切换编辑图层：把当前缓冲存回原层，再换上目标层。绘制代码无需感知。
  void _switchLayer(SkinEditLayer to) {
    if (to == SkinEditLayer.cape && _capePixels == null) return;
    setState(() {
      if (_layer == SkinEditLayer.skin) {
        _skinPixels = _pixels;
      } else {
        _capePixels = _pixels;
      }
      _layer = to;
      _pixels = to == SkinEditLayer.cape ? _capePixels! : _skinPixels!;
      _focus = null; // 披风没有皮肤的部位划分，回全图
      _undo.clear();
      _redo.clear();
    });
  }

  /// 重新编码当前两层，供实时预览刷新。
  Future<void> _refreshPreview() async {
    final skinBuf = _layer == SkinEditLayer.skin ? _pixels : _skinPixels;
    final capeBuf = _layer == SkinEditLayer.cape ? _pixels : _capePixels;
    final sPng = skinBuf == null
        ? null
        : await encodeLayerPng(skinBuf, SkinEditLayer.skin);
    final cPng = capeBuf == null
        ? null
        : await encodeLayerPng(capeBuf, SkinEditLayer.cape);
    if (!mounted) return;
    setState(() {
      _previewPng = sPng;
      _capePreviewPng = cPng;
      _previewKey = 'p${DateTime.now().microsecondsSinceEpoch}';
    });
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
      });
      _refreshPreview();
    } catch (e) {
      widget.onWarn?.call('读取底图失败，已从空白开始：$e');
    }
  }

  // ===== 撤销 / 重做 =====

  void _pushUndo() {
    _undo.add(Uint8List.fromList(_pixels));
    if (_undo.length > _undoLimit) _undo.removeAt(0);
    // 画了新的一笔，重做链就断了 —— 这是所有编辑器的通行约定。
    _redo.clear();
  }

  void _undoStep() {
    if (_undo.isEmpty) return;
    setState(() {
      _redo.add(Uint8List.fromList(_pixels));
      _pixels = Uint8List.fromList(_undo.removeLast());
    });
    _refreshPreview();
  }

  void _redoStep() {
    if (_redo.isEmpty) return;
    setState(() {
      _undo.add(Uint8List.fromList(_pixels));
      _pixels = Uint8List.fromList(_redo.removeLast());
    });
    _refreshPreview();
  }

  // ===== 写像素 =====

  /// 当前视图作为一个 [UvRect]，供镜像与填充限定范围用。
  ///
  /// **必须限定范围**：皮肤 UV 图里相邻部位常是同一片底色，不圈范围的话
  /// 「点在脸上」会把整个身体一起填掉。
  UvRect get _viewBounds => _focus == null
      ? const UvRect(0, 0, kCanvasSize, kCanvasSize)
      : UvRect(_focus!.x, _focus!.y, _focus!.w, _focus!.h);

  /// 笔刷落一格（含镜像）。
  void _stampCell(int gx, int gy) {
    _noteActiveRegion(gx, gy);
    final cells = <(int, int)>[(gx, gy)];
    if (_mirror) {
      final mx = mirrorX(gx, _viewBounds);
      if (mx != null) cells.add((mx, gy));
    }
    final half = _brushSize ~/ 2;
    for (final (cx, cy) in cells) {
      for (var dy = -half; dy <= _brushSize - 1 - half; dy++) {
        for (var dx = -half; dx <= _brushSize - 1 - half; dx++) {
          final x = cx + dx, y = cy + dy;
          switch (_tool) {
            case PaintTool.eraser:
              writeCell(_pixels, x, y, null);
            case PaintTool.shade:
              shadeCell(
                _pixels,
                x,
                y,
                delta: _shadeDir == ShadeDirection.darken ? -0.08 : 0.08,
              );
            default:
              writeCell(_pixels, x, y, _brush);
          }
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

  void _pickColor(int gx, int gy) {
    if (gx < 0 || gy < 0 || gx >= 64 || gy >= 64) return;
    final i = (gy * 64 + gx) * 4;
    if (_pixels[i + 3] == 0) {
      widget.onWarn?.call('这个格是透明的，取不到颜色。');
      return;
    }
    setState(() {
      _brush = Color.fromARGB(
        255,
        _pixels[i],
        _pixels[i + 1],
        _pixels[i + 2],
      );
      _rememberColor(_brush);
      // 吸管取完色自动回到画笔，符合"拿起来接着画"的直觉。
      _tool = PaintTool.brush;
    });
  }

  // ===== 部件池：贴入 =====

  /// 部件的默认落点：类别自带锚点（与挖件脚本 UV 一致）。
  (int, int) _partAnchor(SkinPartCategory cat) => (cat.anchorX, cat.anchorY);

  /// 把当前选中的部件按画笔色重着色后贴到画布。走 undo/预览链路，
  /// 和手动画的一笔完全一样可撤销。三种形态分派：
  /// 贴片/整面走单块 placePart（整面全不透明即整块覆盖）；联动壳走六面 placeKit。
  Future<void> _applyPart() async {
    if (_layer != SkinEditLayer.skin) return;
    final brush = _brush.toARGB32();
    // 贴入前留一份像素底片：贴完后 diff 出真正被部件盖写的像素，
    // 记进 _pasteRecords 供「无+确认」按部位还原（只还原被盖的，不碰手绘）。
    final before = Uint8List.fromList(_pixels);
    _pushUndo();
    String hint;
    if (_partMode == _PartMode.shell) {
      final kit = _selectedKit;
      if (kit == null) {
        hint = '先选一套联动壳';
      } else {
        final colored = recolorKit(kit, brush);
        placeKit(_pixels, kit, colored, mirror: _partMirror);
        hint = '已换「${kit.name}」整套六面并成套着色';
      }
    } else {
      final part = _selectedPart;
      if (part == null) {
        hint = '先选一个部件';
      } else {
        final colored = recolorPart(part, brush);
        final (ax, ay) = _partAnchor(part.category);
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
      }
    }
    // 记下这次贴入实际改写的像素（透明区不覆盖，diff 自动跳过），
    // 落到「当前落笔部位」名下；没落过笔就归到 'arms' 兜底，
    // 保证「无+确认」总能清掉最近贴的那批部件。
    _recordPaste(before);
    _rememberColor(_brush);
    await _refreshPreview();
    if (mounted) setState(() => _statusHint = hint);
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
    for (final rec in hits.reversed) {
      restorePaste(_pixels, rec);
    }
    _pasteRecords.removeWhere((r) => r.region == region);
    await _refreshPreview();
    if (mounted) {
      setState(() {
        _clearRegionPending = false;
        _statusHint = '已清除「${_regionCn(region)}」的部件贴图，可以直接手绘';
      });
    }
  }

  String _statusHint = '';

  // ===== 导出 =====

  Future<Uint8List?> _exportLayer(SkinEditLayer layer) async {
    final buffer = layer == SkinEditLayer.cape ? _capePixels : _skinPixels;
    if (buffer == null) return null;
    return encodeLayerPng(buffer, layer);
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      // 先把当前活动层存回对应缓冲，保证导出的是最新像素。
      if (_layer == SkinEditLayer.skin) {
        _skinPixels = _pixels;
      } else {
        _capePixels = _pixels;
      }
      final png = await _exportLayer(SkinEditLayer.skin);
      if (png == null || !mounted) return;
      final capePng = _capePixels == null
          ? null
          : await _exportLayer(SkinEditLayer.cape);
      if (!mounted) return;
      Navigator.of(context).pop(ManualPaintResult(png, capePng: capePng));
    } catch (e) {
      widget.onWarn?.call('导出失败：$e');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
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
        child: Scaffold(
      backgroundColor: c.page,
      appBar: DraggableAppBar(
        title: Text(widget.title),
        actions: [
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
            child: FilledButton.icon(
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
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (ctx, cons) {
          // 画布取「宽度」和「可用高度」的较小者，保证竖屏横屏都能完整显示。
          final side = (cons.maxWidth - 32).clamp(180.0, 420.0);
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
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
                const SizedBox(height: 12),
                Center(child: _buildCanvas(c, side)),
                if (_layer == SkinEditLayer.skin) ...[
                  const SizedBox(height: 12),
                  _buildRegionJumper(c),
                  const SizedBox(height: 16),
                  _buildPartShelf(c),
                ],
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
      ),      // Focus
    );        // CallbackShortcuts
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
              if (_tool != PaintTool.picker && _tool != PaintTool.fill)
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

  /// 一个工具按钮。
  Widget _toolChip(McColors c, PaintTool t) {
    final on = _tool == t;
    return InkWell(
      key: Key('manual_tool_${t.name}'),
      onTap: () => setState(() {
        _tool = t;
        // 切换工具时丢弃未落笔的形状预览，避免「换了工具还挂着半截矩形」。
        _shapeStart = null;
        _shapeEnd = null;
        _dragKey = null;
      }),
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

    return Container(
      decoration: BoxDecoration(
        border: Border.all(color: c.line),
        borderRadius: BorderRadius.circular(4),
      ),
      width: canvasW,
      height: canvasH,
      child: GestureDetector(
        // 所有手势统一走 _toGrid：把画布局部坐标换成全图 64×64 坐标。
        // 之前每种手势各写一套换算，聚焦态下 offset 还写反了方向，
        // 现在收成一处，不再有第二套逻辑。
        onPanStart: (d) {
          final p = _toGrid(d.localPosition, cell, region, viewW);
          if (p != null) _strokeBegin(p);
        },
        onPanUpdate: (d) {
          final p = _toGrid(d.localPosition, cell, region, viewW);
          if (p != null) _strokeContinue(p);
        },
        onPanEnd: (_) => _strokeEnd(),
        onPanCancel: () => _strokeEnd(),
        onLongPressStart: (d) {
          // 长按取色：手绘时最常用的动作——「把这块的颜色拿来接着画」。
          final p = _toGrid(d.localPosition, cell, region, viewW);
          if (p == null) return;
          HapticFeedback.mediumImpact();
          _pickColor(p.$1, p.$2);
        },
        child: CustomPaint(
          painter: _SkinCanvasPainter(
            pixels: _pixels,
            region: region,
            bufferHeight: _layer.bufferRows,
            gridLine: c.line.withValues(alpha: 0.35),
            focusRing: c.diamond,
            // 形状工具的实时预览：只画在预览层，抬手才写进像素。
            shapeStart: _shapeStart,
            shapeEnd: _shapeEnd,
            shapeTool: _tool,
            shapeColor: _brush,
            mirrorAxisX: _mirror ? (region?.x ?? 0) + ((region?.w ?? 64) / 2) : null,
          ),
        ),
      ),
    );
  }

  /// 画布局部坐标 → 全图网格坐标。聚焦态加上区域偏移。
  ///
  /// [cell] 是「一格画布像素对应多少逻辑像素」，[viewW] 是当前视图横向格数。
  /// 全图态下 viewW 就是 64、cell = 画布宽 / 64，和聚焦态形式一致，
  /// 所以这里只需要一个偏移量区分两种状态。
  (int, int)? _toGrid(
    Offset local,
    double cell,
    PaintRegion? region,
    int viewW,
  ) {
    final ox = region?.x ?? 0;
    final oy = region?.y ?? 0;
    final gx = (local.dx / cell).floor() + ox;
    final gy = (local.dy / cell).floor() + oy;
    if (gx < 0 || gy < 0 || gx >= 64 || gy >= _layer.bufferRows) return null;
    return (gx, gy);
  }

  /// 起笔。
  ///
  /// 分两条路：连续笔立刻落格；拖拽成形工具只记起点并进入预览态。
  void _strokeBegin((int, int) p) {
    HapticFeedback.selectionClick();

    // 吸管不写像素，也就没有"撤销"可言——单独处理，不压栈。
    // （压了栈的话，Ctrl+Z 会把像素恢复成"原样"，用户完全看不出发生了什么。）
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
        floodFill(_pixels, p.$1, p.$2, _brush, bounds: _viewBounds);
      } else {
        _stampCell(p.$1, p.$2);
      }
      _dragKey = p.$2 * 64 + p.$1;
    });
  }

  /// 拖动。
  void _strokeContinue((int, int) p) {
    if (_tool.isShape) {
      if (_shapeEnd == p) return;
      setState(() => _shapeEnd = p);
      return;
    }
    if (_tool == PaintTool.picker || _tool == PaintTool.fill) {
      // 取色/填充是一次性动作，拖着不该连续触发。
      return;
    }
    final key = p.$2 * 64 + p.$1;
    if (key == _dragKey) return;
    setState(() {
      _stampCell(p.$1, p.$2);
      _dragKey = key;
    });
  }

  /// 抬手：形状工具到这里才真正写像素。
  void _strokeEnd() {
    final start = _shapeStart;
    final end = _shapeEnd;
    if (_tool.isShape && start != null && end != null) {
      setState(() {
        _pushUndo();
        _commitShape(start.$1, start.$2, end.$1, end.$2);
        _shapeStart = null;
        _shapeEnd = null;
      });
    }
    _dragKey = null;
    _refreshPreview(); // 抬笔后刷新实时预览（皮肤/披风各自编码）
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
              if (_partMode == _PartMode.shell) {
                final kit = pool.shells(_shellName)[index];
                selected = _selectedKit?.id == kit.id;
                recommended = false;
                label = kit.id.split('_').last;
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
                thumb = CustomPaint(
                  size: Size.infinite,
                  painter: _PartThumbPainter(
                    part: p,
                    color: _brush.toARGB32(),
                    mirror: _partMirror,
                  ),
                );
              }
              return GestureDetector(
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

  /// 当前类别部件，按色相接近画笔色排序（联想高亮用）。
  List<SkinPart> _orderedParts(SkinPartPool pool) {
    final list = List<SkinPart>.of(pool.get(_partCategory));
    final brushHue = HSLColor.fromColor(_brush).hue;
    list.sort((a, b) {
      final da = (a.baseHue - brushHue).abs();
      final db = (b.baseHue - brushHue).abs();
      return (da > 180 ? 360 - da : da).compareTo(db > 180 ? 360 - db : db);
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

/// 画布绘制：像素块 + 网格线 + 聚焦框 + 形状预览 + 镜像轴。
class _SkinCanvasPainter extends CustomPainter {
  _SkinCanvasPainter({
    required this.pixels,
    required this.region,
    required this.gridLine,
    required this.focusRing,
    this.bufferHeight = 64,
    this.shapeStart,
    this.shapeEnd,
    this.shapeTool = PaintTool.brush,
    this.shapeColor = const Color(0xFF3A6EA5),
    this.mirrorAxisX,
  });

  final Uint8List pixels;
  final PaintRegion? region;
  final Color gridLine;
  final Color focusRing;

  /// 当前图层的缓冲行数：皮肤 64、披风 32。
  final int bufferHeight;

  /// 形状预览的起止点（网格坐标）。
  final (int, int)? shapeStart;
  final (int, int)? shapeEnd;
  final PaintTool shapeTool;
  final Color shapeColor;

  /// 镜像轴所在的网格 x（可含 .5），null 表示不画轴线。
  final double? mirrorAxisX;

  @override
  void paint(Canvas canvas, Size size) {
    final r = region;
    final viewX = r?.x ?? 0;
    final viewY = r?.y ?? 0;
    final viewW = r?.w ?? 64;
    final viewH = r?.h ?? bufferHeight;

    final cell = size.width / viewW;
    final cellY = size.height / viewH;

    // 透明棋盘底，才能看清「哪里是空的」。
    final checker = Paint();
    final cw = cell * 2;
    for (var y = 0; y < viewH; y += 2) {
      for (var x = 0; x < viewW; x += 2) {
        checker.color = ((x ~/ 2 + y ~/ 2) % 2 == 0)
            ? const Color(0xFF2A2A2E)
            : const Color(0xFF1E1E22);
        canvas.drawRect(
          Rect.fromLTWH(x * cell, y * cellY, cw, cellY * 2),
          checker,
        );
      }
    }

    // 像素。
    final p = Paint()..isAntiAlias = false;
    for (var y = 0; y < viewH; y++) {
      for (var x = 0; x < viewW; x++) {
        final gx = viewX + x, gy = viewY + y;
        if (gx >= 64 || gy >= 64) continue;
        final i = (gy * 64 + gx) * 4;
        if (pixels[i + 3] == 0) continue;
        p.color = Color.fromARGB(
          pixels[i + 3],
          pixels[i],
          pixels[i + 1],
          pixels[i + 2],
        );
        canvas.drawRect(
          Rect.fromLTWH(x * cell, y * cellY, cell, cellY),
          p,
        );
      }
    }

    // 网格：格子足够大时才画，否则糊成一片。
    if (cell >= 5) {
      final g = Paint()
        ..color = gridLine
        ..strokeWidth = 0.6;
      for (var x = 1; x < viewW; x++) {
        canvas.drawLine(Offset(x * cell, 0), Offset(x * cell, size.height), g);
      }
      for (var y = 1; y < viewH; y++) {
        canvas.drawLine(Offset(0, y * cellY), Offset(size.width, y * cellY), g);
      }
    }

    // 镜像轴线：让用户明确知道对称是绕哪条线做的。
    final axis = mirrorAxisX;
    if (axis != null) {
      final ax = (axis - viewX) * cell;
      if (ax >= 0 && ax <= size.width) {
        final a = Paint()
          ..color = focusRing.withValues(alpha: 0.55)
          ..strokeWidth = 1
          ..style = PaintingStyle.stroke;
        // 虚线，避免和网格线混淆。
        for (var y = 0.0; y < size.height; y += 6) {
          canvas.drawLine(Offset(ax, y), Offset(ax, (y + 3).clamp(0, size.height)), a);
        }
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

      double gxOf(int gx) => (gx - viewX) * cell;
      double gyOf(int gy) => (gy - viewY) * cellY;

      switch (shapeTool) {
        case PaintTool.line:
          // 预览用逐格方块模拟，保证和最终 Bresenham 结果视觉一致。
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
      old.shapeStart != shapeStart ||
      old.shapeEnd != shapeEnd ||
      old.shapeTool != shapeTool ||
      old.mirrorAxisX != mirrorAxisX;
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
