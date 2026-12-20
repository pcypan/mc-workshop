/// 外层「默认全开」：配方不写 outer 时也要有头发 + 外套壳。
///
/// 背景：`RecipeOuter` 的老默认值是 `none`，模型拿不准时一律填 `none`，
/// 生成出来的皮肤只有贴着身体的内层，没有 0.5 格外壳 → 3D 里就是
/// 「一颗光方块」。改成默认 `auto` 后，没写的部位按内层同材质自动补，
/// 只有明确写 `none` 才不画。这组测试把三条语义钉死。
library;

import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/skin_recipe.dart';
import 'package:mc_localizer_flutter/launcher/pixel_skin_painter.dart';

/// 只写内层的极简配方：外层一个字都不给。
/// 名字用 kDefaultSkinName，隔离掉「按名字哈希的覆盖率分档」——这组测的是
/// 外层默认全开的绘制行为，不该被外层覆盖率随机策略干扰。
const String _baseOnlyRecipe = '''
{
  "name": "角色皮肤",
  "palette": {"base":"#4A5A6A","dark":"#2E3A46","light":"#6C7E90",
              "accent":"#8A6A3A","accent2":"#3A4A58","eye":"#F5D547",
              "glow":"#3EC6FF","trim":"#14181C","skin":"#D8AE86"},
  "head": {"base":"skin","brow":"dark","mouth":"dark","eyeStyle":"oval"},
  "body": {"base":"base"},
  "arms": {"base":"dark"},
  "legs": {"base":"dark"},
  "shading": "ramp"
}
''';

