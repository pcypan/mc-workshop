/// AI 直绘的**角色目录**：名字 → IR 资产 → 三种配色（抽卡的三张）。
///
/// 这一层是"查表优先"策略的落点。用户只输角色名，这里负责：
///   1. 命中哪个已定稿角色（关键词最长匹配，避免"迪迦"被"奥特曼"抢走）；
///   2. 该角色用哪份 IR；
///   3. 三张候选只差一倍色板覆盖——造型不动，所以不会画出四个不像的杨戬。
///
/// 表里没有的名字不会硬编：返回 null，由上层决定是报"还没做"还是走模型现场写 IR。
/// 硬编一个近似角色比明确说没有更糟——用户会以为引擎就这水平。
library;

import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

import 'direct_skin_engine.dart';

/// 一套配色。键是 IR 里的变量名（`base`/`light`/`gear`…），只覆盖给了的。
class DirectPalette {
  const DirectPalette(this.label, this.colors);

  final String label;
  final Map<String, String> colors;
}

/// 一个可以做直绘的角色。
class DirectSkinEntry {
  const DirectSkinEntry({
    required this.id,
    required this.display,
    required this.ir,
    required this.keys,
    required this.palettes,
    this.capeIr,
  });

  final String id;

  /// 界面上显示的名字（也是落库时的默认名）。
  final String display;

  /// `assets/direct_ir/<ir>.json`
  final String ir;

  /// 披风 IR，没有就是 null。有就一起出，进游戏自动穿戴。
  final String? capeIr;

  /// 命中关键词。匹配时按长度倒序，长的先中。
  final List<String> keys;

  /// 候选配色。第一套是原色（也是唯一保证和 Python 侧一致的）。
  final List<DirectPalette> palettes;
}

/// 已定稿的直绘角色。改这里等于改产品线，新增角色先过 `spec_to_ops --check`。
const List<DirectSkinEntry> kDirectSkins = [
  DirectSkinEntry(
    id: 'erlang-shen',
    display: '杨戬',
    ir: 'erlang-shen',
    capeIr: 'erlang-shen_cape',
    keys: ['杨戬', '二郎神', 'erlang'],
    palettes: [
      // 原色：银甲金冠（和 Python 侧 dump 出来的像素逐字节相同）
      DirectPalette('银甲金冠', {}),
      // 玄甲：甲片压到近黑，金件换冷银，披风转墨——远看是另一个人
      DirectPalette('玄甲银盔', {
        'base': '#2A2E3A',
        'light': '#3C4250',
        'dark': '#191C24',
        'plate': '#3A3F4C',
        'gear': '#C7CBD4',
        'trim': '#C7CBD4',
        'sash': '#4E5670',
        'skirt': '#2F333E',
        'stripe': '#8FA0C0',
        'eye': '#8FA0C0',
        // 第三只眼必须跟盔一起换冷色：它在脸上是最大的一块亮色，
        // 留着金色远看就是一颗金鼻子（第一版就是这么错的）。
        'third_eye': '#7FD8E8',
        'cape': '#171A22',
        'cape_trim': '#C7CBD4',
        'cape_emblem': '#C7CBD4',
      }),
      // 金甲：整件换鎏金，暗部走古铜；板甲压深一档、饰边提亮，
      // 否则 base/plate/trim 三个金挤在同一亮度上，脸会陷进甲里。
      DirectPalette('鎏金战甲', {
        'base': '#C9A24A',
        'light': '#E4C877',
        'dark': '#8E6B24',
        'plate': '#A8762A',
        'gear': '#F7E7A8',
        'trim': '#FFF0B8',
        'sash': '#8E3B2A',
        'skirt': '#7E5A1E',
        'face': '#E3BE8E',
        'stripe': '#FFF0B8',
        'eye': '#7A3B1A',
        'third_eye': '#FFE066',
        'cape': '#7A2E22',
        'cape_trim': '#FFF0B8',
        'cape_emblem': '#FFF0B8',
      }),
    ],
  ),
  DirectSkinEntry(
    id: 'sun-wukong',
    display: '孙悟空',
    ir: 'sun-wukong',
    keys: ['孙悟空', '猴王', '美猴王', 'wukong'],
    palettes: [
      DirectPalette('棕毛金甲', {}),
      // 白毛银甲：猴毛转雪白，甲也一起转银——只换头会像戴了个白帽子
      DirectPalette('白毛银甲', {
        'base': '#D9D2C4',
        'light': '#F2EDE2',
        'dark': '#9C9484',
        'face': '#D9D2C4',
        'ears': '#C8BFAE',
        'muzzle': '#FBF4E6',
        'stripe': '#9C9484',
        'plate': '#B9C0CC',
        'skirt': '#9AA2B0',
        'gear': '#E0B540',
        'sash': '#E0B540',
      }),
      // 玄甲：锁子甲换黑铁，红腰封转朱
      DirectPalette('玄铁甲', {
        'plate': '#4A4C52',
        'skirt': '#3A3C42',
        'trim': '#A8201A',
        'sash': '#E0B540',
        'gear': '#E0B540',
        'light': '#C09258',
      }),
    ],
  ),
  DirectSkinEntry(
    id: 'ultraman-classic',
    display: '初代奥特曼',
    ir: 'ultraman-classic',
    keys: ['初代奥特曼', '初代', '奥特曼'],
    palettes: [DirectPalette('原色', {})],
  ),
  DirectSkinEntry(
    id: 'ultraman-tiga',
    display: '迪迦奥特曼',
    ir: 'ultraman-tiga',
    keys: ['迪迦奥特曼', '迪迦'],
    palettes: [DirectPalette('原色', {})],
  ),
  DirectSkinEntry(
    id: 'ultraman-zero',
    display: '赛罗奥特曼',
    ir: 'ultraman-zero',
    keys: ['赛罗奥特曼', '赛罗'],
    palettes: [DirectPalette('原色', {})],
  ),
  DirectSkinEntry(
    id: 'ultraman-taro',
    display: '泰罗奥特曼',
    ir: 'ultraman-taro',
    keys: ['泰罗奥特曼', '泰罗'],
    palettes: [DirectPalette('原色', {})],
  ),
];

