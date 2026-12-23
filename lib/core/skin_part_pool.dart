/// 真实皮肤部件池：从 588 张 NameMC 皮肤挖出的眼睛/衣领/下摆小件。
///
/// 部件存的是**相对模板**（明度档 l、相对色相 h、相对饱和 s、alpha），不是死色。
/// 这样重着色时给一个基色，就能还原"高光/主色/描边"的层次，换色不散架。
/// 资产由 `tools/build_skin_part_pool.py` 生成，本机离线、不联网。
library;

import 'dart:convert';
import 'dart:isolate' show Isolate;
import 'dart:typed_data';

import 'package:material_ui/material_ui.dart' show Color, HSLColor;
import 'package:flutter/services.dart' show rootBundle;

/// 部件类别：从真实皮肤挖出的局部贴片（内层小块 + 外层半透明片）。
/// 不做整面（头正/身正整块填满，属整块替换，不是贴片）。
/// 每类的 [w]/[h] 与挖件脚本 tools/build_skin_part_pool.py 的 REGIONS 一致，
/// [anchorX]/[anchorY] 是贴入 64×64 缓冲时的默认左上角。
enum SkinPartCategory {
  // 内层·头
  brow('brow', '眉毛', 8, 2, 8, 8),
  eye('eye', '眼睛', 8, 4, 8, 10),
  mouth('mouth', '嘴鼻', 8, 2, 8, 14),
  // 内层·躯干
  collar('collar', '衣领', 8, 3, 20, 20),
  chest('chest', '胸腹', 8, 6, 20, 23),
  hem('hem', '下摆', 8, 3, 20, 29),
  // 内层·四肢（右臂/右腿在 y16 区，左臂/左腿在 y48 区——两套独立 UV）
  sleeve('sleeve', '右臂短袖', 4, 4, 44, 20),
  glove('glove', '右手套', 4, 3, 44, 29),
  belt('belt', '右腿腰带', 4, 3, 4, 20),
  shoe('shoe', '右鞋', 4, 3, 4, 29),
  leftSleeve('leftSleeve', '左臂短袖', 4, 4, 36, 52),
  leftGlove('leftGlove', '左手套', 4, 3, 36, 61),
  leftBelt('leftBelt', '左腿腰带', 4, 3, 20, 52),
  leftShoe('leftShoe', '左鞋', 4, 3, 20, 61),
  // 外层·帽子
  hatTop('hatTop', '帽顶', 8, 8, 40, 0),
  // 帽子层六面 = 头层 +32：top(40,0) right(32,8) front(40,8) left(48,8) back(56,8)。
  // 旧值是 hatFront(32,8) / hatSide(40,8)，标签与 UV 面正好对调——点"帽檐"
  // 花纹会长在帽子侧面，点"帽侧"长在正面。
  hatFront('hatFront', '帽子正面', 8, 8, 40, 8),
  hatSide('hatSide', '帽子侧面', 8, 8, 32, 8),
  hatBack('hatBack', '帽后', 8, 8, 56, 8),
  // 外层·衣袖/裤（左右各一套）
  jacket('jacket', '外套', 8, 6, 20, 36),
  outerSleeve('outerSleeve', '右臂外袖', 4, 6, 44, 36),
  pants('pants', '右腿外裤', 4, 6, 4, 36),
  leftOuterSleeve('leftOuterSleeve', '左臂外袖', 4, 6, 52, 52),
  leftPants('leftPants', '左腿外裤', 4, 6, 4, 52),
  // 整面：完整 UV 面，整块替换（区别于上方"透明不覆盖"的贴片）
  headFace('headFace', '整面·头正', 8, 8, 8, 8),
  headSide('headSide', '整面·头侧', 8, 8, 0, 8),
  headBack('headBack', '整面·头后', 8, 8, 24, 8),
  bodyFront('bodyFront', '整面·身正', 8, 12, 20, 20),
  bodyBack('bodyBack', '整面·身背', 8, 12, 32, 20),
  armFront('armFront', '整面·右臂正', 4, 12, 44, 20),
  legFront('legFront', '整面·右腿正', 4, 12, 4, 20),
  leftArmFront('leftArmFront', '整面·左臂正', 4, 12, 36, 52),
  leftLegFront('leftLegFront', '整面·左腿正', 4, 12, 20, 52);

  const SkinPartCategory(
    this.wire,
    this.label,
    this.w,
    this.h,
    this.anchorX,
    this.anchorY,
  );
  final String wire;
  final String label;
  final int w;
  final int h;
  final int anchorX;
  final int anchorY;

