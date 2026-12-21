/// spec → ops 编译器（Dart 侧）。
///
/// 模型只写 26 个字段的 spec，这一层把它编译成执行器认识的 ops。这样：
///   · 模型输出便宜（spec ≈150 token，整皮 ops ≈1.1k）；
///   · 执行器只有一台，模型写的和内置手写的走同一条渲染路径；
///   · 编译器可对拍——Dart 编出来的 IR 必须和 Python 编出来的**结构完全相等**。
///
/// 逐行对应 `tools/spec_to_ops.py` 的 comp_head / comp_body / comp_limbs /
/// comp_cape。顺序、色阶系数、叠压关系一律照抄：这套东西改一行就是另一个像素
/// 结果，没有"顺手优化"的余地。
///
/// 字段全部受控：head/headgear/torso/bracers/boots/cape_style 是枚举，给错值
/// 直接抛错而不是静默退化成默认值——静默退化会让"模型写错了"变成"画出来怪"，
/// 那是两件很难分开查的事。
library;

import 'skin_uv_layout.dart';

/// 一个角色规格。颜色一律 `#RRGGBB`；可选项为 null 表示"不画这一层"。
class DirectSpec {
  DirectSpec({
    required this.name,
    required this.base,
    required this.light,
    required this.dark,
    required this.eye,
    required this.trim,
    this.head = 'general',
    this.face,
    this.thirdEye,
    this.headgear = 'none',
    this.gear = '#D8B24A',
    this.muzzle,
    this.ears,
    this.torso = 'plate',
    this.plate,
    this.sash,
    this.skirt,
    this.hair,
    this.bracers = 'plain',
    this.boots = 'plain',
    this.stripe,
    this.cape,
    this.capeTrim,
    this.capeStyle = 'border',
    this.capeEmblem,
    this.beard,
  });

  final String name;
  final String base, light, dark, eye, trim;

  /// `general`（人）或 `monkey`（猴脸 + 口鼻 + 耳）。
  final String head;

  /// 肤色。null 时取 [light]。
  final String? face;

  /// 第三只眼（二郎神那类）。null = 没有。
  final String? thirdEye;

  /// `none` / `band`（金箍，1 行）/ `crown`（冠，带三峰）/ `helmet`（整壳）。
  final String headgear;
  final String gear;

  final String? muzzle, ears;

  /// `plate`（甲片）/ `robe`（长袍）/ `bare`。
  final String torso;

  /// 甲片色。null 时取 [base]。
  final String? plate;

  final String? sash, skirt, hair;

  /// `plain` / `gold`（护腕）。
  final String bracers;

  /// `plain` / `dark` / `gold`。
  final String boots;

  final String? stripe;

  final String? cape, capeTrim, capeEmblem;

  /// 胡须色。null = 没有。64×64 上还能读出的少数"人物标志"之一。
  final String? beard;

  /// `plain` / `border` / `emblem`。
  final String capeStyle;

  static const _okHead = {'general', 'monkey'};
  static const _okHeadgear = {'none', 'band', 'crown', 'helmet'};
  static const _okTorso = {'plate', 'robe', 'bare'};
  static const _okBracers = {'plain', 'gold'};
  static const _okBoots = {'plain', 'dark', 'gold'};
  static const _okCapeStyle = {'plain', 'border', 'emblem'};

  /// 从模型给的 JSON 建规格。缺必填字段或有非法枚举值一律抛错。
  factory DirectSpec.fromJson(Map<String, dynamic> j) {
    String need(String k) {
      final v = j[k];
      if (v is! String || v.isEmpty) {
        throw ArgumentError('spec 缺必填字段 $k（应为 #RRGGBB）');
      }
      _checkHex(k, v);
      return v;
    }

    String? opt(String k) {
      final v = j[k];
      if (v == null) return null;
      if (v is! String || v.isEmpty) {
        throw ArgumentError('spec 字段 $k 应为 #RRGGBB 或 null');
      }
      _checkHex(k, v);
      return v;
    }

    String choice(String k, Set<String> ok, String fallback) {
      final v = j[k];
      if (v == null) return fallback;
      if (v is! String || !ok.contains(v)) {
        throw ArgumentError('spec 字段 $k 只能是 ${ok.join(" / ")}，收到 $v');
      }
      return v;
    }

    return DirectSpec(
      name: (j['name'] as String?)?.trim().isNotEmpty == true
          ? (j['name'] as String).trim()
          : '直绘角色',
      base: need('base'),
      light: need('light'),
      dark: need('dark'),
      eye: need('eye'),
      trim: need('trim'),
      head: choice('head', _okHead, 'general'),
      face: opt('face'),
      thirdEye: opt('third_eye'),
      headgear: choice('headgear', _okHeadgear, 'none'),
      gear: opt('gear') ?? '#D8B24A',
      muzzle: opt('muzzle'),
      ears: opt('ears'),
      torso: choice('torso', _okTorso, 'plate'),
      plate: opt('plate'),
      sash: opt('sash'),
      skirt: opt('skirt'),
      hair: opt('hair'),
      bracers: choice('bracers', _okBracers, 'plain'),
      boots: choice('boots', _okBoots, 'plain'),
      stripe: opt('stripe'),
      cape: opt('cape'),
      capeTrim: opt('cape_trim'),
      capeStyle: choice('cape_style', _okCapeStyle, 'border'),
      capeEmblem: opt('cape_emblem'),
      beard: opt('beard'),
    );
  }

