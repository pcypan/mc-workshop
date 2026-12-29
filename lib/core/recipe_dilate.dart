part of 'recipe_generator.dart';

/// 帽子的配额稀释，只做一件很小的事：把一部分 `cap` 改判成 `hair`。
///
/// 实测 100 条里 hatStyle 是 cap 89 条。帽子画在**外层贴图**上，正面会盖住
/// 内层头部的上两行——内层发型再怎么拉开花样，观感上也被同一顶帽子压平了。
///
/// 只动 cap 的两个理由：
///   1. 它是模型的默认安全值，多数日常角色本来就不该戴帽子；
///   2. helmet（安全帽/铁盔）、hood（兜帽）是描述真正驱动的，护士帽/厨师帽
///      这类职业标识也靠 cap 表达，所以保留 78%，只放 22% 出来。
String dilateHatBudget(String style, String name) {
  if (style != 'cap') return style;
  var h = 2166136261;
  for (var i = 0; i < name.length; i++) {
    h = ((h ^ name.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  final h2 = (h * 1103515245 + 12345) & 0x7fffffff;
  final t = ((h2 ~/ 11) ^ (h2 ~/ 401)) % 100;
  return t < 78 ? 'cap' : 'hair';
}

/// 发型的配额稀释。这是把「头部差异度」拉起来的主要杠杆。
///
/// 实测 100 条配方：hairStyle 是 short 46 / bob 22，两档占 68%；再叠加
/// hatStyle 里 cap 占 89%，头部正面最上面三四行（也就是一半的头）永远是
/// 「一顶帽子 + 一层齐刘海」。逐格量化出来的明暗结构差 0.274，真人 0.375，
/// 「几乎同一张脸」的配对占比 3.2%，真人只有 0.9%。
///
/// 真人依据（`Output/hair_profile.py`，115 张能判出肤色的样本）：额头被头发
/// 盖住 0 行占 34%、1 行 32%、2 行 19%、3 行 25%。而渲染器旧 12 档里
/// frontRows 最小是 1，"完全不遮额头"这一大群人根本没有对应画法，所以新增
/// 了 swept（front=0）。
///
/// 取舍：short 是模型的「安全默认」，但它语义中性（不承载「寸头」这种强描述），
/// 改成 crop 更短、side 侧分、long 长发都不会毁掉角色；而 none（光头）、
/// mohawk、bun、bang 这些是被描述真正驱动的，一律放行不碰。
String dilateHairBudget(String style, String name) {
  if (style != 'short' && style != 'bob') return style;
  var h = 2166136261;
  for (var i = 0; i < name.length; i++) {
    h = ((h ^ name.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  final h2 = (h * 1103515245 + 12345) & 0x7fffffff;
  var t = ((h2 ~/ 11) ^ (h2 ~/ 401)) % 100;
  const table = [
    // 非齐刘海一组合计 47：真人绝大多数刘海不是一条水平线（偏分 14+12、
    // 中分开缝 10、碎刘海 10、后梳露额 10），这是「脸以上都长得一样」的
    // 主因——旧表里 8 列同一高度占了 90%。
    ['short', 14],
    ['part', 14],
    ['partR', 12],
    ['curtain', 10],
    ['wispy', 10],
    ['swept', 10],
    ['bang', 8],
    ['bob', 8],
    ['crop', 6],
    ['side', 4],
    // 长发改变角色设定较多，只给很小的份额。
    ['long', 2],
    ['longpart', 1],
    ['longpartR', 1],
  ];
  for (final e in table) {
    final w = e[1] as int;
    if (t < w) return e[0] as String;
    t -= w;
  }
  return 'short';
}

/// 发型形状档：把「发长 / 发量」从固定 0 散成一小组离散档位。
///
/// 之前每个 hairStyle 只有一套几何（表里写死的正面/两鬓/后脑行数），模型又
/// 从不写这两个字段，于是同一种发型的所有角色轮廓像素级一样——这是「特征
/// 多样性」缺失的主因之一。这里按角色名做 FNV 散列取档：同一角色每次生成
/// 稳定，不同角色能拉开。短发系几乎不动发长，硬拉成过肩会直接毁掉设定。
({double length, double volume}) dilateHairShape(String style, String name) {
  if (style == 'none' || style.isEmpty) {
    return (length: 0.0, volume: 0.0);
  }
  var h = 2166136261;
  for (var i = 0; i < name.length; i++) {
    h = ((h ^ name.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  final h2 = (h * 1103515245 + 12345) & 0x7fffffff;
  final t = ((h2 ~/ 7) ^ (h2 ~/ 233)) & 0x7fffffff;

  const longSide = {
    'bob', 'long', 'longpart', 'longpartR', 'curtain', 'ponytail',
    'twintail', 'messy', 'wispy',
  };
  const midSide = {'part', 'partR', 'side', 'bang', 'hair', 'bun'};

  final List<double> lenLadder;
  if (longSide.contains(style)) {
    lenLadder = const [0.0, 0.2, 0.35, 0.5];
  } else if (midSide.contains(style)) {
    lenLadder = const [0.0, 0.0, 0.15, 0.3];
  } else {
    lenLadder = const [0.0, 0.0, 0.0, 0.15];
  }
  // 发量上限压在 +0.35（正面发际线最多再压一行），下限 -0.5（露一行额头）：
  // 再往上会把眼睛盖住，再往下就是「剃了鬓角」。
  const volLadder = [-0.5, -0.25, 0.0, 0.25, 0.35];

  return (
    length: lenLadder[t % lenLadder.length],
    volume: volLadder[(t ~/ 5) % volLadder.length],
  );
}

/// 五官形状档：嘴宽 / 眼距。
///
/// 嘴宽本身已按角色名抽真人分布（6px 57%、2px 13%…），但「抽」出来的是运气，
/// 配方层没法按设定主动调；眼距则完全没散过——所有角色都是 x9–10 / x13–14，
/// 把 30 张自研皮肤的头部正面叠起来就是一个清晰的黑框。
///
/// 这里按名字散两档，全部是 ±1px 级别的微调：嘴宽 ±0.5（约 ±1px），
/// 眼距 20% 外扩 / 20% 内收（内收时眼宽同时收到 1px，避免粘连）。
({double mouthWidth, double eyeGap}) dilateFaceShape(String name) {
  var h = 2166136261;
  for (var i = 0; i < name.length; i++) {
    h = ((h ^ name.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  final h2 = (h * 1103515245 + 12345) & 0x7fffffff;
  final t = ((h2 ~/ 13) ^ (h2 ~/ 397)) & 0x7fffffff;
  const mouthLadder = [-0.5, 0.0, 0.5, 0.5];
  const gapLadder = [0.0, 0.0, 1.0, -1.0];
  return (
    mouthWidth: mouthLadder[t % mouthLadder.length],
    eyeGap: gapLadder[(t ~/ 7) % gapLadder.length],
  );
}

/// 发色明度下限：把「纯黑」抬成「有明度的深色」。
///
/// 依据（`Output/hair_color_profile.py`，取「露额那一行正上方的像素」当发色，
/// 避开了帽檐/头盔，NameMC 55 张可判）：
///
///   明度档        真人        重绘后 250 条
///   <0.10 纯黑    16.4%       26.1%
///   0.10-0.22     16.4%       29.4%
///   0.22-0.38     25.5%       19.4%
///   0.38-0.55     18.2%       11.8%
///   >0.55         23.6%       13.3%
///   中位          0.328       0.189
///
/// 纯黑叠上 swept/long 这类大面积发型，头顶直接糊成一整块：暗像素占比
/// 0.344 → 0.375，平均亮度 0.463 → 0.429，最暗的几张到 0.72（几乎全黑）。
///
/// 这里**只抬底、不换色**：明度 <0.105 才动手，抬到 0.13–0.19，色相原样
/// 保留；本来就无彩的纯黑按名字稳定给一个深色系（深棕 / 蓝灰 / 橄榄灰 /
/// 紫灰）。所以「黑发」仍然读作黑发，只是不再是死黑，光照和接缝才画得出来。
/// 明度已经够的（>=0.105）一律原样返回，配额上调留给扩写侧的发色枚举。
String liftHairTone(String hex, String name) {
  final m = RegExp(r'^#([0-9A-Fa-f]{6})$').firstMatch(hex.trim());
  if (m == null) return hex;
  var r = int.parse(m.group(1)!.substring(0, 2), radix: 16);
  var g = int.parse(m.group(1)!.substring(2, 4), radix: 16);
  var b = int.parse(m.group(1)!.substring(4, 6), radix: 16);
  double lum(int rr, int gg, int bb) =>
      (0.299 * rr + 0.587 * gg + 0.114 * bb) / 255.0;
  final tone = lum(r, g, b);

  var h = 2166136261;
  final key = '${name}_hairTone';
  for (var i = 0; i < key.length; i++) {
    h = ((h ^ key.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  // 0.085–0.105 是「已经读得出是黑发」的区间，原样保留；
  // <0.085 也只抬 60%：真人样本里纯黑（<0.10）本来就有 16.4%，全抬掉会让
  // 深色系角色集体变浅，反而比真人更不像。
  if (tone >= 0.085) return hex;
  if (h % 100 < 40) return hex;
  final target = 0.13 + (h % 7) * 0.01; // 0.13 .. 0.19

  final mx = [r, g, b].reduce((a, c) => a > c ? a : c);
  final mn = [r, g, b].reduce((a, c) => a < c ? a : c);
  final sat = mx == 0 ? 0.0 : (mx - mn) / mx;
  if (sat < 0.12) {
    // 无彩的纯黑/深灰：按名字稳定挑一个深色系，别让所有人都是同一种黑
    const palette = [
      [0x2E, 0x22, 0x1A], // 深棕
      [0x23, 0x26, 0x2E], // 蓝灰
      [0x22, 0x28, 0x22], // 橄榄灰
      [0x28, 0x22, 0x2A], // 紫灰
    ];
    final p = palette[(h ~/ 7) % palette.length];
    r = p[0];
    g = p[1];
    b = p[2];
  }
  final cur = lum(r, g, b);
  final k = target / (cur < 0.01 ? 0.01 : cur);
  int ch(int c) => (c * k).round().clamp(0, 255);
  String hx(int c) => c.toRadixString(16).padLeft(2, '0').toUpperCase();
  return '#${hx(ch(r))}${hx(ch(g))}${hx(ch(b))}';
}

/// 发色明度上移配额：把深色区里的一部分推到「中明度」。
///
/// 抬底之后配方层的发色分布仍是：<0.22 占 71%（真人 32.8%），0.22–0.38 只
/// 6.8%（真人 25.5%），0.38–0.55 是 0%（真人 18.2%）。深色偏多一半是题材
/// 造成的（暗影骑士、深色刺客），但深色扎堆也让整批皮肤读起来都「暗沉」。
///
/// 这里只对 0.105–0.22 这一段按名字稳定抽 45% 上移到 0.23–0.33，色相原样
/// 保留（深炭→深栗、深蓝→雾蓝），>0.22 和 <0.105 一律不碰——后者是角色
/// 设定真正写死的黑，前者已经够亮。
String dilateHairToneBudget(String hex, String name) {
  final m = RegExp(r'^#([0-9A-Fa-f]{6})$').firstMatch(hex.trim());
  if (m == null) return hex;
  var r = int.parse(m.group(1)!.substring(0, 2), radix: 16);
  var g = int.parse(m.group(1)!.substring(2, 4), radix: 16);
  var b = int.parse(m.group(1)!.substring(4, 6), radix: 16);
  double lum(int rr, int gg, int bb) =>
      (0.299 * rr + 0.587 * gg + 0.114 * bb) / 255.0;
  final tone = lum(r, g, b);
  if (tone < 0.105 || tone >= 0.22) return hex;

  var h = 2166136261;
  final key = '${name}_hairLift';
  for (var i = 0; i < key.length; i++) {
    h = ((h ^ key.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  if (h % 100 >= 45) return hex;
  final target = 0.23 + (h % 11) * 0.01; // 0.23 .. 0.33
  final k = target / tone;
  int ch(int c) => (c * k).round().clamp(0, 255);
  String hx(int c) => c.toRadixString(16).padLeft(2, '0').toUpperCase();
  return '#${hx(ch(r))}${hx(ch(g))}${hx(ch(b))}';
}

/// 发色「中段减压」：把 0.22–0.38 这一段按名字稳定抽 45% 推出去。
///
/// 为什么需要（2026-12-14 实测）：扩写侧加入五条真人画像范例后，发色分布
/// 从 0/44/37/11/7 变成 4/21/46/7/21（纯黑/深/中/浅/亮），中位 0.225→0.353，
/// 与真人的 KL 0.694→0.246。但「中」这一段反而涨到 46%（真人 25%），浅只有
/// 7%（真人 18%）——模型不是在增加多样性，是在有限的颜色词里重新分配，而它
/// 对「咖啡色/深棕」这个区间有硬偏好。第二轮试着在范例里补中浅带（light
/// chestnut + ash brown + "中间带占三分之一"），浅档确实 7%→14%，但中段被
/// 顶到 54%、亮段压到 14%，KL 反而涨到 0.532，已回退。
///
/// 所以这一段交给代码，和 [dilateHairToneBudget] 同构但方向相反：抽走的中段
/// 里 75% 推到浅（0.40–0.52）、25% 推到亮（0.56–0.64），**不往深推**——深档
/// 已经是 21%（真人 16%），再压深只会让整批更暗。色相按比例缩放保留，
/// 深棕→浅栗、深蓝→雾蓝，不会变成另一个色系。
///
/// 抽 45% 这个数是按当前 46% 的中段反解的：46% × 0.55 = 25%，落在真人
/// 25.5% 附近；推出去的 21% 按 3:1 分给浅和亮，得到 浅 23%/亮 26%，
/// 对真人 18%/24% 略多但不越界。
String dilateHairMidBudget(String hex, String name) {
  final m = RegExp(r'^#([0-9A-Fa-f]{6})$').firstMatch(hex.trim());
  if (m == null) return hex;
  var r = int.parse(m.group(1)!.substring(0, 2), radix: 16);
  var g = int.parse(m.group(1)!.substring(2, 4), radix: 16);
  var b = int.parse(m.group(1)!.substring(4, 6), radix: 16);
  double lum(int rr, int gg, int bb) =>
      (0.299 * rr + 0.587 * gg + 0.114 * bb) / 255.0;
  final tone = lum(r, g, b);
  if (tone < 0.22 || tone >= 0.38) return hex;

  var h = 2166136261;
  final key = '${name}_hairMid';
  for (var i = 0; i < key.length; i++) {
    h = ((h ^ key.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  if (h % 100 >= 26) return hex;
  final toLight = (h ~/ 3) % 4 != 0; // 75% 去浅，25% 去亮
  final target = toLight
      ? 0.40 + (h % 13) * 0.01 // 0.40 .. 0.52
      : 0.56 + (h % 9) * 0.01; // 0.56 .. 0.64
  final k = target / tone;
  int ch(int c) => (c * k).round().clamp(0, 255);
  String hx(int c) => c.toRadixString(16).padLeft(2, '0').toUpperCase();
  return '#${hx(ch(r))}${hx(ch(g))}${hx(ch(b))}';
}

/// 眼轮廓（B 组）的配额稀释。**只在 eyeStyle 为 detailed / lidded 时生效**：
/// 这两个眼型有上下眼睑的行结构可改，`_applyEyeShape` 才画得出东西；其余
/// 眼型（narrow / dot / upturn / visor）只有 1–2 行，叠上去只是糊成一块，
/// 所以一律压回 auto，别让配方语义和实际外观对不上。
///
/// lidded 是后来才放开的：它占实测配方 52%，是最大群体，把它排除在外等于
/// 四分之三的脸共用同一个眼。
///
/// 实测 29 条里 eyeShape 100% 是 auto——它不在扩写器的 CHECKLIST 里，
/// 模型从不主动写，于是 6 个档位里 5 个是死代码。
String dilateEyeShapeBudget(String style, String name, String eyeStyle) {
  if (eyeStyle != 'detailed' && eyeStyle != 'lidded') return 'auto';
  if (style != 'auto') return style;
  var h = 2166136261;
  for (var i = 0; i < name.length; i++) {
    h = ((h ^ name.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  if (h % 100 < 40) return 'auto';
  final h2 = (h * 1103515245 + 12345) & 0x7fffffff;
  var t = ((h2 ~/ 11) ^ (h2 ~/ 401)) % 60;
  for (final e in const [
    ['almond', 18],
    ['round', 15],
    ['sharp', 15],
    ['wide', 12],
  ]) {
    final w = e[1] as int;
    if (t < w) return e[0] as String;
    t -= w;
  }
  return 'almond';
}

/// 瞳孔样式的配额稀释，同样只在 detailed 生效。
///
/// vertical（兽瞳）和 none（发光无瞳）是强语义信号，配额刻意压低——
/// 给普通人一张竖瞳脸，比给一张平脸更违和。
String dilatePupilBudget(String style, String name, String eyeStyle) {
  if (eyeStyle != 'detailed') return 'auto';
  if (style != 'auto') return style;
  var h = 2166136261;
  for (var i = 0; i < name.length; i++) {
    h = ((h ^ name.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  if (h % 100 < 55) return 'auto';
  final h2 = (h * 1103515245 + 12345) & 0x7fffffff;
  var t = ((h2 ~/ 11) ^ (h2 ~/ 401)) % 45;
  for (final e in const [
    ['round', 20],
    ['slit', 8],
    ['vertical', 8],
    ['none', 9],
  ]) {
    final w = e[1] as int;
    if (t < w) return e[0] as String;
    t -= w;
  }
  return 'round';
}

/// 下颌形状的配额稀释。与前面三个同一机制，但这里是**唯一没有真人像素
/// 依据**的一个——下颌造型在 8×8 上表现为「下巴行变窄」，和下巴阴影、胡须、
/// 面罩混在一起，统计不可靠。所以比例按人类脸型先验定，不假装有数据：
///
/// 实测 29 条配方里 jawStyle 是 plain 26 / round 3 / jawline 0 / chin 0。
/// jawline 和 chin 两档实现了却一次没出现过——不是画错，是模型从不选。
String dilateJawBudget(String style, String name) {
  if (style != 'plain') return style;
  var h = 2166136261;
  for (var i = 0; i < name.length; i++) {
    h = ((h ^ name.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  if (h % 100 < 40) return 'plain';
  final h2 = (h * 1103515245 + 12345) & 0x7fffffff;
  var t = ((h2 ~/ 11) ^ (h2 ~/ 401)) % 60;
  for (final e in const [
    ['round', 22],
    ['jawline', 22],
    ['chin', 16],
  ]) {
    final w = e[1] as int;
    if (t < w) return e[0] as String;
    t -= w;
  }
  return 'round';
}

/// 鼻影形状的配额稀释。真人实测（`Output/face_feature_profile.py`，201 张）：
/// 59.2% 的脸有鼻影，其中两行深鼻影占 88/119——说明真人鼻影不是「一个点」，
/// 多数是 2px 的竖段。dot 是我们的默认，bridge（两行竖影）最接近真人主流
/// 却一次没出现过。
String dilateNoseBudget(String style, String name) {
  if (style != 'dot') return style;
  var h = 2166136261;
  for (var i = 0; i < name.length; i++) {
    h = ((h ^ name.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  if (h % 100 < 40) return 'dot';
  final h2 = (h * 1103515245 + 12345) & 0x7fffffff;
  final t = ((h2 ~/ 11) ^ (h2 ~/ 401)) % 60;
  return t < 30 ? 'line' : 'bridge';
}

/// 嘴型的加权配额稀释。与 [dilateEyeBudget] / [dilateBrowBudget] 同一套机制。
///
/// 实测 29 条配方里 mouthStyle 100% 是 line——两个原因叠在一起：模型几乎
/// 不主动写这个字段，而 normalizeEnumFields 的白名单又只认 5 个值，把
/// wide / open / smirk 全吞回了 line。
///
/// 真人数据（`Output/mouth_profile.py`，124 张偏红判定有效）里唇宽 6px 占
/// 57%、2px 13%、4px 9%——宽度本身是散的，所以这里除了改判档位，绘制侧
/// 还会按配方名再抽一次宽度和水平偏移。
String dilateMouthBudget(String style, String name) {
  if (style != 'line') return style;
  var h = 2166136261;
  for (var i = 0; i < name.length; i++) {
    h = ((h ^ name.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  if (h % 100 < 22) return 'line';
  final h2 = (h * 1103515245 + 12345) & 0x7fffffff;
  // 直接取 h2 % 78 会让 wide/open 抢走 smile 的位置——h2 的低位在
  // 「probe-17」这种名字上是相关的。两个不同右移再异或，把低位彻底打散。
  var t = ((h2 ~/ 11) ^ (h2 ~/ 401)) % 78;
  for (final e in const [
    ['smile', 20],
    ['wide', 14],
    ['open', 10],
    ['grim', 10],
    ['smirk', 8],
    ['grin', 8],
    ['fang', 4],
    ['pout', 2],
    ['lips', 2],
  ]) {
    final w = e[1] as int;
    if (t < w) return e[0] as String;
    t -= w;
  }
  return 'smile';
}

/// 眉毛形状的加权配额。与 [dilateEyeBudget] 同一个道理，但问题更严重：
/// 实测 30 张里 browStyle 100% 是 straight——不是模型选错了，是它压根没写
/// 这个字段，直接吃了 SkinRecipe 的默认值。
///
/// 真人的分布（`Output/brow_profile.py`，117 张有眉的样本）：最宽一行 6px
/// 占 52%、4px 占 12%、2px 14%、1px 7%，另外 26.5% 只有一行。所以「宽眉」和
/// 「细眉」都必须真的出现，不能全靠 straight。
///
/// 和眼睛一样只改判 straight：它是默认值，换上 wide/thick/thin/angry/sad/
/// arched 都不破坏角色语义。模型如果明确写了某个形状，说明它真在判断，保留。
String dilateBrowBudget(String style, String name) {
  if (style != 'straight') return style;
  var h = 2166136261;
  for (var i = 0; i < name.length; i++) {
    h = ((h ^ name.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  if (h % 100 < 24) return 'straight';
  final h2 = (h * 1103515245 + 12345) & 0x7fffffff;
  var t = h2 % 76;
  for (final e in const [
    ['wide', 30],
    ['thick', 18],
    ['thin', 14],
    ['angry', 8],
    ['sad', 3],
    ['arched', 3],
  ]) {
    final w = e[1] as int;
    if (t < w) return e[0] as String;
    t -= w;
  }
  return 'wide';
}

/// 眼型的加权配额稀释。
///
/// 为什么必须放在代码里：提示词已经写满了百分比和角色清单，但模型一次只
/// 生成一条配方，它看不到「这一批已经用了多少次」，于是每条都挑单条上下文
/// 里最安全的那个值。实测给了 8 档配额之后，30 条日常题材仍然 29 条是
/// lidded —— 配额一次都没生效。
///
/// 这里的做法很克制：**只稀释 lidded 这一档**。理由是它既是模型的安全默认
/// （实测占 96.7%），又只是一个「普通人的眼睛」，被换成 detailed / upturn /
/// narrow / dot 都不会破坏角色语义。反过来，模型明确写出的 visor（面罩）、
/// none（无脸）、oval（机械眼）是它真的在看描述，代码没有依据推翻，一律放行。
///
/// 稀释比例按 179 张真人实测的 40/28/14/10/8 预算倒推：模型给 lidded 的概率
/// 是 96.7%，要让最终 lidded 落在 40%，得保留约 58% 的 lidded 并改判其余。
String dilateEyeBudget(String eyeStyle, String name) {
  if (eyeStyle != 'lidded') return eyeStyle;
  // 配方名 → FNV-1a。与 painter 里的 _eyeSeed 同一算法，两边取到同一个数。
  var h = 2166136261;
  for (var i = 0; i < name.length; i++) {
    h = ((h ^ name.codeUnitAt(i)) * 16777619) & 0x7fffffff;
  }
  if (h % 100 >= 58) return 'lidded';
  const others = ['detailed', 'upturn', 'narrow', 'dot'];
  // 权重是「重抽之后落在各档」的比例，不是全局配额：全局配额 = 保留率 × 权重。
  // 实测按 28/14/10/8 跑出来 dot 只有 4%，所以把 dot 抬到 10、detailed 让 2。
  const weights = [30, 14, 9, 7];
  // 取 t 的位数必须再混一次：直接用 `(h ~/ 100) % 60` 时，h 的低位和高位
  // 在短名字上强相关，跑 100 个名字有 51% 落进前 26 格，dot 那一段几乎
  // 抽不到（实测 4%，目标 8%）。乘一次 LCG 常数再取模就能打散。
  final h2 = ((h * 1103515245 + 12345) & 0x7fffffff);
  var t = h2 % 60;
  for (var i = 0; i < others.length; i++) {
    if (t < weights[i]) return others[i];
    t -= weights[i];
  }
  return 'detailed';
}
