/// 面表一致性：核心公式、UI 面表、painter 实际落笔三者必须是同一块矩形。
///
/// 这套表以前有三份（painter 的 `_OuterFaces`、UI 的 `_facesOf`、渲染器的
/// `_faceRect`），踩过 hatFront / hatSide 对调的坑；现在只留 core 一份，这个
/// 文件负责把「只留一份」钉死：任何一处再复制一份公式，这里就会红。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/recipe_generator.dart';
import 'package:mc_localizer_flutter/core/skin_uv_layout.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';
import 'package:mc_localizer_flutter/launcher/skin_turnaround.dart'
    show decodePngToRgba;
import 'package:mc_localizer_flutter/ui/skin_uv_faces.dart';

void main() {
  test('UI 面表 = 核心公式（72 个面逐一对齐）', () {
    expect(kAllSkinFaces.length, (kBaseBlocks.length + kOuterBlocks.length) * 6);
    for (final f in kAllSkinFaces) {
      final s = SkinFaceWire.parse(f.face);
      expect(s, isNotNull, reason: '面名 ${f.face} 不认识');
      final r = skinFaceRect(f.part, s!, outer: f.outer);
      expect(
        [f.x, f.y, f.w, f.h],
        [r.x, r.y, r.w, r.h],
        reason: '${f.part}.${f.face}(outer=${f.outer}) UI 表与核心公式不一致',
      );
    }
  });

  test('所有面都在 64×64 内，且互不重叠', () {
    final used = List<int>.filled(64 * 64, 0);
    for (final f in kAllSkinFaces) {
      expect(f.x >= 0 && f.y >= 0 && f.x + f.w <= 64 && f.y + f.h <= 64, isTrue,
          reason: '${f.part}.${f.face} 越界: ${f.x},${f.y},${f.w},${f.h}');
      for (var y = f.y; y < f.y + f.h; y++) {
        for (var x = f.x; x < f.x + f.w; x++) {
          used[y * 64 + x]++;
        }
      }
    }
    final overlap = <String>[];
    for (var y = 0; y < 64; y++) {
      for (var x = 0; x < 64; x++) {
        if (used[y * 64 + x] > 1) overlap.add('($x,$y)×${used[y * 64 + x]}');
      }
    }
    expect(overlap, isEmpty, reason: '这些格子被多个面覆盖：${overlap.take(12)}');
  });

  test('painter 真的按这张表落笔：内层每个面都画满', () async {
    final recipe = canonicalRecipeFor('迪迦')!;
    final rgba = (await decodePngToRgba(await paintPixelSkin(recipe))).rgba;
    for (final part in kSkinParts) {
      for (final face in SkinFace.values) {
        final r = skinFaceRect(part, face);
        var opaque = 0;
        for (var y = r.y; y < r.y + r.h; y++) {
          for (var x = r.x; x < r.x + r.w; x++) {
            if (rgba[(y * 64 + x) * 4 + 3] > 0) opaque++;
          }
        }
        final share = opaque / (r.w * r.h);
        expect(share, greaterThan(0.95),
            reason: '内层 $part.${face.name} 只有 ${(share * 100).round()}% 不透明，'
                '说明 painter 落笔的面和这张表不是同一块');
      }
    }
  });
}