  static void _checkHex(String k, String v) {
    final ok = RegExp(r'^#[0-9A-Fa-f]{6}$').hasMatch(v);
    if (!ok) throw ArgumentError('spec 字段 $k 应为 #RRGGBB，收到 $v');
  }

  /// 颜色变量表。执行器按名字取色，配方里只出现变量名。
  Map<String, String> get vars {
    final v = <String, String>{
      'base': base.toUpperCase(),
      'light': light.toUpperCase(),
      'dark': dark.toUpperCase(),
      'face': (face ?? light).toUpperCase(),
      'eye': eye.toUpperCase(),
      'gear': gear.toUpperCase(),
      'plate': (plate ?? base).toUpperCase(),
      'trim': trim.toUpperCase(),
    };
    void maybe(String key, String? val) {
      if (val != null) v[key] = val.toUpperCase();
    }

    maybe('third_eye', thirdEye);
    maybe('muzzle', muzzle);
    maybe('ears', ears);
    maybe('sash', sash);
    maybe('skirt', skirt);
    maybe('hair', hair);
    maybe('stripe', stripe);
    maybe('cape', cape);
    maybe('cape_trim', capeTrim ?? cape);
    maybe('cape_emblem', capeEmblem);
    maybe('beard', beard);
    return v;
  }

  /// 回写成模型能再读的 JSON（字段名与提示词词表一致，齿轮写作 `gear`）。
  ///
  /// 用途：把模型第一次写出来的规格落盘缓存，第二次同角色查表 0 token。
  Map<String, dynamic> toJson() => {
        'name': name,
        'base': base,
        'light': light,
        'dark': dark,
        'head': head,
        'face': face,
        'eye': eye,
        'third_eye': thirdEye,
        'headgear': headgear,
        'gear': gear,
        'muzzle': muzzle,
        'ears': ears,
        'torso': torso,
        'plate': plate,
        'trim': trim,
        'sash': sash,
        'skirt': skirt,
        'hair': hair,
        'bracers': bracers,
        'boots': boots,
        'stripe': stripe,
        'cape': cape,
        'cape_trim': capeTrim,
        'cape_style': capeStyle,
        'cape_emblem': capeEmblem,
        'beard': beard,
      };

  /// 编译成皮肤 IR（64×64）。
  Map<String, dynamic> toIrSkin() => {
        'canvas': [64, 64],
        'vars': vars,
        'ops': [..._head(), ..._body(), ..._limbs()],
      };

  /// 编译成披风 IR（64×32）。没有披风就别调这个。
  Map<String, dynamic> toIrCape() {
    if (cape == null) throw StateError('$name 没有披风');
    return {
      'canvas': [64, 32],
      'vars': vars,
      'ops': _cape(),
    };
  }

  // -------------------------------------------------------------- 头