/// 角色名 → 目录项。最长关键词优先，无名可中返回 null。
DirectSkinEntry? directSkinFor(String text) {
  final t = text.trim().toLowerCase();
  if (t.isEmpty) return null;
  DirectSkinEntry? hit;
  var hitLen = 0;
  for (final e in kDirectSkins) {
    for (final k in e.keys) {
      final key = k.toLowerCase();
      if (t.contains(key) && key.length > hitLen) {
        hit = e;
        hitLen = key.length;
      }
    }
  }
  return hit;
}

/// 按配色画一张。IR 一个进程只读一次盘，之后的候选只是换 vars 重算。
///
/// 注意：**原色那套必须一像素不差地等于 Python dump 的图**，这是回归基线；
/// 换配色的那两套只是覆盖变量，走的是同一份 ops，所以造型必然一致。
Future<DirectPaint> renderDirect(
  DirectSkinEntry entry, {
  DirectPalette? palette,
  bool cape = false,
}) async {
  final assetPath = cape ? entry.capeIr : entry.ir;
  if (assetPath == null) throw StateError('${entry.display} 没有披风');
  final raw = await rootBundle.loadString('assets/direct_ir/$assetPath.json');
  final spec = jsonDecode(raw) as Map<String, dynamic>;
  if (palette != null && palette.colors.isNotEmpty) {
    final vars = (spec['vars'] as Map<String, dynamic>?) ?? {};
    vars.addAll(palette.colors);
    spec['vars'] = vars;
  }
  return DirectSkinEngine.render(spec);
}

/// 自检：尺寸对不对、是不是画空了。比模型审查便宜也比它可靠。
///
/// 覆盖率两个档位不是拍脑袋：皮肤是 64×64 的整张图集，正常 0.40~0.46；
/// 披风是 64×32，只有前 22 列有内容（10×16 外片 + 10×16 内片 + 边条），
/// 实测 0.182 —— 用皮肤的 20% 下限去卡披风会稳定误报，第一版就这么红的。
String? checkDirectPaint(DirectPaint paint, {bool cape = false}) {
  if (cape) {
    if (paint.width != 64 || paint.height != 32) {
      return '披风必须是 64×32，实际 ${paint.width}×${paint.height}';
    }
  } else {
    final ok = paint.width == 64 &&
        (paint.height == 32 || paint.height == 64 || paint.height == 128);
    if (!ok) return '皮肤必须是 64×32/64/128，实际 ${paint.width}×${paint.height}';
  }
  final cov = paint.coverage;
  final lo = cape ? 0.08 : 0.20;
  final hi = cape ? 0.60 : 0.85;
  if (cov < lo) {
    return '覆盖率仅 ${(cov * 100).toStringAsFixed(1)}%，像是没画出来';
  }
  if (cov > hi) {
    return '覆盖率 ${(cov * 100).toStringAsFixed(1)}%，铺满了整张图';
  }
  if (!cape && cov > 0) {
    // 头部正面必须有人脸/面罩，否则就是"光头"或整块空白。
    var solid = 0;
    for (var y = 8; y < 16; y++) {
      for (var x = 8; x < 16; x++) {
        if (paint.rgba[(y * paint.width + x) * 4 + 3] != 0) solid++;
      }
    }
    if (solid < 40) return '头部正面只有 $solid/64 像素，脸是空的';
  }
  return null;
}
