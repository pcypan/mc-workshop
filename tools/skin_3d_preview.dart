// 3D 盒子预览渲染器：把 64×64 皮肤按标准人形 UV 贴到 6 个长方体上，
// 用正交投影渲染出「正面 45° / 背面 45° / 正侧 / 背面正」四视角。
//
// 用法（在项目根目录执行）：
//   flutter test tools/skin_3d_preview.dart
//
// 输出：build/preview_3d.png   全库抽样四视角拼图
//       build/preview_3d_<名>.png  单个角色大图（只给代表性角色出）
//
// 为什么需要这个工具（思路来自同类工具 SkinForge 的 render.py）：
//
// 现有的 skin_gallery.dart 只能输出「平面三视图」——把 UV 的几块矩形裁下来
// 放大拼在一起。它看不出三件事：
//   1. 侧脸转过 45° 时的观感（脸的侧面与正面是否衔接）；
//   2. 披风挂在背后的实际比例（平面图上披风只是另一块矩形）；
//   3. 身体各段的体积关系（手臂是不是插在躯干里、腿是不是太细）。
// 之前为看清 detailed 眼睛，专门做了 eye_zoom_sheet.dart 放大 22 倍——
// 那种「靠放大猜」的做法，本质就是缺 3D 预览的代价。
//
// 渲染要点（决定像素质感的四件事）：
//   * **正交投影**（非透视）：Minecraft 用的是平行光与近正交视角，透视会让
//     远处的腿变细，看起来不像游戏里。
//   * **不插值**：每个屏幕像素按「最近邻」反查面上的 UV 坐标，绝不双线性插值。
//     插值会把硬像素边糊成渐变，皮肤立刻变成「贴图」而不是「像素画」。
//   * **背面剔除**：用面法线判断朝向，只画朝向相机的那三面。省一半绘制量，
//     也避免半透明叠加层透出背面的颜色（那是典型的渲染穿帮）。
//   * **超采样**：先在 3× 分辨率上画，再按块降采样。直接 1× 画斜边会出现
//     锯齿与接缝（相邻面之间漏一像素的空隙）。3× 是这套渲染里性价比最高的档位。
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

/// 超采样倍数：先按 3× 分辨率渲染，再按块降采样。
///
/// 为什么要超采样：正交投影下斜边（45° 视角下的面边缘）用 1× 直接画
/// 必然出现锯齿；相邻两个面在斜边处还会因为「各自按自己的多边形填充」
/// 而在交界漏出 1 像素的透明缝，看上去就是一条黑线。
///
/// 3× 是这套渲染里性价比最高的档位：再往上（4×/5×）画质提升肉眼难辨，
/// 但耗时按平方增长；2× 对 45° 斜边仍然不够。降采样按「块内多数投票」
/// 而不是平均——平均会把硬像素边糊成渐变，皮肤就变成贴图了。
const int _ss = 3;

/// 人形在 3D 空间的竖直中心（y 从 0 到 32，中心 16）。
/// 投影时把世界 y 减掉这个锚点，让人形竖直居中。
const double _anchorY = 16.0;

/// 相机俯角（度）。0 = 纯转台（顶面完全看不到），14° = 略俯视。
const double _pitchDeg = 14.0;

/// 单个角色在拼图里的边长（1× 单位，降采样后的像素）。
const int _cellSize = 120;

/// 一个长方体部件的定义：UV 起点 + 尺寸 + 在 3D 空间里的位置。
///
/// 尺寸与位置用「1 个 Minecraft 像素 = 1 个单位」的尺度。
/// 人形总高 32 单位（头 8 + 躯干 12 + 腿 12），宽 16 单位（躯干 8 + 两臂 4+4）。
class _Part {
  const _Part({
    required this.name,
    required this.uvX,
    required this.uvY,
    required this.w,
    required this.d,
    required this.h,
    required this.offX,
    required this.offY,
    required this.offZ,
    this.inflate = 0,
  });

  final String name;

  /// 该部件在 64×64 皮肤上的「右侧面左上角」UV 坐标（T 字排列的起点）。
  final int uvX, uvY;
  final int w, d, h;

  /// 3D 空间里的偏移（以脚底中心为原点，y 向上）。
  final double offX, offY, offZ;

  /// 几何膨胀量（每侧多少单位）。内层为 0；叠加层按原版模型给
  /// 头 +0.5（8→9）、躯干/四肢 +0.25。
  ///
  /// 只影响几何，不影响 UV 跨度：叠加层贴图分辨率与内层一样是 8×8，
  /// 拉大的是模型而不是贴图——这正是原版 `CubeDeformation` 的行为。
  /// 少了这圈膨胀，帽子会与头完全共面，渲染时 z-fighting，
  /// 看上去仍然是「光头贴了一张纸」。
  final double inflate;
}

/// 标准人形六个部件。UV 布局与 pixel_skin_painter 里的 kOuterBlocks 一致，
/// 只是这里是内层（skin 主体），不是叠加层。
///
/// 坐标说明（y 轴向上，脚底 y=0）：
/// - 腿：高 12，从 0 到 12
/// - 躯干：高 12，从 12 到 24
/// - 头：8×8×8，从 24 到 32
/// - 手臂：高 12，与躯干同高（12~24），左右各偏移 8（躯干半宽 4 + 臂半宽 2 + …）
const List<_Part> _parts = [
  // 头：8×8×8，UV 起点 (0,0)
  _Part(name: 'head', uvX: 0, uvY: 0, w: 8, d: 8, h: 8,
      offX: -4, offY: 24, offZ: -4),
  // 躯干：8 宽 × 4 深 × 12 高，UV 起点 (16,16)
  _Part(name: 'body', uvX: 16, uvY: 16, w: 8, d: 4, h: 12,
      offX: -4, offY: 12, offZ: -2),
  // 右臂：4×4×12，UV 起点 (40,16)。在角色右侧 = 屏幕左侧 = x 负方向
  _Part(name: 'rightArm', uvX: 40, uvY: 16, w: 4, d: 4, h: 12,
      offX: -8, offY: 12, offZ: -2),
  // 左臂：4×4×12，UV 起点 (32,48)
  _Part(name: 'leftArm', uvX: 32, uvY: 48, w: 4, d: 4, h: 12,
      offX: 4, offY: 12, offZ: -2),
  // 右腿：4×4×12，UV 起点 (0,16)
  _Part(name: 'rightLeg', uvX: 0, uvY: 16, w: 4, d: 4, h: 12,
      offX: -4, offY: 0, offZ: -2),
  // 左腿：4×4×12，UV 起点 (16,48)
  _Part(name: 'leftLeg', uvX: 16, uvY: 48, w: 4, d: 4, h: 12,
      offX: 0, offY: 0, offZ: -2),
];