  List<Map<String, dynamic>> _head() {
    final ops = <Map<String, dynamic>>[
      _fc('head', 'top', _sh('light', 1.02)),
      _fc('head', 'bottom', _sh('dark', 0.84)),
      _fc('head', 'right', _sh('base', 0.88)),
      _fc('head', 'left', _sh('base', 0.84)),
      _fc('head', 'back', _sh('base', 0.80)),
      _fc('head', 'front', 'face'),
    ];

    if (head == 'monkey') {
      ops.addAll([
        _r('head', 'front', 0, 0, 8, 3, 'base'),
        _r('head', 'front', 0, 2, 8, 1, _sh('base', 0.94)),
      ]);
      if (muzzle != null) {
        ops.addAll([
          _r('head', 'front', 2, 5, 4, 2, 'muzzle'),
          _r('head', 'front', 3, 4, 2, 1, 'muzzle'),
          _r('head', 'front', 2, 5, 4, 1, _sh('muzzle', 1.03)),
          _r('head', 'front', 3, 6, 2, 1, _sh('muzzle', 0.88)),
        ]);
      }
      if (ears != null) {
        ops.addAll([
          _r('head', 'front', 0, 3, 1, 3, 'ears'),
          _r('head', 'front', 7, 3, 1, 3, 'ears'),
        ]);
      }
    } else {
      ops.addAll([
        _r('head', 'front', 0, 2, 8, 1, _sh('face', 0.90)),
        _r('head', 'front', 0, 6, 8, 2, _sh('face', 0.94)),
        _r('head', 'front', 0, 7, 8, 1, _sh('face', 0.86)),
      ]);
      if (muzzle != null) {
        ops.add(_r('head', 'front', 2, 5, 4, 2, 'muzzle'));
      }
    }

    ops.addAll([
      _r('head', 'front', 1, 3, 2, 1, 'eye'),
      _r('head', 'front', 1, 4, 2, 1, _mx('eye', 'dark', 0.18)),
      _r('head', 'front', 5, 3, 2, 1, 'eye'),
      _r('head', 'front', 5, 4, 2, 1, _mx('eye', 'dark', 0.18)),
      _fs('head', 'front', 2, 3, _mx('eye', 'white', 0.70)),
      _fs('head', 'front', 5, 3, _mx('eye', 'white', 0.70)),
    ]);

    if (thirdEye != null) {
      ops.addAll([
        _r('head', 'front', 2, 1, 4, 3, _sh('face', 0.86)),
        _r('head', 'front', 3, 2, 2, 2, 'third_eye'),
        _fs('head', 'front', 3, 2, _mx('third_eye', 'white', 0.60)),
        _fs('head', 'front', 4, 3, _sh('third_eye', 0.70)),
      ]);
    }

    if (beard != null) {
      // 胡须：上唇一行 + 下巴两行，压在口鼻之后，顺带盖住 muzzle。
      ops.addAll([
        _r('head', 'front', 2, 5, 4, 1, _sh('beard', 0.94)),
        _r('head', 'front', 2, 6, 4, 2, _sh('beard', 0.86)),
        _r('head', 'front', 3, 7, 2, 1, _sh('beard', 0.76)),
      ]);
    }

    if (hair != null) {
      final s = _dims('o_head', 'right');
      final v = _dims('o_head', 'front');
      final b = _dims('o_head', 'back');
      ops.addAll([
        _r('o_head', 'right', 0, 2, s.w, s.h - 2, _sh('hair', 0.92)),
        _r('o_head', 'right', 0, 2, s.w, 1, _sh('hair', 0.92 * 1.18)),
        _r('o_head', 'left', 0, 2, s.w, s.h - 2, _sh('hair', 0.88)),
        _r('o_head', 'left', 0, 2, s.w, 1, _sh('hair', 0.88 * 1.18)),
        _r('o_head', 'back', 0, 1, b.w, b.h - 1, _sh('hair', 0.90)),
        _r('o_head', 'front', 0, 1, 1, v.h - 1, _sh('hair', 0.92)),
        _r('o_head', 'front', v.w - 1, 1, 1, v.h - 1, _sh('hair', 0.88)),
      ]);
    }

    final f = _dims('o_head', 'front');
    final sW = _dims('o_head', 'right').w;
    final bW = _dims('o_head', 'back').w;

    switch (headgear) {
      case 'band':
        // 只铺 1 行。2 行会读成帽檐，不是金箍。
        ops.addAll([
          _r('o_head', 'front', 0, 1, f.w, 1, 'gear'),
          _fs('o_head', 'front', 3, 1, _mx('gear', 'white', 0.55)),
          _fs('o_head', 'front', 4, 1, _mx('gear', 'white', 0.35)),
          _r('o_head', 'right', 0, 1, sW, 1, _sh('gear', 0.90)),
          _r('o_head', 'left', 0, 1, sW, 1, _sh('gear', 0.86)),
          _r('o_head', 'back', 0, 1, bW, 1, _sh('gear', 0.80)),
        ]);
      case 'crown':
        // 冠要同时铺内层头顶：只铺外层会从顶上漏出头发色。
        ops.addAll([
          _r('o_head', 'front', 0, 0, f.w, 1, _sh('gear', 0.98)),
          _fc('head', 'top', _sh('gear', 1.02)),
          _r('o_head', 'top', 1, 0, 2, 2, 'gear'),
          _r('o_head', 'top', 3, 0, 2, 3, _mx('gear', 'white', 0.18)),
          _r('o_head', 'top', 5, 0, 2, 2, 'gear'),
          _r('o_head', 'right', 0, 0, sW, 2, _sh('gear', 0.90)),
          _r('o_head', 'left', 0, 0, sW, 2, _sh('gear', 0.86)),
          _r('o_head', 'back', 0, 0, bW, 2, _sh('gear', 0.84)),
          _r('o_head', 'back', 3, 0, 2, 4, _sh('gear', 0.90)),
        ]);
      case 'helmet':
        // 整壳留脸窗：中间两行挖开，两侧立边。
        ops.addAll([
          _fc('o_head', 'top', _sh('gear', 1.04)),
          _fc('o_head', 'back', _sh('gear', 0.82)),
          _r('o_head', 'front', 0, 0, f.w, 2, _sh('gear', 0.98)),
          _r('o_head', 'front', 0, 1, f.w, 1, _sh('gear', 0.78)),
          _r('o_head', 'front', 0, 2, 1, 5, _sh('gear', 0.88)),
          _r('o_head', 'front', f.w - 1, 2, 1, 5, _sh('gear', 0.84)),
        ]);
    }
    return ops;
  }

