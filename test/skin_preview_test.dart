// 皮肤预览 UV 分区单测：正面/背面、classic/slim、64×32 旧格式。
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/ui/skin_preview.dart';

void main() {
  group('skinFigureParts', () {
    test('正面 classic：头/身体/双臂/双腿共 6 块，坐标正确', () {
      final parts = skinFigureParts(back: false, slim: false);
      expect(parts.length, 6);
      // 头正面 (8,8)，身体正面 (20,20)
      expect(parts[0].sx, 8);
      expect(parts[0].sy, 8);
      expect(parts[1].sx, 20);
      expect(parts[1].sy, 20);
      // 手臂 4px 宽：屏幕左=右臂正面(44,20)，屏幕右=左臂正面(36,52)
      expect(parts[2].sx, 44);
      expect(parts[2].sw, 4);
      expect(parts[3].sx, 36);
      expect(parts[3].sy, 52);
      // 腿：屏幕左=右腿正面(4,20)，屏幕右=左腿正面(20,52)
      expect(parts[4].sx, 4);
      expect(parts[5].sx, 20);
      expect(parts[5].sy, 52);
    });

    test('背面 classic：头/身体用背面 UV，手臂左右互换', () {
      final front = skinFigureParts(back: false, slim: false);
      final back = skinFigureParts(back: true, slim: false);
      expect(back.length, 6);
      // 头背面 (24,8)，身体背面 (32,20)
      expect(back[0].sx, 24);
      expect(back[1].sx, 32);
      // 背面屏幕左臂 = 左臂背面 (44,52)，与正面左臂 (44,20) 不同
      expect(back[2].sy, 52);
      expect(back[2].sx, 44);
      expect(front[2].sy, 20);
      // 背面屏幕右臂 = 右臂背面 (52,20)
      expect(back[3].sx, 52);
      // 背面屏幕左腿 = 左腿背面 (28,52)
      expect(back[4].sx, 28);
      expect(back[5].sx, 12);
    });

    test('slim 模型：手臂宽度 3px 而非 4px', () {
      final classic = skinFigureParts(back: false, slim: false);
      final slim = skinFigureParts(back: false, slim: true);
      expect(classic[2].sw, 4);
      expect(slim[2].sw, 3);
      expect(slim[2].sx, 46);
      expect(slim[3].sx, 38);
      // 身体/腿不受影响
      expect(slim[1].sw, 8);
      expect(slim[4].sw, 4);
    });

    test('slim 背面手臂也用 3px 宽', () {
      final slim = skinFigureParts(back: true, slim: true);
      expect(slim[2].sw, 3);
      expect(slim[2].sx, 46);
      expect(slim[3].sx, 54);
    });

    test('64×32 旧格式：双臂双腿共用贴图', () {
      final parts = skinFigureParts(back: false, slim: false, legacy32: true);
      expect(parts.length, 6);
      expect(parts[2].sx, 44);
      expect(parts[2].sx, parts[3].sx); // 左右臂同源
      expect(parts[4].sx, parts[5].sx); // 左右腿同源
    });

    test('外层：正面用外层 UV（头 40,8 / 身 20,36 / 右臂 44,36 / 左臂 52,52）', () {
      final front = skinFigureParts(back: false, slim: false, outer: true);
      expect(front.length, 6);
      expect(front[0].sx, 40);
      expect(front[0].sy, 8);
      expect(front[1].sx, 20);
      expect(front[1].sy, 36);
      expect(front[2].sx, 44);
      expect(front[2].sy, 36);
      expect(front[3].sx, 52);
      expect(front[3].sy, 52);
      expect(front[4].sx, 4);
      expect(front[4].sy, 36);
      expect(front[5].sx, 4);
      expect(front[5].sy, 52);
    });

    test('外层背面：头 56,8 / 身 32,36 / 左右手臂腿互换', () {
      final back = skinFigureParts(back: true, slim: false, outer: true);
      expect(back[0].sx, 56);
      expect(back[1].sx, 32);
      expect(back[2].sx, 60); // 左臂背
      expect(back[3].sx, 52); // 右臂背
      expect(back[4].sx, 12); // 左腿背
      expect(back[5].sx, 12); // 右腿背
    });

    test('外层 slim：手臂宽度 3px', () {
      final slim = skinFigureParts(back: false, slim: true, outer: true);
      expect(slim[2].sw, 3);
      expect(slim[3].sw, 3);
    });

    test('目标坐标在 80×160 画布范围内', () {
      for (final back in [false, true]) {
        for (final slim in [false, true]) {
          final parts = skinFigureParts(back: back, slim: slim);
          for (final p in parts) {
            expect(p.dx, greaterThanOrEqualTo(0));
            expect(p.dy, greaterThanOrEqualTo(0));
            expect(p.dx + p.sw * 5, lessThanOrEqualTo(kFigureWidth));
            expect(p.dy + p.sh * 5, lessThanOrEqualTo(kFigureHeight));
          }
        }
      }
    });
  });
}