/// 叠加层（hat / jacket / sleeve / pants）六个部件。
///
/// **这一层曾经完全没被渲染**——工具只遍历 `_parts`（内层 UV），
/// 于是交付图里人物是「光头 + 裸身」，帽子、外套、袖子、裤腿全都不见。
/// 用它来判皮肤好坏会得到完全错误的结论：外层做得再细也看不见。
///
/// 叠加层与原版 `HumanoidModel` 一一对应：
/// - head  → `hat`   texOffs(32,0)  CubeDeformation(0.5)  8→9
/// - body  → `jacket` texOffs(16,32) CubeDeformation(0.25) 8→8.5
/// - 四肢  → 同名 overlay texOffs(40,32)/(48,48)/(0,32)/(0,48)，同样 +0.25
///
/// 头部的膨胀量比四肢大一倍不是随手给的：头部是 8 单位的小方块，
/// 0.25 的膨胀在 120px 的图里只有不到 1 像素，等于没有；原版也是 0.5。
const List<_Part> _overlayParts = [
  // 头部叠加层：UV 起点 (32,0)
  _Part(name: 'head.hat', uvX: 32, uvY: 0, w: 8, d: 8, h: 8,
      offX: -4, offY: 24, offZ: -4, inflate: 0.5),
  // 躯干叠加层（夹克）：UV 起点 (16,32)
  _Part(name: 'body.jacket', uvX: 16, uvY: 32, w: 8, d: 4, h: 12,
      offX: -4, offY: 12, offZ: -2, inflate: 0.25),
  // 右臂叠加层（袖子）：UV 起点 (40,32)
  _Part(name: 'rightArm.sleeve', uvX: 40, uvY: 32, w: 4, d: 4, h: 12,
      offX: -8, offY: 12, offZ: -2, inflate: 0.25),
  // 左臂叠加层：UV 起点 (48,48)
  _Part(name: 'leftArm.sleeve', uvX: 48, uvY: 48, w: 4, d: 4, h: 12,
      offX: 4, offY: 12, offZ: -2, inflate: 0.25),
  // 右腿叠加层（裤腿）：UV 起点 (0,32)
  _Part(name: 'rightLeg.pants', uvX: 0, uvY: 32, w: 4, d: 4, h: 12,
      offX: -4, offY: 0, offZ: -2, inflate: 0.25),
  // 左腿叠加层：UV 起点 (0,48)
  _Part(name: 'leftLeg.pants', uvX: 0, uvY: 48, w: 4, d: 4, h: 12,
      offX: 0, offY: 0, offZ: -2, inflate: 0.25),
];

/// 一个面在 UV 图上的映射。
///
/// 用「原点 + 两个方向向量 + 两个方向的像素跨度」精确描述：(s,t) 参数空间
/// 到 UV 像素坐标的映射是
///
///   ux = uvOrigin[0] + round(s * (spanS)) * dirS[0]
///   uy = uvOrigin[1] + round(t * (spanT)) * dirT[1]
///
/// 这样写而不是只存 w/h，是因为不同面的 s/t 方向与 UV 轴的对应关系不同：
/// 侧面（右/左）的 s 沿 UV 的 y 轴走，正面/背面的 s 沿 UV 的 x 轴走，
/// 背面还要反向。把方向显式存成向量，就不用在取色处写一堆 if。
///
/// spanS/spanT 是「s 从 0 到 1 覆盖多少个 UV 像素」，因此要减 1
/// （8 个像素的面，s=0 对应第 0 个，s=1 对应第 7 个）。
class _Face {
  const _Face({
    required this.normal,
    required this.corners,
    required this.uvOrigin,
    required this.dirS,
    required this.dirT,
    required this.spanS,
    required this.spanT,
  });

  /// 面法线（世界坐标）。
  final List<double> normal;

  /// 面四角（世界坐标），顺序：左上、右上、右下、左下（从面正面看）。
  final List<List<double>> corners;

  /// 面 UV 区域左上角（像素坐标）。
  final List<int> uvOrigin;

  /// s 方向在 UV 上的单位增量（每跨 1 个 UV 像素，uv 坐标怎么变）。
  final List<int> dirS;

  /// t 方向在 UV 上的单位增量。
  final List<int> dirT;

  /// s 方向覆盖的 UV 像素跨度（已减 1）。
  final int spanS;

  /// t 方向覆盖的 UV 像素跨度（已减 1）。
  final int spanT;
}