  // -------------------------------------------------------------- 躯干

  List<Map<String, dynamic>> _body() {
    final ops = <Map<String, dynamic>>[
      for (final e in const [
        ('top', 1.04),
        ('bottom', 0.80),
        ('right', 0.90),
        ('left', 0.86),
        ('back', 0.88),
        ('front', 1.0),
      ])
        _fc('body', e.$1, _sh('base', e.$2)),
    ];
    final f = _dims('body', 'front');
    final b = _dims('body', 'back');

    if (torso == 'plate') {
      ops.addAll([
        _r('body', 'front', 0, 0, f.w, 6, 'plate'),
        _r('body', 'front', 0, 0, f.w, 1, _sh('plate', 1.06)),
        _r('body', 'front', 0, 2, f.w, 1, _sh('plate', 0.86)),
        _r('body', 'front', 0, 4, f.w, 1, _sh('plate', 0.86)),
        _r('body', 'front', 0, 5, f.w, 1, _sh('plate', 0.80)),
        _r('body', 'front', 0, 0, 1, 6, _sh('plate', 0.74)),
        _r('body', 'front', f.w - 1, 0, 1, 6, _sh('plate', 0.70)),
        _r('body', 'front', 0, 6, f.w, 1, 'trim'),
        _r('body', 'back', 0, 0, b.w, 6, _sh('plate', 0.90)),
        _r('body', 'back', 0, 2, b.w, 1, _sh('plate', 0.78)),
        _r('body', 'back', 0, 4, b.w, 1, _sh('plate', 0.78)),
        _r('body', 'back', 0, 6, b.w, 1, _sh('trim', 0.90)),
      ]);
    } else if (torso == 'robe') {
      ops.addAll([
        _r('body', 'front', 0, 0, f.w, f.h - 1, 'plate'),
        _r('body', 'front', 5, 0, 2, f.h - 1, _sh('plate', 0.88)),
        _r('body', 'front', 5, 0, 1, f.h - 1, 'trim'),
        _r('body', 'back', 0, 0, b.w, b.h - 1, _sh('plate', 0.92)),
      ]);
    }

    if (sash != null) {
      ops.addAll([
        _r('body', 'front', 0, 7, f.w, 2, 'sash'),
        _r('body', 'front', 0, 7, f.w, 1, _sh('sash', 1.10)),
        _r('body', 'front', 0, 8, f.w, 1, _sh('sash', 0.78)),
        _r('body', 'back', 0, 7, b.w, 2, _sh('sash', 0.92)),
        _fs('body', 'front', 3, 7, _mx('sash', 'white', 0.50)),
        _fs('body', 'front', 4, 7, _mx('sash', 'white', 0.50)),
      ]);
    }

    if (skirt != null) {
      ops.addAll([
        _r('body', 'front', 0, 9, f.w, 3, 'skirt'),
        _r('body', 'front', 0, 9, f.w, 1, _sh('skirt', 1.06)),
        _r('body', 'front', 2, 10, 1, 2, _sh('skirt', 0.80)),
        _r('body', 'front', 5, 10, 1, 2, _sh('skirt', 0.80)),
        _r('body', 'back', 0, 9, b.w, 3, _sh('skirt', 0.90)),
      ]);
      if (stripe != null) {
        for (final i in const [0, 3, 6]) {
          ops.add(_r('body', 'front', i, 10, 2, 1, 'stripe'));
        }
        ops.addAll([
          _r('body', 'back', 1, 10, 2, 1, 'stripe'),
          _r('body', 'back', 5, 10, 2, 1, 'stripe'),
        ]);
      }
    }

    final sw = _dims('body', 'right').w;
    for (final e in const [('right', 0.90), ('left', 0.86)]) {
      if (torso == 'plate') {
        ops.addAll([
          _r('body', e.$1, 0, 0, sw, 6, _sh('plate', e.$2)),
          _r('body', e.$1, 0, 2, sw, 1, _sh('plate', e.$2 * 0.86)),
          _r('body', e.$1, 0, 6, sw, 1, _sh('trim', e.$2)),
        ]);
      }
      if (sash != null) {
        ops.add(_r('body', e.$1, 0, 7, sw, 2, _sh('sash', e.$2)));
      }
    }
    return ops;
  }

