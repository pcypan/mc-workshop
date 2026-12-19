part of 'pixel_skin_painter.dart';

/// 身体 8×12×4：front(20,20) back(32,20) right(16,20) left(28,20) top(20,16) bottom(28,16)
/// 躯干正面小件（纽扣 / 拉链 / 口袋 / 缝线 / 补丁 / 腰带），画在外层之后。
///
/// 为什么不是 `_drawBody` 的一部分：外层夹克默认开启并整片覆盖躯干，画在内层
/// 的细节会被完全遮住。第一版就是这样——API 三条配方 detail 全部填对，成品上
/// 一颗纽扣都看不见。所以这里做成 `_drawOuter` 之后的一次独立覆盖。
///
/// 色：`auto` 按底色亮度取中性灰；模型给了色名/hex 就用它，但与底色亮度差
/// 小于 0.15 时仍退回中性灰——1 像素埋在布里等于没画。
void _drawBodyDetail(PixelBuffer b, SkinRecipe r, ui.Color base) {
  final kind = r.body.detail;
  if (kind == 'none' || kind.isEmpty) return;
  final lum = base.computeLuminance();
  final autoCol =
      lum > 0.45 ? const ui.Color(0xFF6E6E6E) : const ui.Color(0xFFC0C0C0);
  var col = autoCol;
  if (r.body.detailColor != 'auto') {
    final c = r.color(r.body.detailColor);
    if (c != null) {
      final cl = c.computeLuminance();
      if ((cl - lum).abs() >= 0.22) {
        col = c;
      } else {
        // 模型给了色相（黄铜/银/皮革）但明度跟底色太近，1px 会埋进布里。
        // 保住色相、把整体亮度缩放到目标位置（深底往下推、浅底往上推）。
        // 这里不用 HSLColor：本文件只 import dart:ui，按 RGB 等比缩放即可，
        // 色相与饱和在等比缩放下一并保持不变。
        final target = lum > 0.45 ? lum - 0.28 : lum + 0.28;
        final ratio = target / (cl < 0.02 ? 0.02 : cl);
        final v = c.toARGB32();
        col = ui.Color.fromARGB(
          255,
          (((v >> 16) & 0xFF) * ratio).clamp(0, 255).round(),
          (((v >> 8) & 0xFF) * ratio).clamp(0, 255).round(),
          ((v & 0xFF) * ratio).clamp(0, 255).round(),
        );
      }
    }
  }
  // 躯干正面 UV 原点 (20,20)，8 列 × 12 行。col 0/7 是侧条，留白不碰。
  const x = 20, y = 20;
  void px(int c, int rr) => b.set(x + c, y + rr, col);
  switch (kind) {
    case 'buttons':
      for (var rr = 2; rr <= 6; rr += 2) {
        px(4, rr);
      }
    case 'zipper':
      // 连续竖线 + 底部一个小拉链头。旧版只有 4 格竖线，在 8px 宽的躯干上
      // 太短，和 stitch 的竖点列分不开。
      for (var rr = 1; rr <= 6; rr++) {
        px(3, rr);
      }
      px(2, 6);
      px(4, 6);
    case 'pocket':
      // 带翻盖的方形口袋轮廓：row8 整条翻盖，row9 只留两侧，row10 封底。
      // 旧版 = row9 横线 + row10 正中一点，读出来是个倒 T / 一块污渍。
      for (var c = 3; c <= 5; c++) {
        px(c, 8);
      }
      px(3, 9);
      px(5, 9);
      for (var c = 3; c <= 5; c++) {
        px(c, 10);
      }
    case 'stitch':
      // 贴左右侧缝的虚线（col 1 / col 6，隔行）。旧版画在 col2 —— 一条居中
      // 偏左的竖点列，肉眼读成「一排纽扣」，和 buttons 撞了。
      for (var rr = 1; rr <= 10; rr += 2) {
        px(1, rr);
        px(6, rr);
      }
    case 'patch':
      for (var c = 5; c <= 6; c++) {
        for (var rr = 3; rr <= 4; rr++) {
          px(c, rr);
        }
      }
    case 'belt':
      for (var c = 1; c <= 6; c++) {
        px(c, 7);
      }
    default:
      break;
  }
}