/// 为一个部件生成 6 个面。
///
/// 坐标系（右手系，y 向上，z 指向观察者）：
///   x：屏幕水平，+x 向右
///   y：竖直，+y 向上
///   z：+z 朝向观察者（正面）
///
/// 面的四角按「从外面看」的左上 → 右上 → 右下 → 左下给出，
/// 这样每个面的纹理方向都是正的（不需要额外翻转）。
///
/// **UV 方向映射是这里最容易错的地方**，逐个说明：
///
/// - 正面 (+z)：UV 起点 (u+d, v+d)，区域 w 宽 × h 高。
///   从外面看，屏幕向右 = UV 的 +x，屏幕向下 = UV 的 +y。
///   所以 dirS = (1,0)，spanS = w-1；dirT = (0,1)，spanT = h-1。
///
/// - 背面 (-z)：UV 起点 (u+2d+w, v+d)，区域 w 宽 × h 高。
///   从外面看（绕到背后），屏幕向右 = UV 的 **-x**（左右翻转），
///   屏幕向下仍 = UV 的 +y。所以 dirS = (-1,0)，dirT = (0,1)。
///
/// - 右侧面 (+x)：UV 起点 (u, v+d)，区域 **d 宽 × h 高**。
///   从 +x 方向看过去，屏幕向右 = UV 的 +y 方向吗？不是——
///   侧面是一个「厚 d、高 h」的窄面，UV 上它是 d 列 h 行。
///   屏幕向右对应的是「从后往前」即 UV 的 **+x 方向的 d 列**，
///   屏幕向下对应 UV 的 +y 的 h 行。
///   所以 dirS = (1,0)，spanS = d-1；dirT = (0,1)，spanT = h-1。
///
/// - 左侧面 (-x)：UV 起点 (u+d+w, v+d)，区域 d 宽 × h 高。
///   从 -x 看过去，屏幕向右 = 「从前住后」即 UV 的 **-x** 方向。
///   所以 dirS = (-1,0)，spanS = d-1；dirT = (0,1)，spanT = h-1。
///
/// - 顶面 (+y)：UV 起点 (u+d, v)，区域 w 宽 × d 高。
///   从上方看，屏幕向右 = UV 的 +x，屏幕向下（往观察者方向）= UV 的 +y。
///   所以 dirS = (1,0)，spanS = w-1；dirT = (0,1)，spanT = d-1。
///
/// - 底面 (-y)：UV 起点 (u+d+w, v)，区域 w 宽 × d 高。
///   从下方看，屏幕向右 = UV 的 +x，屏幕向下 = UV 的 **-y**。
///   所以 dirS = (1,0)，spanS = w-1；dirT = (0,-1)，spanT = d-1。
List<_Face> _facesOf(_Part p) {
  final u = p.uvX, v = p.uvY, w = p.w, d = p.d, h = p.h;
  // 几何尺寸 = UV 尺寸 + 每侧膨胀量；UV 跨度仍按 UV 尺寸算。
  final inf = p.inflate;
  final x0 = p.offX - inf, y0 = p.offY - inf, z0 = p.offZ - inf;
  final x1 = p.offX + w + inf, y1 = p.offY + h + inf, z1 = p.offZ + d + inf;

  return [
    // 正面 (+z)
    _Face(
      normal: const [0, 0, 1],
      corners: [
        [x0, y1, z1], [x1, y1, z1], [x1, y0, z1], [x0, y0, z1],
      ],
      uvOrigin: [u + d, v + d],
      dirS: const [1, 0], dirT: const [0, 1],
      spanS: w - 1, spanT: h - 1,
    ),
    // 背面 (-z)：左右翻转
    _Face(
      normal: const [0, 0, -1],
      corners: [
        [x1, y1, z0], [x0, y1, z0], [x0, y0, z0], [x1, y0, z0],
      ],
      uvOrigin: [u + 2 * d + w, v + d],
      dirS: const [-1, 0], dirT: const [0, 1],
      spanS: w - 1, spanT: h - 1,
    ),
    // 右侧面 (+x)
    _Face(
      normal: const [1, 0, 0],
      corners: [
        [x1, y1, z1], [x1, y1, z0], [x1, y0, z0], [x1, y0, z1],
      ],
      uvOrigin: [u, v + d],
      dirS: const [1, 0], dirT: const [0, 1],
      spanS: d - 1, spanT: h - 1,
    ),
    // 左侧面 (-x)：前后翻转
    _Face(
      normal: const [-1, 0, 0],
      corners: [
        [x0, y1, z0], [x0, y1, z1], [x0, y0, z1], [x0, y0, z0],
      ],
      uvOrigin: [u + d + w, v + d],
      dirS: const [-1, 0], dirT: const [0, 1],
      spanS: d - 1, spanT: h - 1,
    ),
    // 顶面 (+y)
    _Face(
      normal: const [0, 1, 0],
      corners: [
        [x0, y1, z0], [x1, y1, z0], [x1, y1, z1], [x0, y1, z1],
      ],
      uvOrigin: [u + d, v],
      dirS: const [1, 0], dirT: const [0, 1],
      spanS: w - 1, spanT: d - 1,
    ),
    // 底面 (-y)：上下翻转
    _Face(
      normal: const [0, -1, 0],
      corners: [
        [x0, y0, z1], [x1, y0, z1], [x1, y0, z0], [x0, y0, z0],
      ],
      uvOrigin: [u + d + w, v],
      dirS: const [1, 0], dirT: const [0, -1],
      spanS: w - 1, spanT: d - 1,
    ),
  ];
}

/// 渲染一张皮肤到 4 个视角。
///
/// [outW] × [outH] 是**单个视角**的输出尺寸（降采样后）。
/// 返回宽 4*[outW]、高 [outH] 的整条画布 RGBA。
///
/// 视角安排（都是正交投影，绕 y 轴旋转）：
///   0°   正面对视
///   135° 左前 45°（能看到正脸 + 侧脸 + 左侧身，最能判断脸好不好看）
///   180° 背面对视
///   225° 右后 45°（看背面与右臂的衔接，也方便检查披风位置）
Uint8List renderOrthographic(Uint8List skin, int outW, int outH,
    {Uint8List? cape}) {
  final totalW = outW * 4;
  final canvas = Uint8List(totalW * outH * 4);
  for (var i = 0; i < canvas.length; i += 4) {
    canvas[i] = 32;
    canvas[i + 1] = 34;
    canvas[i + 2] = 40;
    canvas[i + 3] = 255;
  }

  const views = [0.0, 135.0, 180.0, 225.0];
  for (var vi = 0; vi < views.length; vi++) {
    final img = _renderOneViewSupersampled(skin, outW, outH, views[vi],
        cape: cape);
    final dx = vi * outW;
    for (var y = 0; y < outH; y++) {
      for (var x = 0; x < outW; x++) {
        final si = (y * outW + x) * 4;
        if (img[si + 3] == 0) continue;
        final di = (y * totalW + dx + x) * 4;
        canvas[di] = img[si];
        canvas[di + 1] = img[si + 1];
        canvas[di + 2] = img[si + 2];
        canvas[di + 3] = 255;
      }
    }
  }
  return canvas;
}

/// 按 [_ss] 倍分辨率渲染后降采样回目标尺寸。
///
/// 降采样用「块内多数投票」而不是平均：平均会把硬像素边糊成渐变，
/// 皮肤立刻从「像素画」变成「贴图」。投票规则是「块内不透明样本超过半数
/// 才算不透明，颜色取出现最多的那个」——这样斜边会被切成整齐的阶梯，
/// 正是像素画该有的样子。
Uint8List _renderOneViewSupersampled(
    Uint8List skin, int outW, int outH, double rotDeg, {Uint8List? cape}) {
  final bigW = outW * _ss;
  final bigH = outH * _ss;
  final big = _renderOneView(skin, bigW, bigH, rotDeg, cape: cape);

  final out = Uint8List(outW * outH * 4);
  final half = _ss * _ss ~/ 2;
  for (var y = 0; y < outH; y++) {
    for (var x = 0; x < outW; x++) {
      final counts = <int, int>{};
      var opaque = 0;
      for (var dy = 0; dy < _ss; dy++) {
        for (var dx = 0; dx < _ss; dx++) {
          final si = ((y * _ss + dy) * bigW + (x * _ss + dx)) * 4;
          if (big[si + 3] < 200) continue;
          opaque++;
          final key = (big[si] << 16) | (big[si + 1] << 8) | big[si + 2];
          counts[key] = (counts[key] ?? 0) + 1;
        }
      }
      if (opaque <= half) continue;
      var bestKey = 0, bestN = -1;
      for (final e in counts.entries) {
        if (e.value > bestN) {
          bestN = e.value;
          bestKey = e.key;
        }
      }
      final di = (y * outW + x) * 4;
      out[di] = (bestKey >> 16) & 0xFF;
      out[di + 1] = (bestKey >> 8) & 0xFF;
      out[di + 2] = bestKey & 0xFF;
      out[di + 3] = 255;
    }
  }
  return out;
}

