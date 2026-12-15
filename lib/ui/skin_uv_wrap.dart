/// 跨面续笔：把聚焦在某个 UV 面上的笔触越过面边缘后，折叠到同一个立方体的
/// 相邻面上。
///
/// ## 为什么需要
///
/// 64×64 皮肤图只是「展开图」：头/身/四肢各是一个立方体，六个面在图上被摆成
/// 一个 T 形网。聚焦「头·面」放大后往右拖，指针的网格坐标直接往右走会落到
/// 图集里紧挨着的别的矩形上（有时是同一部位的背面、有时干脆是另一个部位），
/// 与 3D 立方体的几何邻接完全无关。想画一圈腰带 / 袖口条纹，只能在六个面上
/// 各起一次笔，接缝处还容易错位一格。
///
/// 这里按 **skinview3d 真实几何** 给每个面建立「格子坐标 ↔ 立方体表面点」的
/// 映射（坐标为贴图像素单位、以立方体中心为原点再乘 2 的整数格，避免半格
/// 浮点误差），越过边缘就把点沿该边折 90° 落到邻面平面上，再反解邻面的
/// (u,v)。与 `assets/skinview3d/skinview3d.bundle.js` 的 `sV()` 生成规则逐面
/// 核对过（无头探针读出的顶点 UV 见 test/skin_uv_wrap_test.dart 的用例）。
///
/// ## 约定
///
/// 立方体尺寸 w（宽，X 轴）、d（深，Z 轴）、h（高，Y 轴）：+Z 是正面，+Y 是顶。
/// 六个面的 (u,v) 朝向与 [kAllSkinFaces] 的矩形一一对应：
/// - front：u→+X，v→−Y；back：u→−X，v→−Y；
/// - left（+X 面）：u→−Z，v→−Y；right（−X 面）：u→+Z，v→−Y；
/// - top（+Y 面）/ bottom（−Y 面）：u→+X，v→+Z。
library;

import 'uv_paint_ops.dart' show UvRect;
import 'skin_uv_faces.dart';
import '../launcher/pixel_skin_painter.dart' show kBaseBlocks, kOuterBlocks;

class _FaceGeom {
  const _FaceGeom({
    required this.ox,
    required this.oy,
    required this.oz,
    required this.dux,
    required this.duy,
    required this.duz,
    required this.dvx,
    required this.dvy,
    required this.dvz,
    required this.nx,
    required this.ny,
    required this.nz,
    required this.w,
    required this.h,
  });

  /// 格 (0,0) 中心的立方体坐标（像素单位 ×2，整数）。
  final int ox, oy, oz;

  /// 沿 +u / +v 走一格的向量（模长 2）。
  final int dux, duy, duz;
  final int dvx, dvy, dvz;

  /// 该面向外的单位法向量（模长 1）。
  final int nx, ny, nz;

  /// 面的格宽 / 格高。
  final int w, h;
}

/// 部位 + 层级 → 六个面的几何表。
Map<String, _FaceGeom> _geomsOf(String part, bool outer) {
  final v = (outer ? kOuterBlocks : kBaseBlocks)[part];
  if (v == null) return const {};
  final w = v[2], d = v[3], h = v[4];
  return {
    // O、du、dv 的推导与 skinview3d sV() 的顶点 UV 顺序对应：
    // 正面 (8,8) 左上角对 (X=-w/2, Y=+h/2)；顶面 v=0 对 Z=-d/2（背面），
    // 底面同向；左面 u=0 对 Z=+d/2（正面），右面 u=0 对 Z=-d/2（背面）。
    'front': _FaceGeom(
      ox: -w + 1, oy: h - 1, oz: d,
      dux: 2, duy: 0, duz: 0,
      dvx: 0, dvy: -2, dvz: 0,
      nx: 0, ny: 0, nz: 1,
      w: w, h: h,
    ),
    'back': _FaceGeom(
      ox: w - 1, oy: h - 1, oz: -d,
      dux: -2, duy: 0, duz: 0,
      dvx: 0, dvy: -2, dvz: 0,
      nx: 0, ny: 0, nz: -1,
      w: w, h: h,
    ),
    'left': _FaceGeom(
      ox: w, oy: h - 1, oz: d - 1,
      dux: 0, duy: 0, duz: -2,
      dvx: 0, dvy: -2, dvz: 0,
      nx: 1, ny: 0, nz: 0,
      w: d, h: h,
    ),
    'right': _FaceGeom(
      ox: -w, oy: h - 1, oz: -d + 1,
      dux: 0, duy: 0, duz: 2,
      dvx: 0, dvy: -2, dvz: 0,
      nx: -1, ny: 0, nz: 0,
      w: d, h: h,
    ),
    'top': _FaceGeom(
      ox: -w + 1, oy: h, oz: -d + 1,
      dux: 2, duy: 0, duz: 0,
      dvx: 0, dvy: 0, dvz: 2,
      nx: 0, ny: 1, nz: 0,
      w: w, h: d,
    ),
    'bottom': _FaceGeom(
      ox: -w + 1, oy: -h, oz: -d + 1,
      dux: 2, duy: 0, duz: 0,
      dvx: 0, dvy: 0, dvz: 2,
      nx: 0, ny: -1, nz: 0,
      w: w, h: d,
    ),
  };
}

