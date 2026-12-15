/// 皮肤 UV 的「面」表：64×64 里每个盒子的六个面各自占哪块矩形。
///
/// 为什么需要它：3D 拾取回来的是纹理格坐标 (gx, gy)，但要判断「这一格属于
/// 哪个部位、哪个面」、以及拖部件时「锚点不许越出这个面」，都得有一张
/// 面 → 矩形的表。`kBaseRegions`（手绘页）只覆盖内层，外层帽子/外套那套
/// 在 `kOuterBlocks` 里，所以这里按同一套布局规则统一推一遍，两层都能查。
///
/// 布局规则（标准 1.8 皮肤，块起点 (x,y)、宽 w、深 d、高 h）：
///   顶 (x+d, y, w, d)      底 (x+d+w, y, w, d)
///   右 (x, y+d, d, h)      前 (x+d, y+d, w, h)
///   左 (x+d+w, y+d, d, h)  后 (x+2d+w, y+d, w, h)
/// 与 `pixel_skin_painter.dart` 的 `_OuterFaces` 完全同构，改一处要同步另一处。
library;

import '../launcher/pixel_skin_painter.dart' show kBaseBlocks, kOuterBlocks;
import 'uv_paint_ops.dart' show UvRect;

/// 一个 UV 面。
class UvFace {
  const UvFace({
    required this.part,
    required this.face,
    required this.x,
    required this.y,
    required this.w,
    required this.h,
    required this.outer,
  });

  /// 部位 id：head / body / rightArm / leftArm / rightLeg / leftLeg。
  final String part;

  /// 面 id：top / bottom / right / front / left / back。
  final String face;
  final int x, y, w, h;

  /// 是否外层（帽子 / 外套 / 外袖 / 外裤）。
  final bool outer;

  UvRect get rect => UvRect(x, y, w, h);

  /// 中文标签，给状态栏提示用。
  String get label {
    final p = partLabel(part);
    final f = faceLabel(face);
    return outer ? '$p外层·$f' : '$p·$f';
  }
}

const Map<String, String> _partLabels = {
  'head': '头',
  'body': '身',
  'rightArm': '右臂',
  'leftArm': '左臂',
  'rightLeg': '右腿',
  'leftLeg': '左腿',
};

const Map<String, String> _faceLabels = {
  'top': '顶',
  'bottom': '下',
  'right': '右',
  'front': '前',
  'left': '左',
  'back': '后',
};

String partLabel(String part) => _partLabels[part] ?? part;
String faceLabel(String face) => _faceLabels[face] ?? face;

/// 把一个块的六个面展开成 [UvFace]。
List<UvFace> _facesOf(MapEntry<String, List<int>> e, {required bool outer}) {
  final part = e.key;
  final v = e.value;
  final x = v[0], y = v[1], w = v[2], d = v[3], h = v[4];
  return [
    UvFace(part: part, face: 'top', x: x + d, y: y, w: w, h: d, outer: outer),
    UvFace(part: part, face: 'bottom', x: x + d + w, y: y, w: w, h: d, outer: outer),
    UvFace(part: part, face: 'right', x: x, y: y + d, w: d, h: h, outer: outer),
    UvFace(part: part, face: 'front', x: x + d, y: y + d, w: w, h: h, outer: outer),
    UvFace(part: part, face: 'left', x: x + d + w, y: y + d, w: d, h: h, outer: outer),
    UvFace(part: part, face: 'back', x: x + 2 * d + w, y: y + d, w: w, h: h, outer: outer),
  ];
}

/// 内层 + 外层全部 72 个面。
final List<UvFace> kAllSkinFaces = [
  for (final e in kBaseBlocks.entries) ..._facesOf(e, outer: false),
  for (final e in kOuterBlocks.entries) ..._facesOf(e, outer: true),
];

/// 命中格属于哪个面。
///
/// 内外层在 64×64 里占的矩形互不重叠，所以按 [outer] 过滤后查即可；
/// 不传 [outer] 时先查内层（人更容易点到内层），再查外层。
UvFace? uvFaceAt(int gx, int gy, {bool? outer}) {
  for (final f in kAllSkinFaces) {
    if (outer != null && f.outer != outer) continue;
    if (f.rect.contains(gx, gy)) return f;
  }
  if (outer == null) {
    for (final f in kAllSkinFaces) {
      if (f.rect.contains(gx, gy)) return f;
    }
  }
  return null;
}

/// 部件能不能放进这个面：整块都放得下才算放得下。
bool partFitsFace(int w, int h, UvRect face) => w <= face.w && h <= face.h;

/// 把「以落点为中心」的锚点夹进面内。
///
/// 3D 落点常常贴着面的边缘，直接 `gx - w/2` 会越界到别的部位去（比如想贴
/// 眼睛结果半个贴到头顶）。这里先居中、再整体夹回面矩形，保证整块落在
/// 同一个面上；面比部件还小时返回 null，调用方给出"请贴到对应部位"的提示。
(int, int)? anchorCenteredInFace(int gx, int gy, int w, int h, UvRect face) {
  if (!partFitsFace(w, h, face)) return null;
  final maxX = face.x + face.w - w;
  final maxY = face.y + face.h - h;
  final ax = (gx - w ~/ 2).clamp(face.x, maxX);
  final ay = (gy - h ~/ 2).clamp(face.y, maxY);
  return (ax, ay);
}