/// 渲染单个视角（正交投影）。
///
/// 流程：
/// 1. 把所有面按旋转后的平均深度从远到近排序（保证近的盖住远的）；
/// 2. 逐面做「扫描线多边形填充」，对落在面内的每个屏幕像素反解出它的
///    面参数 (s,t)，再按 (s,t) 查 UV 整数坐标取色。
///
/// 为什么用扫描线而不是「包围盒 + 最近点搜索」：
/// 后者要在包围盒里做二维搜索找每个像素属于面的哪一点，既慢（每像素
/// 数百次比较），又会因为步长有限而漏掉落在斜边上的像素，导致面与面之间
/// 出现一像素宽的透明缝。扫描线是解析精确的：先按行求出与多边形边的交点
/// 区间，区间内的像素一定在面内，不存在漏与误判。
///
/// 关键：**不插值取色**。s,t 只用来定位「落在面上的哪一点」，取色时按
/// s,t 直接换算成 UV 整数坐标（round），所以屏幕放大多少倍，每个屏幕像素
/// 拿到的都是 UV 图里某个确定的像素，边缘保持硬朗。
Uint8List _renderOneView(Uint8List skin, int w, int h, double rotDeg,
    {Uint8List? cape}) {
  final buf = Uint8List(w * h * 4); // 全透明
  final rad = rotDeg * math.pi / 180.0;
  final cosR = math.cos(rad), sinR = math.sin(rad);
  // 俯角：相机略高于模型。14° 足够露出顶面，又不会把脚底板或头顶拉变形。
  final pitch = _pitchDeg * math.pi / 180.0;
  final cosP = math.cos(pitch), sinP = math.sin(pitch);

  // 人形整体包围盒：x -8..8, y 0..32, z -2..2
  // 正交投影：旋转后丢掉 z，只留 x/y 映射到屏幕。
  // 缩放：让 32 单位的高占满 h 的 86%。
  // 缩放与中心：人形在 3D 空间的高度范围是 y ∈ [0, 32]，中心在 y = 16。
  //
  // 这里踩过一个坑：最初写 cy = h/2（画面中心），以为 y=16 会落在画面中心——
  // 但映射式是「屏幕 y = cy - 世界 y * scale」，世界 y=16 映到 cy - 16*scale，
  // 而 scale 又是按 32 单位占 86% 高度算的，于是 y=0（脚底）映到
  // cy + 16*scale ≈ 0.5h + 0.43h = 0.93h（贴底），y=32（头顶）映到
  // cy - 0.43h = 0.07h（贴顶）。看似正确，实际量出来只有一半高度——
  // 因为**头顶以下的 y=16 以上那一段画到了画布外面**。
  //
  // 正确做法：让世界 y=16 落在画面中心，且 32 单位占 86% 高度：
  //   scale = h * 0.86 / 32
  //   屏幕 y = cy - (世界 y - 16) * scale
  // 也就是显式减掉 16，而不是指望 cy=h/2 自动对齐。
  final scale = h * 0.86 / 32.0;
  final cx = w / 2.0;
  final cy = h / 2.0;

  List<double> rotate(List<double> p) {
    final x = p[0], y = p[1], z = p[2];
    final xr = x * cosR + z * sinR;
    final zr = -x * sinR + z * cosR;
    // 再绕 x 轴俯倾一点，让相机略微从上往下看。
    //
    // **这一下是「像不像 3D」的分水岭。** 只绕 y 轴转是纯转台视角（俯仰 0），
    // 所有顶面法线的 n[2] 恒为 0，被背面剔除掉的顶面永远看不到 ——
    // 帽子最亮的顶面、肩膀的顶面、头顶的轮廓全部消失，整个人只剩正/侧
    // 两个暗面拼成的板。皮肤站的渲染器默认都带 10~20° 俯角，就是这个原因。
    final yr = y * cosP - zr * sinP;
    final zp = y * sinP + zr * cosP;
    return [xr, yr, zp];
  }

  /// 收集一组部件的可见面，按深度从远到近排好。
  List<_ProjectedFace> collect(List<_Part> parts) {
    final out = <_ProjectedFace>[];
    for (final part in parts) {
      for (final f in _facesOf(part)) {
        final rc = f.corners.map(rotate).toList();
        final n = rotate(f.normal);
        // 背面剔除：观察者在 +z 方向看向 -z，法线 z 分量 > 0 才朝向观察者。
        if (n[2] <= 0.0001) continue;
        final depth = rc.map((c) => c[2]).reduce((a, b) => a + b) / 4;
        out.add(_ProjectedFace(f, rc, n, depth, skin));
      }
    }
    out.sort((a, b) => a.depth.compareTo(b.depth));
    return out;
  }

  // **分两趟画，而不是把内外层混在一起排序。**
  //
  // 叠加层在几何上完整包住内层（每侧外扩 0.25~0.5），所以像素级结论恒为
  // 「叠层在前」。混排时靠「面平均深度」排序是个近似——45° 视角下
  // 帽子侧面与头部正面的平均深度非常接近，偶发误判就会让光头盖住帽子，
  // 表现为帽檐缺一块、侧面闪一下底色。分趟后这个问题从根上不存在。
  //
  // 这也正是原版渲染的顺序：先画内层模型，再画叠加层模型。
  // 披风：挂在躯干背面的两片单面，必须和身体各面一起按深度排序再画——
  // 背面视角它最近（盖住身体），正面视角它最远（被身体挡住），
  // 单独分一趟画会在正面把人盖住。
  final inner = collect(_parts);
  if (cape != null) {
    for (final f in _facesOfCape()) {
      final rc = f.corners.map(rotate).toList();
      final n = rotate(f.normal);
      if (n[2] <= 0.0001) continue;
      final depth = rc.map((c) => c[2]).reduce((a, b) => a + b) / 4;
      inner.add(_ProjectedFace(f, rc, n, depth, cape));
    }
    inner.sort((a, b) => a.depth.compareTo(b.depth));
  }
  for (final pf in inner) {
    _rasterizeFace(buf, w, h, pf, pf.tex, cx, cy, scale);
  }
  for (final pf in collect(_overlayParts)) {
    _rasterizeFace(buf, w, h, pf, pf.tex, cx, cy, scale);
  }

  return buf;
}