  static SkinPartCategory fromWire(String s) =>
      values.firstWhere((c) => c.wire == s, orElse: () => SkinPartCategory.eye);

  /// 该部件适合贴在哪个身体部位（用于落笔联想）。
  List<String> get regions => switch (this) {
        SkinPartCategory.brow ||
        SkinPartCategory.eye ||
        SkinPartCategory.mouth ||
        SkinPartCategory.hatTop ||
        SkinPartCategory.hatFront ||
        SkinPartCategory.hatSide ||
        SkinPartCategory.hatBack =>
          const ['head'],
        SkinPartCategory.collar ||
        SkinPartCategory.chest ||
        SkinPartCategory.hem ||
        SkinPartCategory.jacket =>
          const ['body'],
        SkinPartCategory.sleeve ||
        SkinPartCategory.glove ||
        SkinPartCategory.outerSleeve ||
        SkinPartCategory.leftSleeve ||
        SkinPartCategory.leftGlove ||
        SkinPartCategory.leftOuterSleeve =>
          const ['arms'],
        SkinPartCategory.belt ||
        SkinPartCategory.shoe ||
        SkinPartCategory.pants ||
        SkinPartCategory.legFront ||
        SkinPartCategory.leftBelt ||
        SkinPartCategory.leftShoe ||
        SkinPartCategory.leftPants ||
        SkinPartCategory.leftLegFront =>
          const ['legs'],
        SkinPartCategory.headFace ||
        SkinPartCategory.headSide ||
        SkinPartCategory.headBack =>
          const ['head'],
        SkinPartCategory.bodyFront ||
        SkinPartCategory.bodyBack =>
          const ['body'],
        SkinPartCategory.armFront ||
        SkinPartCategory.leftArmFront =>
          const ['arms'],
      };

  /// 是否为整面（整块替换，区别于透明不覆盖的贴片）。
  bool get isPanel => switch (this) {
        SkinPartCategory.headFace ||
        SkinPartCategory.headSide ||
        SkinPartCategory.headBack ||
        SkinPartCategory.bodyFront ||
        SkinPartCategory.bodyBack ||
        SkinPartCategory.armFront ||
        SkinPartCategory.legFront ||
        SkinPartCategory.leftArmFront ||
        SkinPartCategory.leftLegFront =>
          true,
        _ => false,
      };

  /// 镜像落点：四肢部件镜像时贴到对侧身体的 UV 锚点。
  /// 左右臂/腿不是同一块的左右翻转，而是 y16 / y48 两个独立 UV 区，
  /// 所以不能只在块内翻像素——必须换锚点。非四肢（脸/身/帽）返回 null。
  (int, int)? get mirrorAnchor => switch (this) {
        SkinPartCategory.sleeve => (36, 52),
        SkinPartCategory.glove => (36, 61),
        SkinPartCategory.belt => (20, 52),
        SkinPartCategory.shoe => (20, 61),
        SkinPartCategory.outerSleeve => (52, 52),
        SkinPartCategory.pants => (4, 52),
        SkinPartCategory.armFront => (36, 52),
        SkinPartCategory.legFront => (20, 52),
        SkinPartCategory.leftSleeve => (44, 20),
        SkinPartCategory.leftGlove => (44, 29),
        SkinPartCategory.leftBelt => (4, 20),
        SkinPartCategory.leftShoe => (4, 29),
        SkinPartCategory.leftOuterSleeve => (44, 36),
        SkinPartCategory.leftPants => (4, 36),
        SkinPartCategory.leftArmFront => (44, 20),
        SkinPartCategory.leftLegFront => (4, 20),
        _ => null,
      };
}

/// 一个像素的模板：l 明度档(-2..2)、h 相对色相偏移(度)、s 相对饱和(0..2)、a alpha。
class SkinPartPixel {
  const SkinPartPixel(this.l, this.h, this.s, this.a)
      : assert(l >= -2 && l <= 2),
        assert(s >= 0 && s <= 2);

  final int l;
  final int h;
  final int s;
  final int a;

  bool get transparent => a < 8;
}

class SkinPart {
  SkinPart({
    required this.id,
    required this.category,
    required this.w,
    required this.h,
    required this.baseHue,
    required this.baseSat,
    required this.baseLight,
    required this.pixels,
  });

  final String id;
  final SkinPartCategory category;
  final int w;
  final int h;
  final double baseHue;
  final double baseSat;
  final double baseLight;
  final List<SkinPartPixel> pixels;

  bool get hasStructure => pixels.any((p) => !p.transparent && p.l != 0);