  // -------------------------------------------------------------- 四肢

  List<Map<String, dynamic>> _limbs() {
    final ops = <Map<String, dynamic>>[];
    for (final arm in const [('rightArm', 1.0), ('leftArm', 0.97)]) {
      final part = arm.$1;
      final k = arm.$2;
      for (final e in const [
        ('top', 1.06),
        ('bottom', 0.78),
        ('right', 0.90),
        ('left', 0.86),
        ('back', 0.88),
        ('front', 1.0),
      ]) {
        ops.add(_fc(part, e.$1, _sh('base', k * e.$2)));
      }
      final f = _dims(part, 'front');
      final b = _dims(part, 'back');
      if (torso == 'plate') {
        ops.addAll([
          _r(part, 'front', 0, 0, f.w, 2, _sh('plate', k)),
          _fc(part, 'top', _sh('plate', k * 1.04)),
          _r(part, 'back', 0, 0, b.w, 2, _sh('plate', k * 0.90)),
        ]);
        final sw = _dims(part, 'right').w;
        for (final e in const [('right', 0.90), ('left', 0.86)]) {
          ops.add(_r(part, e.$1, 0, 0, sw, 2, _sh('plate', k * e.$2)));
        }
      }
      ops.addAll([
        _r(part, 'front', f.w - 1, 2, 1, f.h - 2, _sh('base', 0.80 * k)),
        _r(part, 'front', 0, 2, 1, f.h - 2, _sh('base', 0.86 * k)),
      ]);
      if (bracers == 'gold') {
        ops.addAll([
          _r(part, 'front', 0, 8, f.w, 2, 'gear'),
          _r(part, 'front', 0, 8, f.w, 1, _mx('gear', 'white', 0.30)),
          _r(part, 'back', 0, 8, b.w, 2, _sh('gear', 0.88)),
        ]);
      }
      if (stripe != null) {
        ops.add(_r(part, 'front', f.w - 1, 2, 1, 6, _sh('stripe', k * 0.96)));
      }
    }

    for (final leg in const [('rightLeg', 1.0, 0), ('leftLeg', 0.97, 3)]) {
      final part = leg.$1;
      final k = leg.$2;
      final edge = leg.$3;
      for (final e in const [
        ('top', 1.04),
        ('bottom', 0.76),
        ('right', 0.88),
        ('left', 0.84),
        ('back', 0.86),
        ('front', 1.0),
      ]) {
        ops.add(_fc(part, e.$1, _sh('base', k * e.$2)));
      }
      final f = _dims(part, 'front');
      final b = _dims(part, 'back');
      if (skirt != null) {
        ops.addAll([
          _r(part, 'front', 0, 0, f.w, 2, _sh('skirt', k * 0.96)),
          _r(part, 'back', 0, 0, b.w, 2, _sh('skirt', k * 0.86)),
        ]);
      }
      if (stripe != null) {
        ops.addAll([
          _r(part, 'front', edge, 2, 1, f.h - 5, _sh('stripe', k * 0.94)),
          _r(part, 'back', 3 - edge, 2, 1, b.h - 5, _sh('stripe', k * 0.86)),
        ]);
      }
      if (boots == 'dark') {
        ops.addAll([
          _r(part, 'front', 0, f.h - 3, f.w, 3, _sh('dark', 0.92 * k)),
          _r(part, 'front', 0, f.h - 3, f.w, 1, _sh('dark', 0.74 * k)),
          _r(part, 'back', 0, b.h - 3, b.w, 3, _sh('dark', 0.84 * k)),
        ]);
      } else if (boots == 'gold') {
        ops.addAll([
          _r(part, 'front', 0, f.h - 3, f.w, 3, _sh('gear', k)),
          _r(part, 'front', 0, f.h - 3, f.w, 1, _sh('gear', 0.78 * k)),
          _r(part, 'back', 0, b.h - 3, b.w, 3, _sh('gear', 0.88 * k)),
        ]);
      }
      ops.add(_r(part, 'front', 0, 6, f.w, 1, _sh('base', 0.72 * k)));
    }
    return ops;
  }