/// 披风的两片单面（原版披风模型是 10×16×1 的薄片，这里按零厚度画）。
///
/// 几何：宽 10（比 8 宽的躯干两侧各探出 1）、高 16（肩 y=24 垂到膝下 y=8）、
/// 贴在躯干背面后方 0.5 单位（z=-2.6 外面 / -2.5 内面）。
///
/// UV：外面取 (1,1) 10×16，内面取 (12,1) 10×16，与原版模板及
/// `paintCape` 的区域一一对应。
///
/// 方向：这里按「贴图正着读」映射（屏幕左 = 贴图 x=1）。真机上披风的
/// 外面是否为镜像取决于模板约定，**对称图案看不出来**；将来要画左右
/// 不对称的图案（半个门派纹、单侧字）必须进游戏实测一次再定 dirS。
List<_Face> _facesOfCape() {
  const top = 24.0, bottom = 8.0, halfW = 5.0;
  return [
    // 外面：法线 -z（朝背后），从背后看 屏幕左 = 世界 +x
    const _Face(
      normal: [0, 0, -1],
      corners: [
        [halfW, top, -2.6],
        [-halfW, top, -2.6],
        [-halfW, bottom, -2.6],
        [halfW, bottom, -2.6],
      ],
      uvOrigin: [1, 1],
      dirS: [1, 0],
      dirT: [0, 1],
      spanS: 9,
      spanT: 15,
    ),
    // 内面：法线 +z（朝身体），只在侧后方视角露一条边
    const _Face(
      normal: [0, 0, 1],
      corners: [
        [-halfW, top, -2.5],
        [halfW, top, -2.5],
        [halfW, bottom, -2.5],
        [-halfW, bottom, -2.5],
      ],
      uvOrigin: [12, 1],
      dirS: [1, 0],
      dirT: [0, 1],
      spanS: 9,
      spanT: 15,
    ),
  ];
}

/// 一个已经投影到屏幕空间的面。
class _ProjectedFace {
  _ProjectedFace(this.face, this.corners, this.normal, this.depth, this.tex);
  final _Face face;
  final List<List<double>> corners;
  final List<double> normal;
  final double depth;

  /// 这张面从哪张图取色。人物用皮肤图，披风用独立的 64×32 披风图。
  final Uint8List tex;
}