/// 内层细节的选择器：FNV-1a，同名必得同结果。
int _detailHash(String name) {
  var h = 0x811C9DC5;
  for (final cu in '$name#innerDetail'.codeUnits) {
    h ^= cu;
    h = (h * 0x01000193) & 0x7FFFFFFF;
  }
  return h;
}

/// 露肤配额的哈希。与 [_detailHash] 用不同盐，避免「有开襟的角色刚好也是
/// 全包」这种撞车——两个特征在同一批角色上强相关会白白损失多样性。
int _coverHash(String name) {
  var h = 0x811C9DC5;
  for (final cu in '$name#cover'.codeUnits) {
    h ^= cu;
    h = (h * 0x01000193) & 0x7FFFFFFF;
  }
  return h;
}

void _drawBody(PixelBuffer b, SkinRecipe r, ui.Color base, ui.Color dark, ui.Color light) {
  final chest = r.color(r.body.chest);
  final side = r.color(r.body.side) ?? base;
  final inner = r.color(r.body.inner);
  final emblem = r.color(r.body.emblem);
  // lower 之前只定义不绘制：模型一旦把胸板/侧条写成 none，下半身就塌成纯色。
  // 默认仍是 dark，老配方外观不变；填了新色就能画出腰腹/战衣分区。
  final lower = r.color(r.body.lower) ?? dark;
  final rampMode = r.shading == 'ramp';
  final bodyRamp = _innerSkinRamp(base, r.outer.rampSteps);

  /// 取某面某列的基础明度：正面/背面用 front/back，侧面用 side。
  double faceLight(bool isBack) => isBack ? FaceLight.back : FaceLight.front;

  // 内层躯干细节：外层敞开时（open / sleeve / outline，实测 169/248 条）
  // 躯干正面中间是镂空的，露出来的内层才是视觉主体。此前所有明暗改造都在
  // 外层，那 67% 角色的胸口其实一直是「一整块平色 + 图案」，没有结构。
  // 这里按角色名哈希三选一，落开襟线 / 纽扣列 / 口袋，只给敞开造型加。
  final gs = r.outer.garmentStyle == 'auto' ? 'panel' : r.outer.garmentStyle;
  final innerDetail = gs == 'open' || gs == 'sleeve' || gs == 'outline';
  final detailSel = innerDetail ? _detailHash(r.name) % 100 : -1;

  void face(int x, int y, bool mirror, bool drawEmblem) {
    if (rampMode) {
      // 色阶模式：同一材质按「列位置」做横向渐变（躯干是圆柱，
      // 中间最亮、两侧渐暗），再按正/背面朝向整体定基调。
      final baseLight = faceLight(mirror);
      for (var row = 0; row < 12; row++) {
        // 垂直结构光照：上沿受光、下沿沉进阴影。
        //
        // 躯干不走 fillShaded（逐格手写），所以那里加的结构光照到这里就断了。
        // 旧版只有横向圆柱渐变，12 行里明度几乎不变——实测躯干正面明度跨度
        // 0.24，手绘中位数 0.64。跨度不够整块就读成「一张彩纸」而不是胸甲。
        // 顶行 +0.275、底行 -0.275，配合拉宽后的色阶能跨 3 档。
        final vBias = (0.5 - row / 11) * 0.40;
        for (var col = 0; col < 8; col++) {
          final cx = mirror ? 7 - col : col;
          // 圆柱受光：中轴亮、两侧暗。以 3.5 为中心的高斯近似。
          final centerBias = 1.0 - ((cx - 3.5).abs() / 3.5) * 0.22;
          final l = baseLight * centerBias + vBias;
          if (cx == 0 || cx == 7) {
            // 侧条：压暗一阶，形成明显轮廓。
            b.set(x + col, y + row, _shadeAt(bodyRamp, l - _bias(0.18)));
          } else if (cx == 1 || cx == 6) {
            // 次外侧：上半身可填 inner，否则压暗。
            if (inner != null && row < 5) {
              b.set(x + col, y + row, _shadeAt(_innerSkinRamp(inner, r.outer.rampSteps), l - _bias(0.06)));
            } else {
              b.set(x + col, y + row, _shadeAt(bodyRamp, l - _bias(0.10)));
            }
          } else {
            // 中央区：上半身主色、下半身 lower 色，各自按明度取阶。
            if (row < 8) {
              b.set(x + col, y + row, _shadeAt(bodyRamp, l));
            } else {
              b.set(x + col, y + row, _shadeAt(_innerSkinRamp(lower, r.outer.rampSteps), l - _bias(0.04)));
            }
          }
        }
      }
    } else {
      b.fill(x, y, 8, 12, base);
      for (var row = 0; row < 12; row++) {
        for (var col = 0; col < 8; col++) {
          final cx = mirror ? 7 - col : col;
          if (cx == 0 || cx == 7) {
            b.set(x + col, y + row, side);
          } else if (cx == 1 || cx == 6) {
            b.set(x + col, y + row, inner != null && row < 5 ? inner : dark);
          } else {
            b.set(x + col, y + row, row < 8 ? base : lower);
          }
        }
      }
    }
    // 纹样铺在底色之上、胸板与徽记之下：胸板是外形轮廓，徽记是最高层。
    final patColor = r.color(r.body.patternColor);
    if (patColor != null) {
      applyPattern(b, x, y, 8, 12, r.body.pattern, patColor, r.body.patternScale,
          mirror: mirror);
    }
    // 上胸板（2 行），两端保留侧条色。
    if (chest != null) {
      if (rampMode) {
        final cRamp = _innerSkinRamp(chest, r.outer.rampSteps);
        // 胸板在躯干最上沿，是受光最强的一处，跟着垂直光照取高位。
        final l = faceLight(mirror) + 0.18;
        for (var row = 0; row < 2; row++) {
          for (var col = 0; col < 8; col++) {
            final cx = mirror ? 7 - col : col;
            // 胸板本身是独立材质，给它自己的色阶；两端留侧条压暗。
            final lv = (cx == 0 || cx == 7) ? l - _bias(0.25) : l + _bias(0.04);
            b.set(x + col, y + row, _shadeAt(cRamp, lv));
          }
        }
      } else {
        b.fill(x, y, 8, 2, chest);
        b.fill(x, y, 1, 2, side);
        b.fill(x + 7, y, 1, 2, side);
      }
    }
    // 内层细节落在图案/胸板之上、徽记之下：徽记是胸口的最高层（计时器），
    // 扣子被它压住是正常的。
    if (detailSel >= 0) {
      final cx = x + (mirror ? 4 : 3);

      void shade(int px, int py, double keep) {
        final c = b.get(px, py);
        if (c == null) return;
        b.set(px, py, PixelBuffer.darken(c, keep));
      }

      if (detailSel < 40) {
        // 开襟：中缝一列压暗到底，读作「两片衣襟」。
        for (var row = 2; row < 11; row++) {
          shade(cx, y + row, 0.74);
        }
      } else if (detailSel < 70) {
        // 纽扣：中缝轻压，每两行一颗扣子。
        //
        // 扣子要能「看见」就得跟底色反着来：浅料上扣子深、深料上扣子亮。
        // 一律压暗的话，黑外套上那颗扣子是黑压黑，等于没画（实测 8 个抽样
        // 里深色角色完全读不出）。
        for (var row = 2; row < 11; row++) {
          shade(cx, y + row, 0.86);
        }
        for (var row = 3; row < 11; row += 2) {
          final c = b.get(cx, y + row);
          if (c == null) continue;
          final argb = c.toARGB32();
          final lum = (0.299 * ((argb >> 16) & 0xFF) +
                  0.587 * ((argb >> 8) & 0xFF) +
                  0.114 * (argb & 0xFF)) /
              255.0;
          b.set(cx, y + row,
              lum < 0.28 ? PixelBuffer.scale(c, 1.85) : PixelBuffer.darken(c, 0.45));
        }
      } else {
        // 口袋：第 7 行两侧各两像素。
        for (final col in const [1, 2, 5, 6]) {
          shade(x + col, y + 7, 0.70);
        }
      }
    }
    // 胸口中央装饰（计时器）：2×2 + 上方 1px 亮色。
    if (drawEmblem && emblem != null) {
      b.fill(x + 3, y + 3, 2, 2, emblem);
      b.set(x + 3, y + 2, light);
    }
  }

  face(20, 20, false, true); // 正面
  face(32, 20, true, false); // 背面镜像

  // 侧面
  for (final sx in [16, 28]) {
    // 光源在角色右前上：x=16 是躯干右侧（受光），x=28 是左侧（背光）。
    final sideLight = sx == 16 ? FaceLight.left : FaceLight.right;
    if (rampMode) {
      // 侧面整体压暗（受光最少），并在面内做纵向渐变。
      final sRamp = _innerSkinRamp(side, r.outer.rampSteps);
      for (var row = 0; row < 12; row++) {
        for (var col = 0; col < 4; col++) {
          final t = col / 3; // 0..1
          final l = sideLight + (t - 0.5) * 0.14;
          b.set(sx + col, 20 + row, _shadeAt(sRamp, l));
        }
      }
      if (inner != null) {
        final iRamp = ShadeRamp(inner);
        for (var row = 0; row < 5; row++) {
          for (var col = 1; col < 3; col++) {
            b.set(sx + col, 20 + row, iRamp.forLight(sideLight - 0.02));
          }
        }
      }
      // 下半身：用 lower 材质，压得更暗。
      final lRamp = ShadeRamp(lower);
      for (var row = 5; row < 12; row++) {
        for (var col = 0; col < 4; col++) {
          b.set(sx + col, 20 + row, lRamp.forLight(sideLight - 0.08));
        }
      }
    } else {
      b.fill(sx, 20, 4, 12, side);
      if (inner != null) b.fill(sx + 1, 20, 2, 5, inner);
      b.fill(sx, 25, 4, 7, dark);
    }
  }
  // 躯干顶/底面：ramp 模式按朝向取阶，flat 模式保持旧外观。
  if (rampMode) {
    fillShaded(b, 20, 16, 8, 4, bodyRamp, FaceLight.top,
        gradient: true, gradientAmount: 0.16);
    fillShaded(b, 28, 16, 8, 4, bodyRamp, FaceLight.bottom,
        gradient: true, gradientAmount: 0.16);
  } else {
    b.fill(20, 16, 8, 4, light);
    b.fill(28, 16, 8, 4, dark);
  }
}