  // -------------------------------------------------------------- 披风

  List<Map<String, dynamic>> _cape() {
    final ops = <Map<String, dynamic>>[];
    for (var i = 0; i < 16; i++) {
      ops.add(_fill(1, 1 + i, 10, 1, _sh('cape', 1.06 - i * 0.018)));
    }
    for (var i = 0; i < 16; i++) {
      ops.add(_fill(12, 1 + i, 10, 1, _sh('cape', 1.12 - i * 0.018)));
    }
    ops.addAll([
      _fill(1, 0, 10, 1, _sh('cape_trim', 1.04)),
      _fill(11, 0, 10, 1, _sh('cape_trim', 0.82)),
      _fill(0, 1, 1, 16, _sh('cape_trim', 0.92)),
      _fill(11, 1, 1, 16, _sh('cape_trim', 0.92)),
    ]);
    if (capeStyle == 'border' || capeStyle == 'emblem') {
      ops.addAll([
        _fill(1, 1, 10, 1, _sh('cape_trim', 1.02)),
        _fill(1, 16, 10, 1, _sh('cape_trim', 0.86)),
      ]);
    }
    if (capeStyle == 'emblem' && capeEmblem != null) {
      const halves = [0, 1, 2, 3, 2, 1, 0];
      for (var row = 0; row < halves.length; row++) {
        final half = halves[row];
        ops.add(_fill(5 - half, 5 + row, half * 2 + 1, 1,
            _sh('cape_emblem', 1.18 - row * 0.06)));
      }
    }
    return ops;
  }

  // -------------------------------------------------------------- 原语

  static Map<String, dynamic> _fc(String block, String face, Object color) =>
      {'op': 'fill_face', 'block': block, 'face': face, 'color': color};

  static Map<String, dynamic> _r(String block, String face, int dx, int dy,
          int w, int h, Object color) =>
      {
        'op': 'face_rect',
        'block': block,
        'face': face,
        'dx': dx,
        'dy': dy,
        'w': w,
        'h': h,
        'color': color
      };

  static Map<String, dynamic> _fs(
          String block, String face, int dx, int dy, Object color) =>
      {
        'op': 'face_set',
        'block': block,
        'face': face,
        'dx': dx,
        'dy': dy,
        'color': color
      };

  static Map<String, dynamic> _fill(
          int x, int y, int w, int h, Object color) =>
      {'op': 'fill', 'x': x, 'y': y, 'w': w, 'h': h, 'color': color};

  static Map<String, dynamic> _sh(String v, double k) => {
        'shade': [v, k]
      };

  static Map<String, dynamic> _mx(String a, String b, double t) => {
        'mix': [a, b, t]
      };

  /// 面尺寸。**必须查 UV 真源**，不许按 d=1 手填——外层头 d=8、四肢 d=4。
  static ({int w, int h}) _dims(String block, String face) {
    final isOuter = block.startsWith('o_');
    final part = isOuter ? block.substring(2) : block;
    final f = SkinFaceWire.parse(face);
    if (f == null) throw ArgumentError('未知面：$face');
    final r = skinFaceRect(part, f, outer: isOuter);
    return (w: r.w, h: r.h);
  }
}