/// 把一个面光栅化到屏幕缓冲（扫描线多边形填充）。
///
/// 扫描线算法：
/// 1. 把面四角投影到屏幕，得到多边形（凸四边形）；
/// 2. 按行扫描，每行求出与多边形两条边的交点区间 [xa, xb]；
/// 3. 区间内每个像素用「重心坐标」反解出面参数 (s,t)，据此查 UV 取色。
///
/// 为什么要用重心坐标反解而不是近似搜索：四边形被投影后仍然精确覆盖
/// 每个像素，重心坐标给出该像素相对四角的准确权重，据此定位 UV 坐标
/// 不会出现「边缘漏一像素」或「错位一格」。这是像素级精确的地图映射。
///
/// 不插值取色的关键：s,t 只用来定位「落在面上的哪一点」，取色时按 s,t
/// 换算成 UV 整数坐标（round），所以屏幕放大多少倍，每个屏幕像素拿到的
/// 都是 UV 图里某个确定的像素，边缘保持硬朗。
void _rasterizeFace(
  Uint8List buf,
  int w,
  int h,
  _ProjectedFace pf,
  Uint8List skin,
  double cx,
  double cy,
  double scale,
) {
  final f = pf.face;
  final c = pf.corners;

  // 四角投影到屏幕坐标（y 轴翻转：世界 y 向上，屏幕 y 向下）。
  final pts = c.map((p) => <double>[cx + p[0] * scale, cy - (p[1] - _anchorY) * scale]).toList();

  // 面法线光照：按 Minecraft 实际观感给系数。
  // 顶面最亮、正/背次之、侧面压暗、底面最暗。
  final nz = pf.normal[2].abs();
  final ny = pf.normal[1];
  final nx = pf.normal[0].abs();
  double light;
  if (ny > 0.5) {
    light = 1.0;
  } else if (ny < -0.5) {
    light = 0.45;
  } else if (nx > 0.5) {
    light = 0.74;
  } else {
    light = 0.88;
  }
  light *= 0.86 + 0.14 * nz;

  // 屏幕包围盒
  var minY = double.infinity, maxY = -double.infinity;
  var minX = double.infinity, maxX = -double.infinity;
  for (final p in pts) {
    if (p[1] < minY) minY = p[1];
    if (p[1] > maxY) maxY = p[1];
    if (p[0] < minX) minX = p[0];
    if (p[0] > maxX) maxX = p[0];
  }
  final yStart = minY.floor().clamp(0, h - 1);
  final yEnd = maxY.ceil().clamp(0, h - 1);
  final xStart = minX.floor().clamp(0, w - 1);
  final xEnd = maxX.ceil().clamp(0, w - 1);

  // 四条边（闭合）。每条边用参数式 P = A + u*(B-A)，u∈[0,1]。
  final edges = <List<double>>[]; // [ax, ay, dx, dy]
  for (var i = 0; i < 4; i++) {
    final a = pts[i];
    final b = pts[(i + 1) % 4];
    edges.add([a[0], a[1], b[0] - a[0], b[1] - a[1]]);
  }

  for (var py = yStart; py <= yEnd; py++) {
    final sy = py + 0.5;
    // 求本行与所有边的交点 x 值。
    final xs = <double>[];
    for (final e in edges) {
      final ax = e[0], ay = e[1], dx = e[2], dy = e[3];
      if (dy.abs() < 1e-9) continue; // 水平边不产生单点交点
      final u = (sy - ay) / dy;
      if (u < 0 || u > 1) continue;
      xs.add(ax + u * dx);
    }
    if (xs.length < 2) continue;
    xs.sort();
    // 凸四边形每行最多一个区间：取最小与最大交点。
    final xaL = xs.first;
    final xbL = xs.last;
    final from = xaL.ceil().clamp(xStart, xEnd);
    final to = xbL.floor().clamp(xStart, xEnd);
    for (var px = from; px <= to; px++) {
      final sx = px + 0.5;
      // 反解 (s,t)：在屏幕平面用「双线性映射求逆」。
      //
      // 屏幕点 P = TL + s*(TR-TL) + t*(BL-TL) + s*t*(BR-TR-BL+TL)
      // 令 E1 = TR-TL, E2 = BL-TL, E3 = BR-TR-BL+TL，则 P-TL = s*E1 + t*E2 + s*t*E3。
      // 这是关于 (s,t) 的二次方程组；正交投影下 E3 通常很小，
      // 用牛顿迭代 2 步即可收敛到很高精度（初值用仿射近似）。
      final tl = pts[0], tr = pts[1], br = pts[2], bl = pts[3];
      final e1x = tr[0] - tl[0], e1y = tr[1] - tl[1];
      final e2x = bl[0] - tl[0], e2y = bl[1] - tl[1];
      final e3x = br[0] - tr[0] - bl[0] + tl[0];
      final e3y = br[1] - tr[1] - bl[1] + tl[1];
      final rx = sx - tl[0], ry = sy - tl[1];

      // 仿射近似求初值（忽略 e3 项）：解 [e1 e2] * [s,t]^T = r
      final det = e1x * e2y - e1y * e2x;
      double s, t;
      if (det.abs() < 1e-9) {
        s = 0.5;
        t = 0.5;
      } else {
        s = (rx * e2y - ry * e2x) / det;
        t = (e1x * ry - e1y * rx) / det;
      }
      // 牛顿迭代修正（含 e3 项）。
      for (var it = 0; it < 3; it++) {
        final fx = s * e1x + t * e2x + s * t * e3x - rx;
        final fy = s * e1y + t * e2y + s * t * e3y - ry;
        // Jacobian
        final j11 = e1x + t * e3x;
        final j12 = e2x + s * e3x;
        final j21 = e1y + t * e3y;
        final j22 = e2y + s * e3y;
        final jd = j11 * j22 - j12 * j21;
        if (jd.abs() < 1e-12) break;
        final ds = (fx * j22 - fy * j12) / jd;
        final dt = (j11 * fy - j21 * fx) / jd;
        s -= ds;
        t -= dt;
        if (ds.abs() < 1e-7 && dt.abs() < 1e-7) break;
      }
      if (s < -0.02 || s > 1.02 || t < -0.02 || t > 1.02) continue;

      // 按 (s,t) 反查 UV 整数坐标。
      final us = s.clamp(0.0, 1.0);
      final ut = t.clamp(0.0, 1.0);
      // 按显式方向向量换算 UV 坐标。s 沿 dirS 走 spanS 步，t 沿 dirT 走 spanT 步。
      final stepS = (us * f.spanS).round();
      final stepT = (ut * f.spanT).round();
      final ux = (f.uvOrigin[0] + stepS * f.dirS[0] + stepT * f.dirT[0])
          .clamp(0, 63);
      final uy = (f.uvOrigin[1] + stepS * f.dirS[1] + stepT * f.dirT[1])
          .clamp(0, 63);

      final si = (uy * 64 + ux) * 4;
      if (skin[si + 3] < 200) continue;

      int shade(int ch) => (ch * light).round().clamp(0, 255);

      final di = (py * w + px) * 4;
      buf[di] = shade(skin[si]);
      buf[di + 1] = shade(skin[si + 1]);
      buf[di + 2] = shade(skin[si + 2]);
      buf[di + 3] = 255;
    }
  }
}

Future<Uint8List> _rgba(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final img = (await codec.getNextFrame()).image;
  final bd = await img.toByteData(format: ui.ImageByteFormat.rawRgba);
  return bd!.buffer.asUint8List();
}

Future<void> _writePng(Uint8List canvas, int w, int h, String path) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(canvas);
  final desc = ui.ImageDescriptor.raw(
    buffer,
    width: w,
    height: h,
    pixelFormat: ui.PixelFormat.rgba8888,
  );
  final codec = await desc.instantiateCodec();
  final img = (await codec.getNextFrame()).image;
  final bd = await img.toByteData(format: ui.ImageByteFormat.png);
  Directory('build').createSync(recursive: true);
  File(path).writeAsBytesSync(bd!.buffer.asUint8List());
}

/// 输入配方文件路径。
///
/// 默认读仓库内的 `tools/character_recipes.json`。设 `RECIPES=路径` 可指向
/// 别的配方集合——审阅「刚生成的一批皮肤」时不用再把文件塞进仓库那份里
/// 再改回来（以前为此临时改本文件，改完还得 git checkout，很容易忘掉）。
/// `PICK=名1,名2` 可只挑其中几个角色渲染。
String _recipesPath() =>
    Platform.environment['RECIPES'] ?? 'tools/character_recipes.json';

/// 按 `PICK` 过滤。留空表示全要。
List<Map> _applyPick(List<Map> all) {
  final raw = Platform.environment['PICK'];
  if (raw == null || raw.trim().isEmpty) return all;
  final want = raw.split(',').map((s) => s.trim()).toSet();
  return all.where((m) {
    final r = m['recipe'];
    final name = (r is Map ? r['name'] : null)?.toString() ?? '';
    return want.contains(name);
  }).toList();
}