Future<List<int>> _paintPixels(String json) async {
  final png = await paintPixelSkin(parseRecipeResponse(json));
  final codec = await ui.instantiateImageCodec(png);
  final frame = await codec.getNextFrame();
  final bytes =
      await frame.image.toByteData(format: ui.ImageByteFormat.rawRgba);
  return bytes!.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('RecipeOuter 默认值', () {
    test('四个外层部位默认 auto，garmentStyle 默认 auto', () {
      const o = RecipeOuter();
      expect(o.hat, 'auto');
      expect(o.hatStyle, 'auto');
      expect(o.jacket, 'auto');
      expect(o.sleeves, 'auto');
      expect(o.pants, 'auto');
      expect(o.garmentStyle, 'auto');
      // 眼镜/袖口仍是有没有的问题，保持 opt-in。
      expect(o.glasses, 'none');
      expect(o.cuffs, 'none');
    });

    test('JSON 里完全不写 outer 时解析成 auto', () {
      final r = parseRecipeResponse(_baseOnlyRecipe);
      expect(r.outer.hat, 'auto');
      expect(r.outer.jacket, 'auto');
      expect(r.outer.hatStyle, 'auto');
    });

    test('显式写 none 不会被 auto 覆盖', () {
      final r = parseRecipeResponse('''
      {"palette":{"base":"#4A5A6A"},
       "outer":{"hat":"none","jacket":"none","sleeves":"none","pants":"none"}}
      ''');
      expect(r.outer.hat, 'none');
      expect(r.outer.jacket, 'none');
    });
  });

  group('默认全开的落地效果', () {
    test('光是没写 outer，帽子 UV 区也有像素（自动长头发）', () async {
      final px = await _paintPixels(_baseOnlyRecipe);
      // 头部外层：顶面 (40,0) 8×8、正面 (40,8) 8×8。
      var top = 0, front = 0;
      for (var y = 0; y < 8; y++) {
        for (var x = 40; x < 48; x++) {
          if (px[(y * 64 + x) * 4 + 3] >= 200) top++;
          if (px[((y + 8) * 64 + x) * 4 + 3] >= 200) front++;
        }
      }
      expect(top, 56,
          reason: '自动头发铺满头顶外层，但最前一排放空留发际分层（8×7）；'
              '整块扣死会读成帽壳而不是头发');
      expect(front, greaterThanOrEqualTo(8),
          reason: '正面至少留一行发际线，否则头仍是光块');
    });

    test('躯干外层是实心衣面（panel），且继承了内层配色而非单色铺满', () async {
      final px = await _paintPixels(_baseOnlyRecipe);
      bool solid(int x, int y) => px[(y * 64 + x) * 4 + 3] >= 200;
      // 外层躯干正面 UV：x 20..28，y 36..48。
      expect(solid(20, 36), isTrue, reason: '上沿应是实边');
      expect(solid(20, 47), isTrue, reason: '下沿应是实边');
      expect(solid(20, 40), isTrue, reason: '左沿应是实边');
      expect(solid(27, 40), isTrue, reason: '右沿应是实边');
      // 中间也必须实心：抓取 60 个主流皮肤实测，它们躯干外层中间也有
      // 42~58% 覆盖——外层是「面料」而不是「描边」。旧默认 outline 会
      // 留出 6×10 的大洞，读作口字框。
      var solidMid = 0;
      for (var y = 37; y <= 46; y++) {
        for (var x = 21; x <= 26; x++) {
          if (solid(x, y)) solidMid++;
        }
      }
      expect(solidMid, 60, reason: 'panel 外层中间应实心，不再走 outline 的镂空');

      // 关键：实心**不等于**单色。上一版就是「派生色整面铺满」把内层分区
      // 吞掉，3D 对比里白衬衫变深蓝。现在必须能验证「外层色来自内层同一格」，
      // 否则以后又会被悄悄改回单色。
      // 采样一对不受肩线/下摆/描边影响的内部格，比较色相关系。
      int rgb(int x, int y) {
        final i = (y * 64 + x) * 4;
        return (px[i] << 16) | (px[i + 1] << 8) | px[i + 2];
      }

      int ch(int v, int shift) => (v >> shift) & 0xFF;
      // 内层胸口中部 (23,26) 与其对应的外层 (23,42)
      final inner = rgb(23, 26);
      final outer = rgb(23, 42);
      final innerR = ch(inner, 16), innerG = ch(inner, 8), innerB = ch(inner, 0),
          outerR = ch(outer, 16), outerG = ch(outer, 8), outerB = ch(outer, 0);
      // 继承是「同色相、压暗一档」：各通道的排序关系必须一致，
      // 也就是不能出现「内层偏红、外层偏蓝」这种换色相的情况。
      expect((innerR - innerB).sign, (outerR - outerB).sign,
          reason: '外层与内层应同色相（R-B 差值同号），实际内=$inner 外=$outer');
      expect((innerG - innerB).sign, (outerG - outerB).sign,
          reason: '外层与内层应同色相（G-B 差值同号）');
      // 且整体不能比内层亮（压暗一档才有「另一层」的分离感）。
      final innerL = 0.299 * innerR + 0.587 * innerG + 0.114 * innerB;
      final outerL = 0.299 * outerR + 0.587 * outerG + 0.114 * outerB;
      expect(outerL, lessThan(innerL + 20),
          reason: '外层不应显著亮于内层（应压暗一档）');
    });

    test('手臂外层铺满 4px 窄面，腿部外层是窄条而不是整裤筒', () async {
      final px = await _paintPixels(_baseOnlyRecipe);
      bool solid(int x, int y) => px[(y * 64 + x) * 4 + 3] >= 200;
      // 右臂外层正面：x 44..48，y 36..48。手臂仍是实心袖子（不挖洞）。
      for (var y = 36; y < 48; y++) {
        for (var x = 44; x < 48; x++) {
          expect(solid(x, y), isTrue, reason: '袖面 $x,$y 应铺满');
        }
      }
      // 右腿外层正面：x 4..8，y 36..48。
      //
      // 腿从「整面铺满」改成了「窄条 / 裤脚 / 膝带，且有 38% 不画」——
      // 依据是 587 张真人皮肤逐面实测：腿部外层中位覆盖率 0.107（我们旧版
      // 实心是 1.0），且 151 张里 62% 有、38% 完全没有，有的那批也没有一件
      // 是整条裤筒（front 逐行密度 0.19~0.32 = 四列占一列的窄缝）。
      // 所以这里钉住的是「不许再铺满」这条上界。
      var legOpaque = 0;
      for (var y = 36; y < 48; y++) {
        for (var x = 4; x < 8; x++) {
          if (solid(x, y)) legOpaque++;
        }
      }
      expect(legOpaque, lessThan(24),
          reason: '裤面最大只允许半脸（窄条 ~12 + 缝线 8），'
              '铺满 48 会把腿部外层覆盖率顶到 1.0（真人 0.107）');
    });

    test('显式 none 时外层保持全透明', () async {
      final px = await _paintPixels('''
      {"palette":{"base":"#4A5A6A","dark":"#2E3A46"},
       "head":{"base":"base"},"body":{"base":"base"},
       "arms":{"base":"dark"},"legs":{"base":"dark"},
       "outer":{"hat":"none","jacket":"none","sleeves":"none","pants":"none"},
       "shading":"ramp"}
      ''');
      // 只扫六个外层块，内层的右臂块 (40,16) 在 y16..32 会和它相邻，不能混进来。
      const blocks = <List<int>>[
        [32, 0, 64, 16], // 头部外层
        [16, 32, 40, 48], // 躯干外层
        [40, 32, 56, 48], // 右臂外层
        [0, 32, 16, 48], // 右腿外层
        [48, 48, 64, 64], // 左臂外层
        [0, 48, 16, 64], // 左腿外层
      ];
      var opaque = 0;
      for (final blk in blocks) {
        for (var y = blk[1]; y < blk[3]; y++) {
          for (var x = blk[0]; x < blk[2]; x++) {
            if (px[(y * 64 + x) * 4 + 3] >= 200) opaque++;
          }
        }
      }
      expect(opaque, 0, reason: 'hat/jacket/sleeves/pants 全 none 时外层不该有像素');
    });

    test('自动头发取 palette.hair 而不是肤色', () async {
      final px = await _paintPixels('''
      {"palette":{"base":"#4A5A6A","skin":"#D8AE86","hair":"#20160E"},
       "head":{"base":"skin","brow":"hair"},"body":{"base":"base"},
       "arms":{"base":"base"},"legs":{"base":"base"},"shading":"ramp"}
      ''');
      final i = (2 * 64 + 40) * 4;
      // 只要求明显暗于肤色，不锁死具体色阶档位。
      expect(px[i], lessThan(0xD8 - 0x40), reason: '头发应是深色，不是肤色');
      expect(px[i + 3], greaterThanOrEqualTo(200));
    });
  });

  // ---------------------------------------------------------------------
  // 两个质感旋钮：recess（凹凸强度）/ edgeLight（边缘反光）
  //
  // 默认值已改为「两者都开」（recess 1.9、edgeLight true）—— 这是四组对照
  // 实验里观感最好的一组（头部邻差 +43%、躯干 +56%，见
  // Output/_outer_variants.html）。既要钉住新默认，也要钉住「显式关掉
  // 仍能回到历史行为」，否则老配方无法复现。
  // ---------------------------------------------------------------------
  group('质感旋钮', () {
    /// 取外层躯干正面的不透明像素集合。
    Set<int> torsoPixels(List<int> px) {
      final s = <int>{};
      for (var y = 36; y < 48; y++) {
        for (var x = 20; x < 28; x++) {
          final i = (y * 64 + x) * 4;
          if (px[i + 3] >= 200) s.add((px[i] << 16) | (px[i + 1] << 8) | px[i + 2]);
        }
      }
      return s;
    }

    String recipe({double? recess, bool? edgeLight}) {
      final extra = <String>[
        if (recess != null) '"recess": $recess',
        if (edgeLight != null) '"edgeLight": $edgeLight',
      ].join(',');
      return '''
      {"palette":{"base":"#4A5A6A","dark":"#2E3A46","light":"#6C7E90",
                  "accent":"#8A6A3A","eye":"#F5D547","glow":"#3EC6FF",
                  "trim":"#14181C","skin":"#D8AE86"},
       "head":{"base":"skin","brow":"dark","mouth":"dark"},
       "body":{"base":"base"},"arms":{"base":"dark"},"legs":{"base":"dark"},
       "outer":{"garmentStyle":"outline"${extra.isEmpty ? '' : ',$extra'}},
       "shading":"ramp"}
      ''';
    }

    test('默认值：recess 1.9、edgeLight 开（两者都开是观感最佳组）', () {
      const o = RecipeOuter();
      expect(o.recess, 1.9);
      expect(o.edgeLight, isTrue);
    });

    test('不写这两个键时，像素与显式写新默认值完全一致', () async {
      final implicit = await _paintPixels(recipe());
      final explicit =
          await _paintPixels(recipe(recess: 1.9, edgeLight: true));
      expect(implicit, equals(explicit), reason: '默认值不应引入任何像素变化');
    });

    test('显式关掉两个旋钮 → 回到历史行为（可与老皮肤逐像素对齐）', () async {
      final legacy =
          await _paintPixels(recipe(recess: 1.0, edgeLight: false));
      final dflt = await _paintPixels(recipe());
      expect(legacy, isNot(equals(dflt)), reason: '新旧默认必须真的不同');
    });

    test('recess 调高确实会改动像素，但不保证增加色阶档位数', () async {
      // 实测事实（别再按「档位一定变多」写断言）：这套测试角色躯干正面
      // 在 recess 1.0 与 1.9 下都只有 3 个色值档。原因是 recess 只在
      // **已有档位之间**放大偏移，而这一面在 1.0 时档位已打满，再怎么乘
      // 也没有第 4 档可落。这正是四组对照里「单开 sculpt 只涨 5%~10%」的
      // 根因 —— 质感主力是 edgeLight 而不是 recess。
      final lo = await _paintPixels(recipe(recess: 1.0));
      final hi = await _paintPixels(recipe(recess: 1.9));
      expect(hi, isNot(equals(lo)), reason: '调 recess 必须产生可见差异');

      final loT = torsoPixels(lo).length;
      final hiT = torsoPixels(hi).length;
      // 档位数不降就是合理行为（可能持平，也可能在新角色上变多）。
      expect(hiT, greaterThanOrEqualTo(loT));
    });

    test('edgeLight 会在轮廓内侧插入一圈提亮像素', () async {
      final on = await _paintPixels(recipe(edgeLight: true));
      final off = await _paintPixels(recipe(edgeLight: false));

      /// 统计「开与不开之间有变化」的像素数。
      ///
      /// 不能直接数「最亮档出现次数」：反光色和面本身的最高档是同一档色
      /// （`forLight(FaceLight.top)`），一旦某面本来就含有这一档，计数就
      /// 分不出新增的那一圈。逐像素比对两图才准。
      int changedPixels(List<int> a, List<int> b) {
        var n = 0;
        for (var i = 0; i < a.length; i += 4) {
          if (a[i] != b[i] || a[i + 1] != b[i + 1] || a[i + 2] != b[i + 2]) {
            n++;
          }
        }
        return n;
      }

      final changed = changedPixels(off, on);
      expect(changed, greaterThan(0), reason: '开反光必须产生可见的像素变化');
      // 反光只沿轮廓内侧一圈，不该把大面积刷亮。一张 64×64 皮肤里外层
      // 轮廓总长也就一两百像素，给个宽松上限防止实现退化成「整块提亮」。
      expect(changed, lessThan(400), reason: '反光只该落在轮廓内侧一圈');
    });

    test('反光只加在轮廓内侧，不会把整块面刷亮', () async {
      final off = torsoPixels(await _paintPixels(recipe(edgeLight: false)));
      final on = torsoPixels(await _paintPixels(recipe(edgeLight: true)));
      final added = on.difference(off);
      // 外层躯干正面 6×10 的镂空区加一圈边，新增色不应该超过几个。
      expect(added.length, lessThanOrEqualTo(3),
          reason: '反光是同一档色，新增色数应当极少');
    });
  });
}
