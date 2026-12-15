import 'dart:typed_data';
import 'dart:ui' show Offset, Rect, Size;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';
import 'package:mc_localizer_flutter/ui/skin_paint_3d_view.dart';
import 'package:mc_localizer_flutter/ui/skin_trace_math.dart';
import 'package:mc_localizer_flutter/ui/skin_uv_faces.dart';
import 'package:mc_localizer_flutter/ui/uv_paint_ops.dart';

void main() {
  group('UV 面表', () {
    test('标准 1.8 布局：头部六面坐标正确', () {
      final head = kAllSkinFaces.where((f) => f.part == 'head' && !f.outer);
      expect(head.length, 6);
      Rect r(String face) {
        final rect = head.firstWhere((f) => f.face == face).rect;
        return Rect.fromLTWH(rect.x.toDouble(), rect.y.toDouble(),
            rect.w.toDouble(), rect.h.toDouble());
      }
      // 头 8×8×8：顶 (8,0) 底 (16,0) 右 (0,8) 前 (8,8) 左 (16,8) 后 (24,8)
      expect(r('top'), const Rect.fromLTWH(8, 0, 8, 8));
      expect(r('bottom'), const Rect.fromLTWH(16, 0, 8, 8));
      expect(r('right'), const Rect.fromLTWH(0, 8, 8, 8));
      expect(r('front'), const Rect.fromLTWH(8, 8, 8, 8));
      expect(r('left'), const Rect.fromLTWH(16, 8, 8, 8));
      expect(r('back'), const Rect.fromLTWH(24, 8, 8, 8));
    });

    test('面表总数 = (kBaseBlocks + kOuterBlocks) * 6', () {
      expect(kAllSkinFaces.length,
          (kBaseBlocks.length + kOuterBlocks.length) * 6);
      expect(kAllSkinFaces.length, 72);
    });

    test('六个部位内外层都有面', () {
      for (final part in kBaseBlocks.keys) {
        expect(kAllSkinFaces.where((f) => f.part == part && !f.outer).length, 6);
      }
      for (final part in kOuterBlocks.keys) {
        expect(kAllSkinFaces.where((f) => f.part == part && f.outer).length, 6);
      }
    });

    test('uvFaceAt 按坐标和层查面；左侧 0..7 只有外层腿', () {
      // 内层腿前脸在 (4,20) 一带
      final inner = uvFaceAt(5, 21, outer: false);
      expect(inner?.part, 'rightLeg');
      expect(inner?.face, 'front');
      // 同一坐标强制外层 → 没有
      expect(uvFaceAt(5, 21, outer: true), isNull);
    });

    test('partFitsFace：3×1 的眼睛放得进 8×8 的头面，放不进 2×2 的面', () {
      final headFront = kAllSkinFaces
          .firstWhere((f) => f.part == 'head' && f.face == 'front' && !f.outer);
      expect(partFitsFace(3, 1, headFront.rect), isTrue);
      expect(partFitsFace(9, 1, headFront.rect), isFalse);
    });

    test('anchorCenteredInFace：贴边落点会被夹回面内，且整块不越界', () {
      const face = UvRect(8, 8, 8, 8);
      // 落点在左上角，3×3 部件居中会越界 → 夹到 (8,8)
      expect(anchorCenteredInFace(8, 8, 3, 3, face), (8, 8));
      // 落点在右下角
      expect(anchorCenteredInFace(15, 15, 3, 3, face), (13, 13));
      // 正中间不夹：3~/2 = 1
      expect(anchorCenteredInFace(12, 12, 3, 3, face), (11, 11));
      // 面比部件还小 → null
      expect(anchorCenteredInFace(9, 9, 12, 0, face), isNull);
    });

    test('label 组合出中文部位+面名', () {
      final f = kAllSkinFaces
          .firstWhere((f) => f.part == 'head' && f.face == 'front' && !f.outer);
      expect(partLabel('head'), '头');
      expect(faceLabel('front'), '前');
      expect(f.label.contains('头'), isTrue);
      expect(f.label.contains('前'), isTrue);
    });
  });

  group('描摹落点几何', () {
    test('cover 铺满：竖图贴 8×8 方脸，宽度撑满、高度溢出', () {
      final dest = traceDestRect(
        target: const Rect.fromLTWH(0, 0, 320, 320),
        image: const Size(400, 2000),
      );
      expect(dest.height, closeTo(1600, 1e-6)); // 撑到高度
      expect(dest.width, closeTo(320, 1e-6));
      expect(dest.top, lessThan(0)); // 上下都裁掉
      expect(dest.center, const Offset(160, 160));
    });

    test('cover 与 contain 的区别：contain 横向留白', () {
      final cover = traceDestRect(
        target: const Rect.fromLTWH(0, 0, 100, 100),
        image: const Size(200, 100),
      );
      final contain = traceDestRect(
        target: const Rect.fromLTWH(0, 0, 100, 100),
        image: const Size(200, 100),
        cover: false,
      );
      expect(cover.width, 200);
      expect(contain.width, 100);
      expect(contain.height, 50);
    });

    test('scale 与 offset 叠加在 cover 结果上', () {
      final dest = traceDestRect(
        target: const Rect.fromLTWH(0, 0, 100, 100),
        image: const Size(100, 100),
        scale: 2,
        offset: const Offset(5, -5),
      );
      expect(dest.width, 200);
      expect(dest.left, closeTo(50 - 100 + 5, 1e-6));
      expect(dest.top, closeTo(50 - 100 - 5, 1e-6));
    });

    test('空图尺寸不炸', () {
      final t = const Rect.fromLTWH(0, 0, 10, 10);
      expect(traceDestRect(target: t, image: Size.zero), t);
    });

    test('按面贴入：目标矩形优先取面矩形', () {
      const view = Rect.fromLTWH(0, 0, 640, 640);
      const face = Rect.fromLTWH(80, 80, 80, 80);
      expect(traceTargetRect(viewRect: view, faceRect: face), face);
      expect(traceTargetRect(viewRect: view), view);
    });

    test('traceSourceRegion 反算：撑满时取整图，放大后只取中间一块', () {
      const view = Rect.fromLTWH(0, 0, 64, 64);
      final dest = traceDestRect(
        target: view,
        image: const Size(128, 128),
      );
      final src = traceSourceRegion(
          dest: dest, image: const Size(128, 128), visible: view);
      expect(src.left, closeTo(0, 1e-6));
      expect(src.width, closeTo(128, 1e-6));

      final zoomed = traceDestRect(
        target: view,
        image: const Size(128, 128),
        scale: 2,
      );
      final src2 = traceSourceRegion(
          dest: zoomed, image: const Size(128, 128), visible: view);
      expect(src2.width, closeTo(64, 1e-6));
      expect(src2.left, closeTo(32, 1e-6));
    });

    test('traceSourceRegion 不越界', () {
      final src = traceSourceRegion(
        dest: const Rect.fromLTWH(-500, -500, 100, 100),
        image: const Size(64, 64),
      );
      expect(src.left, greaterThanOrEqualTo(0));
      expect(src.top, greaterThanOrEqualTo(0));
      expect(src.right, lessThanOrEqualTo(64 + 1e-6));
      expect(src.bottom, lessThanOrEqualTo(64 + 1e-6));
    });
  });

  group('取色', () {
    Uint8List solid(int w, int h, int r, int g, int b, {int a = 255}) {
      final out = Uint8List(w * h * 4);
      for (var i = 0; i < w * h; i++) {
        out[i * 4] = r;
        out[i * 4 + 1] = g;
        out[i * 4 + 2] = b;
        out[i * 4 + 3] = a;
      }
      return out;
    }

    test('纯色图取到该色', () {
      final cols = dominantColorsFromRgba(
        rgba: solid(8, 8, 200, 30, 40),
        width: 8,
        height: 8,
      );
      expect(cols, isNotEmpty);
      expect(cols.first.r * 255, closeTo(200, 6));
      expect(cols.first.g * 255, closeTo(30, 6));
    });

    test('两色图按面积排序，主色在前', () {
      final rgba = solid(8, 8, 10, 200, 10);
      // 右下 2×8 涂红 → 红占 25%
      for (var y = 0; y < 8; y++) {
        for (var x = 6; x < 8; x++) {
          final i = (y * 8 + x) * 4;
          rgba[i] = 220;
          rgba[i + 1] = 20;
          rgba[i + 2] = 20;
        }
      }
      final cols = dominantColorsFromRgba(rgba: rgba, width: 8, height: 8);
      expect(cols.length, greaterThanOrEqualTo(2));
      expect(cols.first.g * 255, closeTo(200, 8));
    });

    test('低 alpha 像素被跳过', () {
      final cols = dominantColorsFromRgba(
        rgba: solid(4, 4, 255, 0, 0, a: 0),
        width: 4,
        height: 4,
      );
      expect(cols, isEmpty);
    });

    test('region 限定只看一块', () {
      final rgba = solid(8, 8, 0, 0, 255);
      for (var y = 0; y < 2; y++) {
        for (var x = 0; x < 2; x++) {
          final i = (y * 8 + x) * 4;
          rgba[i] = 255;
          rgba[i + 1] = 255;
          rgba[i + 2] = 0;
        }
      }
      final cols = dominantColorsFromRgba(
        rgba: rgba,
        width: 8,
        height: 8,
        region: const Rect.fromLTWH(0, 0, 2, 2),
      );
      expect(cols.first.r * 255, greaterThan(200));
      expect(cols.first.b * 255, lessThan(60));
    });

    test('空尺寸返回空表', () {
      expect(
        dominantColorsFromRgba(rgba: Uint8List(0), width: 0, height: 0),
        isEmpty,
      );
    });
  });

  group('3D 拾取结果解析', () {
    test('正常命中', () {
      final hit = SkinTexelHit.tryParse(
          '{"hit":true,"gx":12,"gy":9,"part":"head","layer":"inner"}');
      expect(hit, isNotNull);
      expect(hit!.gx, 12);
      expect(hit.gy, 9);
      expect(hit.part, 'head');
      expect(hit.outer, isFalse);
    });

    test('外层与 Map 入参', () {
      final hit = SkinTexelHit.tryParse(
          {'hit': true, 'gx': 40, 'gy': 33, 'part': 'body', 'layer': 'outer'});
      expect(hit?.outer, isTrue);
      expect(hit?.part, 'body');
    });

    test('未命中 / 脏数据 / 越界都安全', () {
      expect(SkinTexelHit.tryParse('{"hit":false}'), isNull);
      expect(SkinTexelHit.tryParse('not json'), isNull);
      expect(SkinTexelHit.tryParse(null), isNull);
      expect(SkinTexelHit.tryParse(42), isNull);
      expect(SkinTexelHit.tryParse('{"hit":true,"gx":"a","gy":1}'), isNull);
      final over = SkinTexelHit.tryParse('{"hit":true,"gx":99,"gy":-3}');
      expect(over?.gx, 63);
      expect(over?.gy, 0);
    });
  });
}