  static SkinPart fromJson(Map<String, dynamic> j) {
    final cat = SkinPartCategory.fromWire(j['category'] as String? ?? 'eye');
    final base = (j['base'] as Map<String, dynamic>?) ?? const {};
    final raw = (j['pixels'] as List?) ?? const [];
    return SkinPart(
      id: j['id'] as String? ?? 'part',
      category: cat,
      w: (j['w'] as num?)?.toInt() ?? cat.w,
      h: (j['h'] as num?)?.toInt() ?? cat.h,
      baseHue: (base['h'] as num?)?.toDouble() ?? 0,
      baseSat: (base['s'] as num?)?.toDouble() ?? 0,
      baseLight: (base['l'] as num?)?.toDouble() ?? 128,
      pixels: raw.map((e) {
        final m = e as Map<String, dynamic>;
        return SkinPartPixel(
          (m['l'] as num?)?.toInt() ?? 0,
          (m['h'] as num?)?.toInt() ?? 0,
          (m['s'] as int?) ?? 0,
          (m['a'] as int?) ?? 0,
        );
      }).toList(growable: false),
    );
  }
}

/// 部件池：一次加载，全程复用。
class SkinPartPool {
  SkinPartPool(this._byCategory, [Map<String, List<SkinKit>>? shells])
      : _shells = shells ?? const {};

  final Map<SkinPartCategory, List<SkinPart>> _byCategory;

  factory SkinPartPool.fromJson(Map<String, dynamic> root) {
    final cats = root['categories'] as Map<String, dynamic>? ?? const {};
    final map = <SkinPartCategory, List<SkinPart>>{};
    for (final entry in cats.entries) {
      final cat = SkinPartCategory.fromWire(entry.key);
      final list = (entry.value as List? ?? const [])
          .map((e) => SkinPart.fromJson(e as Map<String, dynamic>))
          .toList(growable: false);
      map[cat] = list;
    }
    final shellMap = <String, List<SkinKit>>{};
    final shells = root['shells'] as Map<String, dynamic>? ?? const {};
    for (final entry in shells.entries) {
      shellMap[entry.key] = (entry.value as List? ?? const [])
          .map((e) => SkinKit.fromJson(e as Map<String, dynamic>))
          .toList(growable: false);
    }
    return SkinPartPool(map, shellMap);
  }

  static Future<SkinPartPool> load() async {
    final raw = await rootBundle.loadString('assets/skin_part_pool.json');
    return fromJsonStringAsync(raw);
  }

  static SkinPartPool fromJsonString(String raw) =>
      SkinPartPool.fromJson(jsonDecode(raw) as Map<String, dynamic>);

  /// 解析走 isolate：主线程只保留对象构建这一步。
  ///
  /// 实测（release AOT，3.88MB / 1280 件）：整体约 110ms，其中 asset 读取仅
  /// 3ms，剩下全压在主线程；再拆一层是 `jsonDecode` 85ms + 对象构建 17ms。
  /// 所以只把 decode 移出去——**整池跨 isolate 反而更差**，那要把 1280 个
  /// 部件连同每片的像素模板全部重建一遍传回来。
  ///
  /// 移走 decode 后主线程同步段降到 15–20ms（不到两帧），进手绘器的转场
  /// 动画不再被打断。`jsonDecode` 的产物是纯 Map，可跨 isolate 传递；
  /// `SkinPart` 里也只有 String/int/double/枚举，不含 Flutter 对象。
  static Future<SkinPartPool> fromJsonStringAsync(String raw) async {
    final decoded = await Isolate.run(() => jsonDecode(raw));
    return SkinPartPool.fromJson(decoded as Map<String, dynamic>);
  }

  List<SkinPart> get(SkinPartCategory cat) => _byCategory[cat] ?? const [];

  int get count => _byCategory.values.fold(0, (n, l) => n + l.length);

  /// 联动壳：按 name 取整套。
  List<SkinKit> shells(String name) =>
      (_shells[name] ?? const []).toList(growable: false);

  int get shellCount => _shells.values.fold(0, (n, l) => n + l.length);

  final Map<String, List<SkinKit>> _shells;
}

/// 联动壳：从同一张皮肤挖出的一整套面（帽/外套/外袖/外裤各六面）。
/// 换色时六面共享一个基色，保证配套；贴入时逐面贴到各自锚点。
class SkinKit {
  SkinKit({
    required this.id,
    required this.name,
    required this.baseHue,
    required this.baseSat,
    required this.baseLight,
    required this.faces,
  });

