/// 皮肤 UV 布局的**唯一真源**：块的起点表 + 「块 → 六面矩形」的推导公式。
///
/// 以前这套东西存在三份：`pixel_skin_painter.dart` 里 `_OuterFaces` 的
/// topX/frontX/leftX/backX/sideY、`ui/skin_uv_faces.dart` 的 `_facesOf`、
/// `launcher/skin_turnaround.dart` 的 `_faceRect`。三份只要有一份改错，就会出现
/// 「3D 拾取点到的面」和「画笔画到的面」不是同一块的事故（之前踩过一次
/// 帽前/帽侧标签对调）。
///
/// 现在：块起点表在这里，[skinFaceRectOf] 是唯一一份公式，其余全部调用它。
///
/// 标准 1.8 布局（块起点 (x,y)、宽 w、深 d、高 h）：
///   顶 (x+d, y, w, d)      底 (x+d+w, y, w, d)
///   右 (x, y+d, d, h)      前 (x+d, y+d, w, h)
///   左 (x+d+w, y+d, d, h)  后 (x+2d+w, y+d, w, h)
library;

/// 一个盒子的六个面。顺序固定，界面标签、日志、审查路径都按这套名字走。
enum SkinFace { top, bottom, right, front, left, back }

extension SkinFaceWire on SkinFace {
  /// 线名（JSON / 缺陷路径 / UI 标签表用的字符串）。
  String get wire => name;

  static SkinFace? parse(String s) {
    for (final f in SkinFace.values) {
      if (f.name == s) return f;
    }
    return null;
  }
}

/// 部位 id，固定六个。
const List<String> kSkinParts = [
  'head',
  'body',
  'rightArm',
  'leftArm',
  'rightLeg',
  'leftLeg',
];

/// **内层**（base 层）各部位的块起点：`[x, y, w, d, h]`。
///
/// 有了这张表才能把「内层同一面」逐格搬到外层上——这是 panel 造型能保留
/// 配色分区的前提。标准 1.8 布局里 overlay 恰好在内层的右下侧固定偏移处，
/// 六面尺寸一一对应。
const Map<String, List<int>> kBaseBlocks = {
  'head': [0, 0, 8, 8, 8],
  'body': [16, 16, 8, 4, 12],
  'rightArm': [40, 16, 4, 4, 12],
  'leftArm': [32, 48, 4, 4, 12],
  'rightLeg': [0, 16, 4, 4, 12],
  'leftLeg': [16, 48, 4, 4, 12],
};

/// **外层**（overlay 层，帽子 / 外套 / 外袖 / 外裤）各部位的块起点。
const Map<String, List<int>> kOuterBlocks = {
  'head': [32, 0, 8, 8, 8],
  'body': [16, 32, 8, 4, 12],
  'rightArm': [40, 32, 4, 4, 12],
  'leftArm': [48, 48, 4, 4, 12],
  'rightLeg': [0, 32, 4, 4, 12],
  'leftLeg': [0, 48, 4, 4, 12],
};

/// 块 → 六个面矩形。**全项目唯一一份推导**，别再复制第四份。
({int x, int y, int w, int h}) skinFaceRectOf(
  int x,
  int y,
  int w,
  int d,
  int h,
  SkinFace face,
) {
  switch (face) {
    case SkinFace.top:
      return (x: x + d, y: y, w: w, h: d);
    case SkinFace.bottom:
      return (x: x + d + w, y: y, w: w, h: d);
    case SkinFace.right:
      return (x: x, y: y + d, w: d, h: h);
    case SkinFace.front:
      return (x: x + d, y: y + d, w: w, h: h);
    case SkinFace.left:
      return (x: x + d + w, y: y + d, w: d, h: h);
    case SkinFace.back:
      return (x: x + 2 * d + w, y: y + d, w: w, h: h);
  }
}

/// 按部位取某个面的矩形。[outer] 决定查内层还是外层块表。
///
/// 未知部位直接抛错：部位 id 只应是 [kSkinParts] 里那六个，静默返回空矩形
/// 会让调用方把整张图当空白，比崩更难查。
({int x, int y, int w, int h}) skinFaceRect(
  String part,
  SkinFace face, {
  bool outer = false,
}) {
  final v = (outer ? kOuterBlocks : kBaseBlocks)[part];
  if (v == null) {
    throw ArgumentError.value(part, 'part', '未知部位（应为 $kSkinParts）');
  }
  return skinFaceRectOf(v[0], v[1], v[2], v[3], v[4], face);
}
