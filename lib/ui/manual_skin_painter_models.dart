part of 'manual_skin_painter_page.dart';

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