  final String id;
  final String name;
  final double baseHue;
  final double baseSat;
  final double baseLight;
  final List<KitFace> faces;

  static SkinKit fromJson(Map<String, dynamic> j) {
    final base = (j['base'] as Map<String, dynamic>?) ?? const {};
    final rawFaces = (j['faces'] as List?) ?? const [];
    return SkinKit(
      id: j['id'] as String? ?? 'kit',
      name: j['name'] as String? ?? '',
      baseHue: (base['h'] as num?)?.toDouble() ?? 0,
      baseSat: (base['s'] as num?)?.toDouble() ?? 0,
      baseLight: (base['l'] as num?)?.toDouble() ?? 128,
      faces: rawFaces
          .where((e) => e != null)
          .map((e) => KitFace.fromJson(e as Map<String, dynamic>))
          .toList(growable: false),
    );
  }
}

/// 壳的一个面：锚点 + 尺寸 + 相对模板像素。
class KitFace {
  KitFace({
    required this.wire,
    required this.anchorX,
    required this.anchorY,
    required this.w,
    required this.h,
    required this.pixels,
  });

  final String wire;
  final int anchorX;
  final int anchorY;
  final int w;
  final int h;
  final List<SkinPartPixel> pixels;

  static KitFace fromJson(Map<String, dynamic> j) {
    final anchor = (j['anchor'] as List?) ?? const [0, 0];
    final raw = (j['pixels'] as List?) ?? const [];
    return KitFace(
      wire: j['wire'] as String? ?? '',
      anchorX: (anchor[0] as num?)?.toInt() ?? 0,
      anchorY: (anchor[1] as num?)?.toInt() ?? 0,
      w: (j['w'] as num?)?.toInt() ?? 0,
      h: (j['h'] as num?)?.toInt() ?? 0,
      pixels: raw.map((e) {
        final m = e as Map<String, dynamic>;
        return SkinPartPixel(
          (m['l'] as num?)?.toInt() ?? 0,
          (m['h'] as num?)?.toInt() ?? 0,
          (m['s'] as int?) ?? 0,
          (m['a'] as int?) ?? 0,
        );
      }).toList(growable: false),
    );
  }
}

/// 换色：把模板按目标基色还原成 RGBA 像素。
///
/// [base] 决定主色相/饱和/明度，模板的 l 档叠在基色明度上（每档 0.09），
/// h/s 是相对偏移，所以"瞳孔比眼白暗两档"这类层次会保留。
/// [shadeStep] 每档明度跨度，默认 0.09。
Uint8List recolorPart(
  SkinPart part,
  int baseColor, {
  double shadeStep = 0.09,
  double saturation = 1.0,
}) =>
    _recolorPixels(
      part.pixels,
      HSLColor.fromColor(_rgb(baseColor)),
      shadeStep: shadeStep,
      saturation: saturation,
    );

/// 把一组相对模板像素按同一基色还原成 RGBA。recolorPart / recolorKit 共用。
Uint8List _recolorPixels(
  List<SkinPartPixel> pixels,
  HSLColor base, {
  double shadeStep = 0.09,
  double saturation = 1.0,
}) {
  final out = Uint8List(pixels.length * 4);
  for (var i = 0; i < pixels.length; i++) {
    final p = pixels[i];
    final o = i * 4;
    if (p.transparent) continue;
    final hsl = HSLColor.fromAHSL(
      1.0,
      (base.hue + p.h + 360) % 360,
      (base.saturation * saturation * p.s).clamp(0.0, 1.0),
      (base.lightness + p.l * shadeStep).clamp(0.0, 1.0),
    );
    final c = hsl.toColor();
    out[o] = (c.r * 255.0).round().clamp(0, 255);
    out[o + 1] = (c.g * 255.0).round().clamp(0, 255);
    out[o + 2] = (c.b * 255.0).round().clamp(0, 255);
    out[o + 3] = p.a;
  }
  return out;
}

Color _rgb(int argb) => Color(argb);

/// 把重着色后的部件贴进 64×64 RGBA 缓冲。透明像素不覆盖已有内容。
/// [mirror] 左右翻转。[anchorX]/[anchorY] 是部件左上角在目标上的位置。
void placePart(
  Uint8List buffer,
  Uint8List partPixels, {
  required int w,
  required int h,
  required int anchorX,
  required int anchorY,
  bool mirror = false,
}) {
  for (var y = 0; y < h; y++) {
    final ty = anchorY + y;
    if (ty < 0 || ty >= 64) continue;
    for (var x = 0; x < w; x++) {
      final sx = mirror ? w - 1 - x : x;
      final tx = anchorX + x;
      if (tx < 0 || tx >= 64) continue;
      final so = (y * w + sx) * 4;
      final alpha = partPixels[so + 3];
      if (alpha < 8) continue;
      final to = (ty * 64 + tx) * 4;
      buffer[to] = partPixels[so];
      buffer[to + 1] = partPixels[so + 1];
      buffer[to + 2] = partPixels[so + 2];
      buffer[to + 3] = alpha;
    }
  }
}

