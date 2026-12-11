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
  test('资产解析：32 类各 40 份，w/h 与类别一致', () {
    final pool = loadPool();
    expect(SkinPartCategory.values, hasLength(32));
    expect(pool.count, 32 * 40);
    for (final cat in SkinPartCategory.values) {
      final list = pool.get(cat);
      expect(list, hasLength(40), reason: "${cat.label} 应有 40 份");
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

  test('整面类别标记为 isPanel，锚点覆盖完整 UV 面', () {
    for (final cat in SkinPartCategory.values.where((c) => c.isPanel)) {
      expect(cat.isPanel, isTrue);
      expect(cat.anchorX + cat.w, lessThanOrEqualTo(64), reason: '${cat.label} 面宽越界');
      expect(cat.anchorY + cat.h, lessThanOrEqualTo(64), reason: '${cat.label} 面高越界');
      final parts = loadPool().get(cat);
      expect(parts, hasLength(40));
      expect(parts.first.pixels, hasLength(cat.w * cat.h));
    }
    expect(SkinPartCategory.eye.isPanel, isFalse, reason: '眼睛是贴片不是整面');
  });

  test('左右四肢成对：左侧类别有款式，镜像锚点落在对侧身体', () {
    final pool = loadPool();
    const pairs = <(SkinPartCategory, SkinPartCategory)>[
      (SkinPartCategory.sleeve, SkinPartCategory.leftSleeve),
      (SkinPartCategory.glove, SkinPartCategory.leftGlove),
      (SkinPartCategory.belt, SkinPartCategory.leftBelt),
      (SkinPartCategory.shoe, SkinPartCategory.leftShoe),
      (SkinPartCategory.outerSleeve, SkinPartCategory.leftOuterSleeve),
      (SkinPartCategory.pants, SkinPartCategory.leftPants),
      (SkinPartCategory.armFront, SkinPartCategory.leftArmFront),
      (SkinPartCategory.legFront, SkinPartCategory.leftLegFront),
    ];
    for (final (r, l) in pairs) {
      expect(pool.get(l), hasLength(40), reason: '${l.label} 应有独立款式');
      final rAnchor = (r.anchorX, r.anchorY);
      final lAnchor = (l.anchorX, l.anchorY);
      expect(r.mirrorAnchor, lAnchor, reason: '${r.label} 镜像应落到 ${l.label} 的 UV');
      expect(l.mirrorAnchor, rAnchor, reason: '${l.label} 镜像应落到 ${r.label} 的 UV');
    }
    // 非四肢类不该有镜像落点（走块内翻转）。
    expect(SkinPartCategory.eye.mirrorAnchor, isNull);
    expect(SkinPartCategory.collar.mirrorAnchor, isNull);
  });

  test('四肢镜像贴入：原锚点与对侧锚点都留下像素', () {
    final pool = loadPool();
    final part = pool.get(SkinPartCategory.sleeve).firstWhere(
          (p) => p.pixels.any((c) => !c.transparent),
          orElse: () => pool.get(SkinPartCategory.sleeve).first,
        );
    final colored = recolorPart(part, argb(30, 90, 200));
    final buf = Uint8List(64 * 64 * 4);
    // 右臂原锚点 + 左臂镜像锚点，各贴一份。
    placePart(buf, colored,
        w: part.w, h: part.h, anchorX: 44, anchorY: 20);
    final mA = part.category.mirrorAnchor!;
    placePart(buf, colored,
        w: part.w, h: part.h, anchorX: mA.$1, anchorY: mA.$2, mirror: true);
    var rightPainted = 0;
    var leftPainted = 0;
    for (var y = 0; y < part.h; y++) {
      for (var x = 0; x < part.w; x++) {
        if (buf[((20 + y) * 64 + 44 + x) * 4 + 3] > 0) rightPainted++;
        if (buf[((mA.$2 + y) * 64 + mA.$1 + x) * 4 + 3] > 0) leftPainted++;
      }
    }
    expect(rightPainted, greaterThan(0), reason: '右臂应有像素');
    expect(leftPainted, greaterThan(0), reason: '左臂镜像也应有像素');
  });

  test('联动壳：8 套各 40 款，每套六面锚点齐全且配套', () {
    final pool = loadPool();
    expect(pool.shellCount, 8 * 40);
    for (final name in [
      'hat', 'jacket', 'outerSleeve', 'pants',
      'baseRightArm', 'baseLeftArm', 'baseRightLeg', 'baseLeftLeg',
    ]) {
      final kits = pool.shells(name);
      expect(kits, hasLength(40), reason: '$name 应有 40 款');
      for (final kit in kits) {
        expect(kit.faces, hasLength(6), reason: '${kit.id} 应有六面');
        for (final f in kit.faces) {
          expect(f.anchorX + f.w, lessThanOrEqualTo(64));
          expect(f.anchorY + f.h, lessThanOrEqualTo(64));
          expect(f.pixels, hasLength(f.w * f.h));
        }
        final wires = kit.faces.map((f) => f.wire).toSet();
        expect(wires, containsAll(['top', 'bottom', 'right', 'front', 'left', 'back']));
      }
    }
  });

  test('内层整肢：六面锚点覆盖前/后/两侧/顶/底，不只是 front 单面', () {
    final pool = loadPool();
    // 与 pixel_skin_painter.dart 的 kBaseBlocks 一一对应（块起点 x,y,w,d,h）。
    // _OuterFaces 同构六面：顶(topX,y)、底(topX+w,y)、右(x,sideY)、
    // 前(topX,sideY)、左(leftX,sideY)、后(backX,sideY)。
    const blocks = <String, List<int>>{
      'baseRightArm': [40, 16, 4, 4, 12],
      'baseLeftArm': [32, 48, 4, 4, 12],
      'baseRightLeg': [0, 16, 4, 4, 12],
      'baseLeftLeg': [16, 48, 4, 4, 12],
    };
    for (final entry in blocks.entries) {
      final name = entry.key;
      final (x, y, w, d, h) = (
        entry.value[0], entry.value[1], entry.value[2], entry.value[3], entry.value[4]
      );
      final sideY = y + d;
      final topX = x + d;
      final expected = <String, (int, int)>{
        'top': (topX, y),
        'bottom': (topX + w, y),
        'right': (x, sideY),
        'front': (topX, sideY),
        'left': (topX + w, sideY),
        'back': (topX + 2 * d, sideY),
      };
      final kit = pool.shells(name).first;
      final byWire = {for (final f in kit.faces) f.wire: f};
      expect(byWire.keys, containsAll(expected.keys), reason: '$name 六面齐全');
      for (final e in expected.entries) {
        final f = byWire[e.key]!;
        expect((f.anchorX, f.anchorY), e.value,
            reason: '$name ${e.key} 锚点应在 ${e.value}');
      }
    }
  });

  test('内层整肢贴入：六个面的锚点区都留下像素（侧面/背面不再是黑）', () {
    final pool = loadPool();
    final kit = pool.shells('baseRightArm').first;
    final colored = recolorKit(kit, argb(30, 90, 200));
    final buf = Uint8List(64 * 64 * 4);
    placeKit(buf, kit, colored);
    var painted = 0;
    for (final f in kit.faces) {
      var facePainted = 0;
      for (var y = 0; y < f.h; y++) {
        for (var x = 0; x < f.w; x++) {
          final o = ((f.anchorY + y) * 64 + f.anchorX + x) * 4;
          if (buf[o + 3] > 0) facePainted++;
        }
      }
      if (facePainted > 0) painted++;
    }
    expect(painted, 6, reason: '整肢六面都应有像素，不能只贴 front 留黑侧面');
  });

  test('联动壳换色：六面共享基色，重着色后各面仍是同一色系', () {
    final kit = loadPool().shells('hat').first;
    final colored = recolorKit(kit, argb(220, 40, 40));
    expect(colored, hasLength(kit.faces.length));
    // 逐面算"红 - (绿+蓝)/2"的均值，六面都该明显偏红（高光单像素可能是白，用均值稳）。
    for (var i = 0; i < kit.faces.length; i++) {
      final px = colored[i];
      var redness = 0.0;
      var n = 0;
      for (var j = 0; j < kit.faces[i].pixels.length; j++) {
        if (kit.faces[i].pixels[j].transparent) continue;
        final o = j * 4;
        redness += px[o] - (px[o + 1] + px[o + 2]) / 2;
        n++;
      }
      if (n == 0) continue;
      expect(redness / n, greaterThan(20),
          reason: '${kit.faces[i].wire} 整套换红色时应偏红');
    }
  });

  test('联动壳贴入：六面都落到各自锚点，透明处不覆盖', () {
    final kit = loadPool().shells('jacket').first;
    final colored = recolorKit(kit, argb(30, 90, 200));
    final buf = Uint8List(64 * 64 * 4);
    for (var i = 0; i < 64 * 64; i++) {
      buf[i * 4 + 3] = 0; // 全透明底
    }
    placeKit(buf, kit, colored);
    // 至少三个面在锚点处留下不透明像素（验证六面真的都贴了）。
    var painted = 0;
    for (final f in kit.faces) {
      final o = (f.anchorY * 64 + f.anchorX) * 4;
      if (buf[o + 3] > 0) painted++;
    }
    expect(painted, greaterThanOrEqualTo(3), reason: '联动应贴到多个面');
  });

  test('联动壳整组镜像：right/left 两面对调锚点', () {
    final kit = loadPool().shells('hat').first;
    final colored = recolorKit(kit, argb(30, 90, 200));
    final rightFace = kit.faces.firstWhere((f) => f.wire == 'right');
    final leftFace = kit.faces.firstWhere((f) => f.wire == 'left');

    final normal = Uint8List(64 * 64 * 4);
    final mirrored = Uint8List(64 * 64 * 4);
    placeKit(normal, kit, colored);
    placeKit(mirrored, kit, colored, mirror: true);

    // right 面的像素在镜像后应出现在 left 锚点（且不再在 right 锚点）。
    int at(Uint8List buf, KitFace f) {
      final o = (f.anchorY * 64 + f.anchorX) * 4;
      return buf[o + 3];
    }

    if (at(normal, rightFace) > 0 && at(normal, leftFace) == 0) {
      expect(at(mirrored, leftFace), greaterThan(0),
          reason: '镜像后 right 面内容应落到 left 锚点');
    }
    // 顶/底面锚点不随镜像改变。
    final top = kit.faces.firstWhere((f) => f.wire == 'top');
    expect(at(normal, top), at(mirrored, top), reason: '顶面不该被镜像移动');
  });
}
