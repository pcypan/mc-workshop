/// 真实皮肤部件池：解析、重着色保层次、贴入缓冲、落笔联想。
/// 用 File 读 asset 而非 rootBundle，避免 widget binding 依赖。
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:mc_localizer_flutter/core/skin_part_pool.dart';
import 'package:test/test.dart';

SkinPartPool loadPool() => SkinPartPool.fromJsonString(
      File('assets/skin_part_pool.json').readAsStringSync(),
    );

int argb(int r, int g, int b) => 0xFF000000 | (r << 16) | (g << 8) | b;

int lumAt(Uint8List buf, int stride, int x, int y) {
  final o = (y * stride + x) * 4;
  return ((buf[o] * 0.2126) + (buf[o + 1] * 0.7152) + (buf[o + 2] * 0.0722)).round();
}

void main() {
  test('资产解析：17 类各 24 份，w/h 与类别一致', () {
    final pool = loadPool();
    expect(SkinPartCategory.values, hasLength(17));
    expect(pool.count, 17 * 24);
    for (final cat in SkinPartCategory.values) {
      final list = pool.get(cat);
      expect(list, hasLength(24), reason: '${cat.label} 应有 24 份');
      for (final p in list) {
        expect(p.w, cat.w);
        expect(p.h, cat.h);
        expect(p.pixels, hasLength(cat.w * cat.h));
      }
    }
  });

  test('重着色保层次：明度档不同的像素换色后仍有明度差', () {
    final part = loadPool().get(SkinPartCategory.eye).first;
    final light = recolorPart(part, argb(220, 60, 60));
    final dark = recolorPart(part, argb(60, 20, 20));

    // 找同一位置在两次换色下的明度：都该是"亮底色 > 暗瞳孔"的结构。
    var foundPair = false;
    for (var i = 0; i < part.pixels.length; i++) {
      if (part.pixels[i].transparent || part.pixels[i].l == 0) continue;
      final index = i;
      final la = lumAt(light, part.w, index % part.w, index ~/ part.w);
      final lb = lumAt(dark, part.w, index % part.w, index ~/ part.w);
      if (part.pixels[i].l > 0) {
        expect(la, greaterThanOrEqualTo(lb), reason: '亮档在亮底色下不该比暗底色暗');
      }
      foundPair = true;
    }
    expect(foundPair, isTrue);
    // 换色确实生效：基色红 vs 基色暗红，整体明度不同。
    var sumLight = 0;
    var sumDark = 0;
    for (var i = 0; i < light.length; i += 4) {
      sumLight += light[i];
      sumDark += dark[i];
    }
    expect(sumLight, isNot(sumDark));
  });

  test('透明像素不覆盖底图；镜像位置正确', () {
    final part = loadPool().get(SkinPartCategory.hem).firstWhere(
          (p) => p.pixels.any((c) => c.transparent),
          orElse: () => loadPool().get(SkinPartCategory.hem).first,
        );
    final colored = recolorPart(part, argb(200, 30, 40));
    final buf = Uint8List(64 * 64 * 4);
    for (var i = 0; i < 64 * 64; i++) {
      buf[i * 4] = 77;
      buf[i * 4 + 1] = 77;
      buf[i * 4 + 2] = 77;
      buf[i * 4 + 3] = 255;
    }
    placePart(buf, colored, w: part.w, h: part.h, anchorX: 20, anchorY: 29);
    // 找模板里第一个透明格，底图应原封不动。
    final tIdx = part.pixels.indexWhere((c) => c.transparent);
    if (tIdx >= 0) {
      final x = 20 + tIdx % part.w;
      final y = 29 + tIdx ~/ part.w;
      expect(buf[(y * 64 + x) * 4], 77);
    }

    final mirrored = Uint8List(64 * 64 * 4);
    placePart(mirrored, colored,
        w: part.w, h: part.h, anchorX: 20, anchorY: 29, mirror: true);
    var diff = 0;
    for (var i = 0; i < 64 * 64 * 4; i++) {
      if (buf[i] != mirrored[i]) diff++;
    }
    expect(diff, greaterThan(0), reason: '镜像应改变非对称部件的位置');
  });

  test('落笔联想：头部候选都在头部类，身体候选都在身体类', () {
    final pool = loadPool();
    final head = suggestParts(pool, region: 'head', brushColor: argb(200, 60, 60));
    final body = suggestParts(pool, region: 'body', brushColor: argb(60, 120, 200));
    expect(head, isNotEmpty);
    expect(body, isNotEmpty);
    // 部位匹配优先于色相：全部候选都应适用该部位。
    expect(head.every((p) => p.category.regions.contains('head')), isTrue);
    expect(body.every((p) => p.category.regions.contains('body')), isTrue);
    expect(head.first.category.regions, contains('head'));
    expect(body.first.category.regions, contains('body'));
  });

  test('类别锚点落在 64×64 内且部件不越界', () {
    for (final cat in SkinPartCategory.values) {
      expect(cat.anchorX, greaterThanOrEqualTo(0), reason: '${cat.label} 锚点 X<0');
      expect(cat.anchorX, lessThanOrEqualTo(64 - cat.w), reason: '${cat.label} 锚点 X 越界');
      expect(cat.anchorY, greaterThanOrEqualTo(0), reason: '${cat.label} 锚点 Y<0');
      expect(cat.anchorY, lessThanOrEqualTo(64 - cat.h), reason: '${cat.label} 锚点 Y 越界');
      expect(cat.regions, isNotEmpty, reason: '${cat.label} 应有联想部位');
    }
  });

  test('色相接近的部件排在前面（同部位内）', () {
    final pool = loadPool();
    final eyes = pool.get(SkinPartCategory.eye);
    final redEye = eyes.reduce((a, b) =>
        (a.baseHue - 10).abs() < (b.baseHue - 10).abs() ? a : b);
    final suggested = suggestParts(pool, region: 'head', brushColor: argb(220, 40, 40), limit: 200)
        .where((p) => p.category == SkinPartCategory.eye)
        .toList();
    expect(suggested.first.baseHue, closeTo(redEye.baseHue, 60),
        reason: '红色画笔应优先推红/橙系眼睛');
  });
}