/// 按矩形反查 UV 面（聚焦区恰好等于某个面矩形时用）。
UvFace? uvFaceByRect(UvRect rect, {required bool outer}) {
  for (final f in kAllSkinFaces) {
    if (f.outer != outer) continue;
    if (f.x == rect.x && f.y == rect.y && f.w == rect.w && f.h == rect.h) {
      return f;
    }
  }
  return null;
}

UvFace _faceNamed(String part, bool outer, String face) {
  for (final f in kAllSkinFaces) {
    if (f.part == part && f.outer == outer && f.face == face) return f;
  }
  throw StateError('未知的 UV 面：$part/$face outer=$outer');
}

/// 把「按 [from] 面坐标延伸出去的格子 (rawGx, rawGy)」折叠回同一个立方体
/// 的某个面上。
///
/// [rawGx]/[rawGy] 是把 [from] 面的 (u,v) 方格直接往外数得到的全图网格坐标
/// （可以小于 0 或 ≥64）：u = rawGx - from.x，v = rawGy - from.y。落在 [from]
/// 面内时原样返回；越出边缘则按立方体几何逐边折叠到相邻面，返回目标面的
/// 全图网格坐标。极端远（超过 64 次折叠）或找不到落点时返回 null。
///
/// 结果是确定的、可逆的：同一输入恒得同一输出；指针退回原面内也回到原位。
({UvFace face, int gx, int gy})? wrapAcrossFaces(
  UvFace from,
  int rawGx,
  int rawGy,
) {
  final geoms = _geomsOf(from.part, from.outer);
  if (geoms.isEmpty) return null;
  var cur = from.face;
  var u = rawGx - from.x;
  var v = rawGy - from.y;

  for (var step = 0; step < 64; step++) {
    final g = geoms[cur];
    if (g == null) return null;
    if (u >= 0 && u < g.w && v >= 0 && v < g.h) {
      if (step == 0) return (face: from, gx: rawGx, gy: rawGy);
      final f = _faceNamed(from.part, from.outer, cur);
      return (face: f, gx: f.x + u, gy: f.y + v);
    }

    // 落在当前面平面（延伸）上的点：P = O + du*u + dv*v。
    var px = g.ox + g.dux * u + g.dvx * v;
    var py = g.oy + g.duy * u + g.dvy * v;
    var pz = g.oz + g.duz * u + g.dvz * v;

    // 选一个越界方向折叠：面外延 → 沿外延方向走到边缘的距离 e，折 90°
    // 到邻面平面上：P' = P − e·outward − e·N（法向反方向即邻面内侧）。
    int ox, oy, oz, e;
    if (u >= g.w) {
      ox = g.dux ~/ 2;
      oy = g.duy ~/ 2;
      oz = g.duz ~/ 2;
      e = 2 * u - 2 * g.w + 1;
    } else if (u < 0) {
      ox = -(g.dux ~/ 2);
      oy = -(g.duy ~/ 2);
      oz = -(g.duz ~/ 2);
      e = -2 * u - 1;
    } else if (v >= g.h) {
      ox = g.dvx ~/ 2;
      oy = g.dvy ~/ 2;
      oz = g.dvz ~/ 2;
      e = 2 * v - 2 * g.h + 1;
    } else {
      ox = -(g.dvx ~/ 2);
      oy = -(g.dvy ~/ 2);
      oz = -(g.dvz ~/ 2);
      e = -2 * v - 1;
    }
    px -= e * ox + e * g.nx;
    py -= e * oy + e * g.ny;
    pz -= e * oz + e * g.nz;

    // 折叠后的点落在哪个面上：平面条件 dot(P − O, N) == 0 唯一确定一个面。
    String? hitName;
    int hu = 0, hv = 0;
    for (final entry in geoms.entries) {
      final hg = entry.value;
      final dx = px - hg.ox, dy = py - hg.oy, dz = pz - hg.oz;
      if (dx * hg.nx + dy * hg.ny + dz * hg.nz != 0) continue;
      final nu = (dx * hg.dux + dy * hg.duy + dz * hg.duz) ~/ 4;
      final nv = (dx * hg.dvx + dy * hg.dvy + dz * hg.dvz) ~/ 4;
      hitName = entry.key;
      hu = nu;
      hv = nv;
      break;
    }
    if (hitName == null) return null;
    cur = hitName;
    u = hu;
    v = hv;
  }
  return null;
}

/// 同一部位同一层的六个面（供批量单测/几何校验用）。
List<UvFace> boxFaces(String part, {required bool outer}) =>
    kAllSkinFaces.where((f) => f.part == part && f.outer == outer).toList();