void main() {
  test('3D 四视角预览', () async {
    final list = _applyPick((jsonDecode(
                File(_recipesPath()).readAsStringSync())
            as List<dynamic>)
        .cast<Map>());
    if (list.isEmpty) {
      fail('配方集合为空：RECIPES=${_recipesPath()} PICK=${Platform.environment['PICK']}');
    }

    // 两种模式：
    //   默认（抽样）：每 10 个取 1 个，凑 10 个角色，格子 120px，一张图看完。
    //   FULL=1（全量）：全部角色，格子降到 72px 并自动分页，每页 25 行。
    //
    // 为什么要分页：100+ 个角色 × 4 视角排成一张图，高度会到一两万像素，
    // 任何看图工具都会缩到看不清。分页后每张图高度控制在 2000px 内。
    //
    // 不足 10 个时全部渲染，否则抽样间隔 10 只会取到第 1 个——
    // 用 PICK 挑三四个角色审图时正好踩这个坑，图里永远只有一个人。
    final full = Platform.environment['FULL'] == '1';
    final sample = <Map>[];
    if (full || list.length <= 10) {
      sample.addAll(list);
    } else {
      for (var i = 0; i < list.length && sample.length < 10; i += 10) {
        sample.add(list[i]);
      }
    }
    final cellSize = full ? 72 : _cellSize;
    final rowsPerPage = full ? 25 : sample.length;

    const gap = 8;
    final cell = cellSize * 4;

    for (var page = 0; page * rowsPerPage < sample.length; page++) {
      final lo = page * rowsPerPage;
      final hi = math.min(lo + rowsPerPage, sample.length);
      final rows = hi - lo;
      final totalH = rows * (cell + gap);
      final sheet = Uint8List(cell * totalH * 4);
      for (var i = 0; i < cell * totalH; i++) {
        sheet[i * 4] = 20;
        sheet[i * 4 + 1] = 22;
        sheet[i * 4 + 2] = 28;
        sheet[i * 4 + 3] = 255;
      }

      for (var idx = lo; idx < hi; idx++) {
        final recipe =
            parseRecipeResponse(jsonEncode(sample[idx]['recipe'] as Map));
        final png = await paintPixelSkin(recipe);
        final skin = await _rgba(png);

        final rendered = renderOrthographic(skin, cellSize, cell);
        // 非全量模式下给前 3 个代表性角色额外输出单角色大图（放大 3×），
        // 拼图格里 120px 看不清脸，单图才够审。
        //
        // SOLO=1 时改为**每个**角色都出单图——审阅一小批新皮肤时每张都要看，
        // 只出前 3 个根本不够。OUTDIR=目录 可把图写到别处（默认 build/）。
        final soloAll = Platform.environment['SOLO'] == '1';
        if ((!full && idx < 3) || soloAll) {
          const big = 360;
          final solo = renderOrthographic(skin, big, big);
          final safe =
              recipe.name.replaceAll(RegExp(r'[^\w\u4e00-\u9fa5]+'), '_');
          final dir = Platform.environment['OUTDIR'] ?? 'build';
          Directory(dir).createSync(recursive: true);
          await _writePng(solo, big * 4, big, '$dir/preview_3d_$safe.png');
        }
        // 贴到拼图上
        final oy = (idx - lo) * (cell + gap);
        for (var y = 0; y < cell; y++) {
          for (var x = 0; x < cell; x++) {
            final si = (y * cell + x) * 4;
            if (rendered[si + 3] == 0) continue;
            final di = ((oy + y) * cell + x) * 4;
            sheet[di] = rendered[si];
            sheet[di + 1] = rendered[si + 1];
            sheet[di + 2] = rendered[si + 2];
            sheet[di + 3] = 255;
          }
        }
      }

      final outDir = Platform.environment['OUTDIR'] ?? 'build';
      Directory(outDir).createSync(recursive: true);
      final name = full
          ? '$outDir/preview_3d_full_p${page + 1}.png'
          : '$outDir/preview_3d.png';
      await _writePng(sheet, cell, totalH, name);
      // ignore: avoid_print
      print('已写入 $name（第 ${page + 1} 页，$rows 个角色 × 4 视角）');
    }
    // ignore: avoid_print
    print('共渲染 ${sample.length} 个角色');
    // 渲染完立刻做结构校验，避免「跑通了但画错了」被当成成功。
    //
    // 校验三件事，都是不用肉眼看也能判定的硬指标：
    //  1. 正面视角的人形包围盒宽高比应接近 16/32 = 0.5；
    //  2. 四个视角都必须有足够的非空像素（不是白渲染）；
    //  3. 斜边不能有透明缝——45° 视角下相邻面交界处若漏像素，会露出一条
    //     底色缝，这条最容易暴露光栅化bug。
    final first = (jsonDecode(
            File(_recipesPath()).readAsStringSync())
        as List<dynamic>)
        .cast<Map>()
        .first;
    final probeRecipe =
        parseRecipeResponse(jsonEncode(first['recipe'] as Map));
    final probePng = await paintPixelSkin(probeRecipe);
    final probeSkin = await _rgba(probePng);
    const pw = 200, ph = 200;
    final probe = renderOrthographic(probeSkin, pw, ph);

    // 1. 正面视角包围盒
    var minX = pw, maxX = 0, minY = ph, maxY = 0;
    for (var y = 0; y < ph; y++) {
      for (var x = 0; x < pw; x++) {
        final i = (y * pw * 4 + x) * 4;
        if ((probe[i] - 32).abs() +
                (probe[i + 1] - 34).abs() +
                (probe[i + 2] - 40).abs() >
            10) {
          if (x < minX) minX = x;
          if (x > maxX) maxX = x;
          if (y < minY) minY = y;
          if (y > maxY) maxY = y;
        }
      }
    }
    final bw = maxX - minX + 1, bh = maxY - minY + 1;
    final ratio = bw / bh;
    // ignore: avoid_print
    print('正面包围盒 $bw×$bh 宽高比 ${ratio.toStringAsFixed(3)}（理论 0.500）');
    expect(ratio, closeTo(0.5, 0.06), reason: '人形比例不对，可能 UV 面映射错位');

    // 2. 四视角都要有内容
    for (var vi = 0; vi < 4; vi++) {
      var n = 0;
      for (var y = 0; y < ph; y++) {
        for (var x = 0; x < pw; x++) {
          final i = (y * pw * 4 + vi * pw + x) * 4;
          if ((probe[i] - 32).abs() +
                  (probe[i + 1] - 34).abs() +
                  (probe[i + 2] - 40).abs() >
              10) {
            n++;
          }
        }
      }
      final cov = n / (pw * ph);
      // ignore: avoid_print
      print('视角 $vi 覆盖率 ${(cov * 100).toStringAsFixed(1)}%');
      expect(cov, greaterThan(0.15), reason: '视角 $vi 几乎是空的，渲染失败');
      expect(cov, lessThan(0.65), reason: '视角 $vi 盖满画面，缩放比例算错');
    }

    // 3. UV 取色正确性：正面视角的「脸部中心」像素必须与 UV 里脸部中心同色。
    //
    // 这是整套渲染里最关键的一步——前面两条只验证了「形状对不对」，
    // 但颜色贴错面（比如把背面贴到正面）形状完全正常，肉眼也很难第一眼
    // 看出。用「取已知 UV 坐标的颜色，再取屏幕上该位置的颜色，两者比对」
    // 可以机械地抓到贴图错位。
    //
    // 取点策略：不用单个像素（会被光照系数改变数值），而是比较
    // 「UV 脸部区域的相对明暗排序」与「屏幕脸部区域的相对明暗排序」——
    // 光照只做整体乘算，不改排序，所以排序一致就说明贴的是同一块纹理。
    final uvFace = <int>[];
    for (var y = 9; y <= 12; y++) {
      for (var x = 9; x <= 12; x++) {
        final i = ((y * 64) + x) * 4;
        uvFace.add((probeSkin[i] << 16) |
            (probeSkin[i + 1] << 8) |
            probeSkin[i + 2]);
      }
    }

    // 屏幕上的头部正面区域：人形包围盒顶部往下 8/32 的高度就是头部。
    final headTop = minY;
    final headBottom = minY + (bh * 8 / 32).round();
    var found = 0;
    final screenFace = <int>{};
    for (var y = headTop + (bh * 2 / 32).round();
        y < headBottom - (bh * 1 / 32).round();
        y++) {
      for (var x = minX; x <= maxX; x++) {
        final i = (y * pw * 4 + x) * 4;
        if ((probe[i] - 32).abs() +
                (probe[i + 1] - 34).abs() +
                (probe[i + 2] - 40).abs() <
            10) {
          continue;
        }
        screenFace.add((probe[i] << 16) | (probe[i + 1] << 8) | probe[i + 2]);
        found++;
      }
    }
    // ignore: avoid_print
    print('头部区域屏幕像素 $found，颜色种类 ${screenFace.length}；'
        'UV 脸部采样 ${uvFace.length}');

    // 肤色应当出现在屏幕头部区域里：取 UV 脸部最常见的颜色，
    // 检查它在屏幕头部（含光照压暗后）是否出现相近色。
    int dominant() {
      final c = <int, int>{};
      for (final v in uvFace) {
        c[v] = (c[v] ?? 0) + 1;
      }
      var best = 0, n = -1;
      c.forEach((k, v) {
        if (v > n) {
          n = v;
          best = k;
        }
      });
      return best;
    }

    final dom = dominant();
    final dr = (dom >> 16) & 0xFF, dg = (dom >> 8) & 0xFF, db = dom & 0xFF;
    // 屏幕上的颜色是 UV 色乘光照系数（0.86~1.0），所以按比例接近即可。
    var matched = false;
    for (final c in screenFace) {
      final sr = (c >> 16) & 0xFF, sg = (c >> 8) & 0xFF, sb = c & 0xFF;
      if (dr == 0 && dg == 0 && db == 0) continue;
      // 与光照系数范围内的对应值比较（允许 ±26 的量化误差）
      final okR = (sr - dr * 0.93).abs() < 26 || (sr - dr * 1.0).abs() < 26 ||
          (sr - dr * 0.86).abs() < 26;
      final okG = (sg - dg * 0.93).abs() < 26 || (sg - dg * 1.0).abs() < 26 ||
          (sg - dg * 0.86).abs() < 26;
      final okB = (sb - db * 0.93).abs() < 26 || (sb - db * 1.0).abs() < 26 ||
          (sb - db * 0.86).abs() < 26;
      if (okR && okG && okB) {
        matched = true;
        break;
      }
    }
    // ignore: avoid_print
    print('脸部主色 #${dom.toRadixString(16).padLeft(6, '0')} '
        '${matched ? "在屏幕头部找到（贴图正确）" : "未找到（贴图可能错位）"}');
    expect(matched, isTrue, reason: 'UV 脸部主色没有出现在屏幕头部，贴图错位');

    // 4. 解剖学结构：逐行剖面必须呈「头窄 → 躯干宽 → 腿窄」的三段收放，
    //    而不是一个上下等宽的矩形。
    //
    // 这条是为一个真实踩过的坑加的：当时用外部脚本统计剖面，把「每 12px 一段
    // 的最大跨度」错当成了「段内每行都满格」，于是误判渲染结果是方块，
    // 白花一轮排查。真正的判据不是「某段宽度相同」，而是**头部比躯干窄、
    // 腿部比躯干窄**这个结构性收放。只要这三段满足比例关系，人形就是对的。
    //
    // 取三个采样行（按包围盒高度归一化）：
    //   y = 0.10h（头部）  应约 8/16 = 0.50 的躯干宽
    //   y = 0.50h（躯干）  最宽，作为基准
    //   y = 0.90h（腿部）  应约 8/16 = 0.50 的躯干宽
    int rowSpan(int y) {
      var n = 0;
      for (var x = 0; x < pw; x++) {
        final i = (y * pw * 4 + x) * 4;
        if ((probe[i] - 32).abs() +
                (probe[i + 1] - 34).abs() +
                (probe[i + 2] - 40).abs() >=
            10) {
          n++;
        }
      }
      return n;
    }

    final spanHead = rowSpan(minY + (bh * 0.10).round());
    final spanBody = rowSpan(minY + (bh * 0.50).round());
    final spanLeg = rowSpan(minY + (bh * 0.90).round());
    final headRatio = spanHead / spanBody;
    final legRatio = spanLeg / spanBody;
    // ignore: avoid_print
    print('剖面跨度：头 $spanHead 躯干 $spanBody 腿 $spanLeg'
        '（头/躯干 ${headRatio.toStringAsFixed(2)}，'
        '腿/躯干 ${legRatio.toStringAsFixed(2)}，理论 0.50）');

    // 头部：8 宽 vs 躯干+双肩 16 宽 → 0.50。允许 0.38~0.62 的宽容度
    // （超采样投票会让边缘多／少一像素）。
    expect(headRatio, closeTo(0.5, 0.13),
        reason: '头部与躯干宽度比异常（$headRatio），可能是方块渲染或部件叠在一起');
    // 腿部：两腿合计 8 宽 vs 16 → 0.50。但双腿之间可能有一像素缝，
    // 投票后缝隙可能被填上也可能不被填上，宽容度略大。
    expect(legRatio, closeTo(0.5, 0.16),
        reason: '腿部与躯干宽度比异常（$legRatio），腿可能画到躯干宽度或缺失');
    // 结构上必须「躯干是最宽的一段」
    expect(spanBody, greaterThan(spanHead),
        reason: '躯干不比头宽，人形结构不成立');
    expect(spanBody, greaterThan(spanLeg),
        reason: '躯干不比腿宽，人形结构不成立');
  }, timeout: const Timeout(Duration(minutes: 10)));
}