/// 联动壳换色：整套六面共享 [baseColor] 基色，各面保留自己的明暗档。
/// 返回每面重着色后的 RGBA，顺序与 [kit.faces] 一致。
List<Uint8List> recolorKit(
  SkinKit kit,
  int baseColor, {
  double shadeStep = 0.09,
  double saturation = 1.0,
}) {
  final base = HSLColor.fromColor(_rgb(baseColor));
  return kit.faces
      .map((f) => _recolorPixels(
            f.pixels,
            base,
            shadeStep: shadeStep,
            saturation: saturation,
          ))
      .toList(growable: false);
}

/// 联动壳贴入：把六面按各自锚点贴进 64×64 缓冲，透明处不覆盖。
/// [colored] 顺序须与 [kit.faces] 一致（来自 [recolorKit]）。
/// [mirror] 是**整组镜像**：right↔left 两面对调锚点（前后/顶底不动），
/// 不是每面内部左右翻转——后者会把 right 面的内容翻了却还贴在 right，是错的。
void placeKit(
  Uint8List buffer,
  SkinKit kit,
  List<Uint8List> colored, {
  bool mirror = false,
}) {
  // wire → 对调后的目标锚点。非镜像时用自身锚点。
  final anchorByWire = <String, (int, int)>{
    for (final f in kit.faces) f.wire: (f.anchorX, f.anchorY)
  };
  const swap = {'right': 'left', 'left': 'right'};
  for (var i = 0; i < kit.faces.length; i++) {
    final f = kit.faces[i];
    final targetWire = mirror ? (swap[f.wire] ?? f.wire) : f.wire;
    final (ax, ay) = anchorByWire[targetWire] ?? (f.anchorX, f.anchorY);
    placePart(
      buffer,
      colored[i],
      w: f.w,
      h: f.h,
      anchorX: ax,
      anchorY: ay,
      mirror: false,
    );
  }
}

/// 64×64 贴图坐标 → 身体部位（用于落笔联想）。
///
/// 用简化的 UV 分区而非精确 SURFACES：联想只需要知道"在头/身/四肢哪一块"，
/// 精确边界没意义还会让规则变脆。y<16 头，16<=y<32 身/臂，y>=32 腿。
String regionAt(int x, int y) {
  if (x < 0 || x >= 64 || y < 0 || y >= 64) return '';
  if (y < 16) return 'head';
  if (y < 32) {
    if (x < 16 || x >= 36) return 'arms';
    return 'body';
  }
  return 'legs';
}

/// 落笔联想：按"部位是否适用 + 色相接近度"给部件排序，返回前 [limit] 个。
///
/// [region] 是身体部位 wire（head/body/arms/legs）；[brushColor] 是当前画笔色。
/// 部位不匹配的部件排后面但仍保留（用户可能想破例用），色相越接近越靠前。
List<SkinPart> suggestParts(
  SkinPartPool pool, {
  required String region,
  required int brushColor,
  int limit = 8,
}) {
  final hue = HSLColor.fromColor(_rgb(brushColor)).hue;
  final scored = <(SkinPart, double)>[];
  for (final cat in SkinPartCategory.values) {
    final fit = cat.regions.contains(region) ? 0.0 : 100.0;
    for (final p in pool.get(cat)) {
      // 中性色部件（黑/白/灰的描边、纯色块）的 baseHue 被记成 0，也就是红色。
      // 直接比色相会让它们永远排到"红色画笔"那一侧——中性色其实配任何画笔色
      // 都成立，所以给一个居中的固定距离：排在"色相匹配的部件"之后、
      // "色相冲突的部件"之前，而不是被当成红色。
      final gap = p.baseSat < 0.12 ? 60.0 : (p.baseHue - hue).abs();
      final hueGap = gap > 180 ? 360 - gap : gap;
      scored.add((p, fit + hueGap));
    }
  }
  scored.sort((a, b) => a.$2.compareTo(b.$2));
  return scored.take(limit).map((e) => e.$1).toList(growable: false);
}