/// 手臂：右 front(44,20)/back(52,20)/side(40,20)(48,20)，左 front(36,52)/back(44,52)…
void _drawArms(PixelBuffer b, SkinRecipe r, ui.Color base, ui.Color dark, ui.Color light) {
  final shoulder = r.color(r.arms.shoulder);
  final side = r.color(r.arms.side);
  final wrist = r.color(r.arms.wrist);
  final lower = r.color(r.arms.lower) ?? dark;
  final rampMode = r.shading == 'ramp';
  final armRamp = _innerSkinRamp(base, r.outer.rampSteps);

  void face(int x, int y, bool isSide, double facing) {
    if (rampMode) {
      // 手臂是圆柱：4px 宽做「左暗右亮」两阶渐变，够读出体积又不花。
      for (var row = 0; row < 12; row++) {
        for (var col = 0; col < 4; col++) {
          final t = col / 3; // 0..1
          final l = facing + (t - 0.5) * 0.20;
          b.set(x + col, y + row, _shadeAt(armRamp, l));
        }
      }
    } else {
      b.fill(x, y, 4, 12, base);
    }
    // 纹样贴底铺满整条手臂，肩章 / 袖侧 / 袖口再依次盖上去，
    // 这样「格纹长袖 + 纯色袖口」这类组合能同时表达出来。
    final patColor = r.color(r.arms.patternColor);
    if (patColor != null) {
      applyPattern(b, x, y, 4, 12, r.arms.pattern, patColor, r.arms.patternScale);
    }
    if (shoulder != null) {
      if (rampMode) {
        // 肩章是独立材质：用自己色阶，并按面朝向压一阶（肩部受光略强）。
        fillShaded(b, x, y, 4, 3, ShadeRamp(shoulder), facing + 0.04,
            gradient: true, gradientAmount: 0.16);
      } else {
        b.fill(x, y, 4, 3, shoulder);
      }
    }
    if (isSide && side != null) {
      if (rampMode) {
        // 袖侧条：压暗一阶当轮廓线。
        final sR = _innerSkinRamp(side, r.outer.rampSteps);
        for (var row = 0; row < 12; row++) {
          b.set(x, y + row, sR.forLight(facing - 0.20));
        }
      } else {
        b.fill(x, y, 1, 12, side);
      }
    }
    if (rampMode) {
      fillShaded(b, x, y + 8, 4, 4, ShadeRamp(lower), facing - 0.10,
          gradient: true, gradientAmount: 0.16);
    } else {
      b.fill(x, y + 8, 4, 4, lower);
    }
    if (wrist != null) {
      if (rampMode) {
        fillShaded(b, x + 1, y + 8, 2, 2, ShadeRamp(wrist), facing + 0.06);
      } else {
        b.fill(x + 1, y + 8, 2, 2, wrist);
      }
    }
  }

  // 右臂：正面/背面用各自朝向，侧面压暗（isSide 时的第 1 列由 side 色覆盖）。
  face(44, 20, false, FaceLight.front);
  face(52, 20, true, FaceLight.back);
  face(40, 20, true, FaceLight.left);   // 右臂外侧：受光
  face(48, 20, false, FaceLight.right); // 右臂内侧：背光
  if (rampMode) {
    fillShaded(b, 44, 16, 4, 4, armRamp, FaceLight.top, gradient: true, gradientAmount: 0.16);
    fillShaded(b, 48, 16, 4, 4, armRamp, FaceLight.bottom, gradient: true, gradientAmount: 0.16);
  } else {
    b.fill(44, 16, 4, 4, light);
    b.fill(48, 16, 4, 4, dark);
  }
  // 左臂
  face(36, 52, false, FaceLight.front);
  face(44, 52, true, FaceLight.back);
  face(32, 52, true, FaceLight.left);   // 左臂内侧：受光
  face(40, 52, false, FaceLight.right); // 左臂外侧：背光
  if (rampMode) {
    fillShaded(b, 36, 48, 4, 4, armRamp, FaceLight.top, gradient: true, gradientAmount: 0.16);
    fillShaded(b, 40, 48, 4, 4, armRamp, FaceLight.bottom, gradient: true, gradientAmount: 0.16);
  } else {
    b.fill(36, 48, 4, 4, light);
    b.fill(40, 48, 4, 4, dark);
  }
}

