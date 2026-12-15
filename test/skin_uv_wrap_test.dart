import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/ui/skin_uv_faces.dart';
import 'package:mc_localizer_flutter/ui/skin_uv_wrap.dart';

UvFace _face(String part, String face, {bool outer = false}) =>
    boxFaces(part, outer: outer).firstWhere((f) => f.face == face);

void main() {
  group('跨面续笔：头部 8×8×8 立方体', () {
    final front = _face('head', 'front');

    test('面内原样返回（恒等）', () {
      final r = wrapAcrossFaces(front, 8, 8)!;
      expect(r.face.face, 'front');
      expect(r.gx, 8);
      expect(r.gy, 8);
    });

    test('头·面向右越过右边缘 → 头·左 u=0 同一行', () {
      final r = wrapAcrossFaces(front, 16, 10)!;
      expect(r.face.face, 'left');
      expect(r.gx, 16);
      expect(r.gy, 10);
    });

    test('头·面向左越过左边缘 → 头·右 u=7（图集坐标不变，但面要判对）', () {
      final r = wrapAcrossFaces(front, 7, 12)!;
      expect(r.face.face, 'right');
      expect(r.gx, 7);
      expect(r.gy, 12);
    });

    test('头·面向下越过下边缘 → 头·下 v=d-1（图集里不紧挨，必须折叠）', () {
      // front 矩形 (8,8,8,8)：raw gy=16 是面外下沿第一行
      final r = wrapAcrossFaces(front, 8, 16)!;
      expect(r.face.face, 'bottom');
      // bottom 矩形 (16,0,8,8)：u=0, v=7 → (16,7)
      expect(r.gx, 16);
      expect(r.gy, 7);
    });

    test('头·面向上越过上边缘 → 头·顶 v=7（front 顶边接顶面的正面边）', () {
      final r = wrapAcrossFaces(front, 8, 7)!;
      expect(r.face.face, 'top');
      expect(r.gx, 8);
      expect(r.gy, 7);
    });

    test('头·顶向上越过背面边 → 头·后 v=0 且 u 左右镜像', () {
      // top 矩形 (8,0,8,8)；raw (8,-1) → u=0, v=-1
      final r = wrapAcrossFaces(_face('head', 'top'), 8, -1)!;
      expect(r.face.face, 'back');
      // 顶面背边接后背顶行，u' = w-1-u = 7；back 矩形 (24,8,8,8)
      expect(r.gx, 24 + 7);
      expect(r.gy, 8);
      // 对称位置也应镜像
      final r2 = wrapAcrossFaces(_face('head', 'top'), 15, -1)!;
      expect(r2.face.face, 'back');
      expect(r2.gx, 24);
    });

    test('头·左向右越过背边缘 → 头·后 u=0', () {
      // left 矩形 (16,8,8,8)；raw gx=24 → u=8
      final r = wrapAcrossFaces(_face('head', 'left'), 24, 9)!;
      expect(r.face.face, 'back');
      expect(r.gx, 24);
      expect(r.gy, 9);
    });

    test('头·下向下越过正面边 → 头·面 v=h-1', () {
      // bottom 矩形 (16,0,8,8)；raw (16,8) → u=0, v=8
      final r = wrapAcrossFaces(_face('head', 'bottom'), 16, 8)!;
      expect(r.face.face, 'front');
      // front 矩形 (8,8,8,8)：u=0, v=7 → (8,15)
      expect(r.gx, 8);
      expect(r.gy, 15);
    });

    test('绕侧面一圈：front 向右拖 17 格 → 落在 back u=1', () {
      // u = 17：front→left(d=8) 之后剩 9 > 8 → 再折到 back u''=1
      final r = wrapAcrossFaces(front, 8 + 17, 8)!;
      expect(r.face.face, 'back');
      expect(r.gx, 24 + 1);
      expect(r.gy, 8);
    });
  });

  group('跨面续笔：非正方体（躯干 8×4×12）', () {
    test('身·前下边缘 → 身·下 v=3（d-1）', () {
      final front = _face('body', 'front'); // (20,20,8,12)
      final r = wrapAcrossFaces(front, 20, 32)!; // gy = 20+12
      expect(r.face.face, 'bottom');
      expect(r.face.x, 28);
      expect(r.face.y, 16);
      expect(r.gx, 28);
      expect(r.gy, 16 + 3);
    });

    test('身·上边缘 → 身·顶 v=3（d-1），列不变', () {
      final front = _face('body', 'front');
      final r = wrapAcrossFaces(front, 27, 19)!; // u=7, v=-1
      expect(r.face.face, 'top');
      expect(r.gx, 27);
      expect(r.gy, 19);
    });

    test('身·左（深 4 宽）向右超出 → 身·后', () {
      final left = _face('body', 'left'); // (28,20,4,12)
      final r = wrapAcrossFaces(left, 32, 22)!;
      expect(r.face.face, 'back');
      expect(r.gx, 32);
      expect(r.gy, 22);
    });
  });

  group('跨面续笔：全量 72 个面（内层 6 部位 + 外层 6 部位）的边界性质', () {
    test('每个面四边越界一格都能折叠成功，落点不越界且落在邻面上', () {
      var checked = 0;
      for (final outer in [false, true]) {
        for (final part in [
          'head',
          'body',
          'rightArm',
          'leftArm',
          'rightLeg',
          'leftLeg',
        ]) {
          final faces = boxFaces(part, outer: outer);
          expect(faces.length, 6, reason: '$part outer=$outer');
          for (final f in faces) {
            // 四个方向的越界格（取面中间那一列/行）
            final probes = <(int, int)>[
              (f.x - 1, f.y + f.h ~/ 2), // 左
              (f.x + f.w, f.y + f.h ~/ 2), // 右
              (f.x + f.w ~/ 2, f.y - 1), // 上
              (f.x + f.w ~/ 2, f.y + f.h), // 下
            ];
            for (final (gx, gy) in probes) {
              final r = wrapAcrossFaces(f, gx, gy);
              expect(r, isNotNull,
                  reason: '${f.label} 从 ($gx,$gy) 折不到邻面');
              final t = r!.face;
              expect(t.part, part, reason: '${f.label} 不得跨部位');
              expect(t.outer, outer, reason: '${f.label} 不得跨内外层');
              expect(t.face, isNot(f.face), reason: '${f.label} 必须折到相邻面');
              expect(t.rect.contains(r.gx, r.gy), isTrue,
                  reason: '${f.label} 落点 (${r.gx},${r.gy}) 不在 ${t.label} 内');
              expect(r.gx, inInclusiveRange(0, 63));
              expect(r.gy, inInclusiveRange(0, 63));
              checked++;
            }
          }
        }
      }
      expect(checked, 72 * 4);
    });

    test('折叠可逆：越界落点再往同方向折一格的邻面邻格应与前次相邻', () {
      // 头部前面下沿越过 1 格落在底面 v=7 的 (16,7)；
      // 从底面 v=7 的上一行 v=6 属于底面内部，不再折叠
      final front = _face('head', 'front');
      final r = wrapAcrossFaces(front, 8, 16)!;
      final inBottom = wrapAcrossFaces(r.face, r.gx, r.gy - 1)!;
      expect(inBottom.face.face, 'bottom');
      expect(inBottom.gx, r.gx);
      expect(inBottom.gy, r.gy - 1);
    });
  });
}