/// 腿：右 front(4,20)/back(12,20)/side(0,20)(8,20)，左 front(20,52)/back(28,52)…
void _drawLegs(PixelBuffer b, SkinRecipe r, ui.Color base, ui.Color dark, ui.Color light) {
  final center = r.color(r.legs.center);
  final side = r.color(r.legs.side);
  final boot = r.color(r.legs.boot) ?? dark;
  final trunks = r.color(r.legs.trunks);
  final belt = r.color(r.legs.belt);
  final rampMode = r.shading == 'ramp';
  final legRamp = _innerSkinRamp(base, r.outer.rampSteps);

  void face(int x, int y, bool isSide, double facing) {
    if (rampMode) {
      for (var row = 0; row < 12; row++) {
        for (var col = 0; col < 4; col++) {
          final t = col / 3;
          final l = facing + (t - 0.5) * 0.20;
          b.set(x + col, y + row, _shadeAt(legRamp, l));
        }
      }
    } else {
      b.fill(x, y, 4, 12, base);
    }
    // 与手臂同理：纹样在下，中央竖条 / 侧条 / 短裤 / 腰带 / 靴子依次覆盖。
    final patColor = r.color(r.legs.patternColor);
    if (patColor != null) {
      applyPattern(b, x, y, 4, 12, r.legs.pattern, patColor, r.legs.patternScale);
    }
    if (center != null) {
      if (rampMode) {
        // 中央竖条：用自己色阶，上段（大腿）压暗一阶做出深浅对比。
        final cR = _innerSkinRamp(center, r.outer.rampSteps);
        for (var row = 0; row < 12; row++) {
          for (var col = 1; col < 3; col++) {
            final lv = row < 4 ? facing - 0.16 : facing - 0.02;
            b.set(x + col, y + row, _shadeAt(cR, lv));
          }
        }
      } else {
        b.fill(x + 1, y, 2, 12, center);
        b.fill(x + 1, y, 2, 4, PixelBuffer.darken(center));
      }
    }
    if (isSide && side != null) {
      if (rampMode) {
        final sR = _innerSkinRamp(side, r.outer.rampSteps);
        for (var row = 0; row < 12; row++) {
          b.set(x, y + row, sR.forLight(facing - 0.20));
        }
      } else {
        b.fill(x, y, 1, 12, side);
      }
    }
    // 短裤 + 腰带放在靴子之前：超人、骑士这类角色靠这两条区分内外层。
    if (trunks != null) {
      if (rampMode) {
        fillShaded(b, x, y, 4, 2, ShadeRamp(trunks), facing + 0.02);
      } else {
        b.fill(x, y, 4, 2, trunks);
      }
    }
    if (belt != null) {
      if (rampMode) {
        fillShaded(b, x, y + 2, 4, 1, ShadeRamp(belt), facing + 0.08);
      } else {
        b.fill(x, y + 2, 4, 1, belt);
      }
    }
    if (rampMode) {
      // 靴子：底部最暗，做出「落地」的重量感。
      final bR = ShadeRamp(boot);
      for (var row = 0; row < 2; row++) {
        for (var col = 0; col < 4; col++) {
          b.set(x + col, y + 10 + row, bR.forLight(facing - 0.12 - row * 0.06));
        }
      }
    } else {
      b.fill(x, y + 10, 4, 2, boot);
    }
  }

  // 右腿
  face(4, 20, false, FaceLight.front);
  face(12, 20, true, FaceLight.back);
  face(0, 20, true, FaceLight.left);   // 右腿外侧：受光
  face(8, 20, false, FaceLight.right); // 右腿内侧：背光
  if (rampMode) {
    fillShaded(b, 4, 16, 4, 4, legRamp, FaceLight.top, gradient: true, gradientAmount: 0.16);
    fillShaded(b, 8, 16, 4, 4, legRamp, FaceLight.bottom, gradient: true, gradientAmount: 0.16);
  } else {
    b.fill(4, 16, 4, 4, light);
    b.fill(8, 16, 4, 4, dark);
  }
  // 左腿
  face(20, 52, false, FaceLight.front);
  face(28, 52, true, FaceLight.back);
  face(16, 52, true, FaceLight.left);   // 左腿内侧：受光
  face(24, 52, false, FaceLight.right); // 左腿外侧：背光
  if (rampMode) {
    fillShaded(b, 20, 48, 4, 4, legRamp, FaceLight.top, gradient: true, gradientAmount: 0.16);
    fillShaded(b, 24, 48, 4, 4, legRamp, FaceLight.bottom, gradient: true, gradientAmount: 0.16);
  } else {
    b.fill(20, 48, 4, 4, light);
    b.fill(24, 48, 4, 4, dark);
  }
}


