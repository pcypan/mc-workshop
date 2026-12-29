// MC 风格主题：对应 UI 预览稿里的 CSS 变量（深/浅两套）。
// 这里只管外观，不含任何业务逻辑。
library;

import 'package:material_ui/material_ui.dart';

/// 强调色方案：蓝（默认）/ 草绿 / 紫 / 橙 / 青，参考 HMCL 的主题自定义。
/// 只替换主色系（grass / grassDeep / grassSoft / onGrass / diamond），
/// 中性色（页面 / 卡片 / 文字 / 边框）保持两套亮度原样，保证对比度稳定。
enum McAccent { grass, blue, purple, orange, cyan, custom }

McAccent mcAccentFromString(String? v) => switch (v) {
  'grass' => McAccent.grass,
  'purple' => McAccent.purple,
  'orange' => McAccent.orange,
  'cyan' => McAccent.cyan,
  'custom' => McAccent.custom,
  // 缺省/未知值回退到新默认强调蓝（显式 'grass' 仍可解析，老配置零变化）。
  _ => McAccent.blue,
};

/// 界面底色方案：只替换中性色（页面 / 外壳 / 栏 / 卡片 / 边框），不动强调色。
/// cool（冷灰）为默认；natural 沿用基础调色板，老配置的显式值仍零变化。
/// eye（护眼豆绿）/ navy（静谧蓝）/ sand（暖沙）为新增色彩方案；
/// custom 由 [AppConfig.surfaceCustomHex] 提供的 HEX 派生，设置页在色块末尾输入。
enum McSurfaceTone { natural, cool, warm, slate, eye, navy, sand, custom }

McSurfaceTone mcSurfaceToneFromString(String? v) => switch (v) {
  'natural' => McSurfaceTone.natural,
  'cool' => McSurfaceTone.cool,
  'warm' => McSurfaceTone.warm,
  'slate' => McSurfaceTone.slate,
  'eye' => McSurfaceTone.eye,
  'navy' => McSurfaceTone.navy,
  'sand' => McSurfaceTone.sand,
  'custom' => McSurfaceTone.custom,
  // 缺省/未知值回退到新默认冷灰（显式 'natural' 仍可解析，老配置零变化）。
  _ => McSurfaceTone.cool,
};

/// 正文色方案：auto（默认，色号随当前界面底色逐通道反相）+
/// crisp / soft / ink / navy / warm / violet 六档固定色号。
/// natural 仅保留作代码兼容；老配置里的 natural 在解析时迁移到 auto，
/// 这样升级后文字色立刻跟随底色，不再出现浅底浅字 / 深底深字。
enum McTextTone { auto, natural, crisp, soft, ink, navy, warm, violet }

McTextTone mcTextToneFromString(String? v) => switch (v) {
  'crisp' => McTextTone.crisp,
  'soft' => McTextTone.soft,
  'ink' => McTextTone.ink,
  'navy' => McTextTone.navy,
  'warm' => McTextTone.warm,
  'violet' => McTextTone.violet,
  _ => McTextTone.auto,
};

/// 把底色色号逐通道取反（255 - channel），保证文字色号总与背景相反。
/// 中灰一类底色反相后对比度可能不足，此时退回高对比中性色保证可读。
Color _mcInvertedText(Color bg) {
  final argb = bg.toARGB32();
  final r = (argb >> 16) & 0xFF;
  final g = (argb >> 8) & 0xFF;
  final b = argb & 0xFF;
  final inverted = Color.fromARGB(0xFF, 0xFF - r, 0xFF - g, 0xFF - b);
  final li = inverted.computeLuminance();
  final lb = bg.computeLuminance();
  final hi = li > lb ? li : lb;
  final lo = li < lb ? li : lb;
  if ((hi + 0.05) / (lo + 0.05) >= 4.5) return inverted;
  return lb < 0.5 ? const Color(0xFFFFFFFF) : const Color(0xFF101410);
}

/// 解析用户输入的 HEX 底色，支持 #RRGGBB / RRGGBB / #RGB 三种写法。
/// 非法输入返回 null，由调用方回退到内置方案。
Color? mcParseSurfaceHex(String? hex) {
  if (hex == null) return null;
  var s = hex.trim();
  if (s.isEmpty) return null;
  if (s.startsWith('#')) s = s.substring(1);
  if (s.length == 3) {
    s = s.split('').map((c) => '$c$c').join();
  }
  if (s.length != 6) return null;
  final v = int.tryParse(s, radix: 16);
  if (v == null) return null;
  return Color.fromARGB(0xFF, (v >> 16) & 0xFF, (v >> 8) & 0xFF, v & 0xFF);
}

/// 把用户自定义底色派生为一套完整中性色：以输入色为页面色，
/// 按亮度向白/黑插值得到外壳、栏、卡片、边框，保证控件层次与对比度。
({Color page, Color shell, Color bar, Color rail, Color card,
    Color card2, Color line, Color line2}) _customSurfaceSet(Color base) {
  final light = base.computeLuminance() >= 0.5;
  Color up(double t) => Color.lerp(base, Colors.white, t)!;
  Color down(double t) => Color.lerp(base, Colors.black, t)!;
  if (light) {
    return (
      page: base,
      shell: up(0.55),
      bar: up(0.35),
      rail: up(0.45),
      card: up(0.92),
      card2: up(0.75),
      line: down(0.18),
      line2: down(0.08),
    );
  }
  return (
    page: base,
    shell: up(0.12),
    bar: up(0.18),
    rail: up(0.06),
    card: up(0.22),
    card2: up(0.15),
    line: up(0.30),
    line2: up(0.20),
  );
}

/// 用户自定义强调色：以输入色为主色，按亮度派生深色 / 柔和底色 / 前景色。
(Color, Color, Color, Color, Color) _customAccentSet(
  Brightness b,
  Color base,
) {
  final dark = b == Brightness.dark;
  final lum = base.computeLuminance();
  // 极暗/极亮输入做最小可见度修正，避免主色在对应主题上完全看不清。
  final main = dark
      ? (lum < 0.16 ? Color.lerp(base, Colors.white, 0.28)! : base)
      : (lum > 0.82 ? Color.lerp(base, Colors.black, 0.18)! : base);
  final deep = Color.lerp(main, Colors.black, dark ? 0.22 : 0.28)!;
  final soft = dark
      ? Color.lerp(main, const Color(0xFF12171A), 0.74)!
      : Color.lerp(main, Colors.white, 0.86)!;
  final on = main.computeLuminance() > 0.46
      ? const Color(0xFF101410)
      : const Color(0xFFF7FAFF);
  final diamond = dark
      ? const Color(0xFF52D9CB)
      : const Color(0xFF137F76);
  return (main, deep, soft, on, diamond);
}

/// 返回 (主色, 深主色, 软背景, 主色上文字, 辅助色)。
(Color, Color, Color, Color, Color) _accentSet(
  Brightness b,
  McAccent a, {
  String customHex = '',
}) {
  if (a == McAccent.custom) {
    final fallback = b == Brightness.dark
        ? const Color(0xFF5B9BF3)
        : const Color(0xFF2F6FD0);
    return _customAccentSet(b, mcParseSurfaceHex(customHex) ?? fallback);
  }
  if (b == Brightness.dark) {
    return switch (a) {
      McAccent.blue => (
        const Color(0xFF5B9BF3),
        const Color(0xFF3A72C4),
        const Color(0xFF1C2C44),
        const Color(0xFF061224),
        const Color(0xFF52D9CB),
      ),
      McAccent.purple => (
        const Color(0xFFB48BEC),
        const Color(0xFF8257C6),
        const Color(0xFF2C223F),
        const Color(0xFF160C24),
        const Color(0xFF52D9CB),
      ),
      McAccent.orange => (
        const Color(0xFFECA268),
        const Color(0xFFC17638),
        const Color(0xFF3B2A1B),
        const Color(0xFF211307),
        const Color(0xFFE7B54C),
      ),
      McAccent.cyan => (
        const Color(0xFF55CFC6),
        const Color(0xFF2C9E96),
        const Color(0xFF173634),
        const Color(0xFF051615),
        const Color(0xFF86C955),
      ),
      McAccent.grass => (
        const Color(0xFF86C955),
        const Color(0xFF5A9A38),
        const Color(0xFF213323),
        const Color(0xFF0D1408),
        const Color(0xFF52D9CB),
      ),
      McAccent.custom => _customAccentSet(
        Brightness.dark,
        const Color(0xFF5B9BF3),
      ),
    };
  }
  return switch (a) {
    McAccent.blue => (
      const Color(0xFF2F6FD0),
      const Color(0xFF1E4F9C),
      const Color(0xFFE6EEFB),
      const Color(0xFFF4F8FF),
      const Color(0xFF137F76),
    ),
    McAccent.purple => (
      const Color(0xFF7B4FBF),
      const Color(0xFF5A3596),
      const Color(0xFFF0E8FA),
      const Color(0xFFFBF7FF),
      const Color(0xFF137F76),
    ),
    McAccent.orange => (
      const Color(0xFFC97A33),
      const Color(0xFF9C571C),
      const Color(0xFFFAEDDE),
      const Color(0xFFFFF8F0),
      const Color(0xFFA0721C),
    ),
    McAccent.cyan => (
      const Color(0xFF17877F),
      const Color(0xFF0E5F59),
      const Color(0xFFE1F4F2),
      const Color(0xFFF0FBFA),
      const Color(0xFF4C8A2B),
    ),
    McAccent.grass => (
      const Color(0xFF4C8A2B),
      const Color(0xFF3B6F21),
      const Color(0xFFE9F1E2),
      const Color(0xFFF5FAF0),
      const Color(0xFF137F76),
    ),
    McAccent.custom => _customAccentSet(
      Brightness.light,
      const Color(0xFF2F6FD0),
    ),
  };
}

/// 顶栏配色：以当前强调色主色为基底做明快渐变（默认强调蓝为亮蓝）。
/// 换紫/橙/青/草绿时顶栏同步换色，深浅色主题各自适配。
({Color start, Color end, Color on}) _mcTopBarSet(
  Brightness brightness,
  Color main,
  Color deep,
) {
  final start = Color.lerp(
    main,
    Colors.white,
    brightness == Brightness.dark ? 0.05 : 0.14,
  )!;
  final end = brightness == Brightness.dark
      ? Color.lerp(main, deep, 0.45)!
      : main;
  // 自定义强调色可能很浅：浅色顶栏自动改用深色前景，保证标题与按钮可读。
  final on = end.computeLuminance() > 0.62
      ? const Color(0xFF0E1724)
      : const Color(0xFFF7FAFF);
  return (start: start, end: end, on: on);
}

/// 预览稿里的调色板。用 [McColors.of] 按当前亮度取色。
class McColors {
  McColors._({
    required this.page,
    required this.shell,
    required this.bar,
    required this.rail,
    required this.card,
    required this.card2,
    required this.line,
    required this.line2,
    required this.text,
    required this.text2,
    required this.muted,
    required this.grass,
    required this.grassDeep,
    required this.grassSoft,
    required this.diamond,
    required this.gold,
    required this.red,
    required this.onGrass,
    required this.gridLine,
    required this.topBarStart,
    required this.topBarEnd,
    required this.onTopBar,
  });

  final Color page;
  final Color shell;
  final Color bar;
  final Color rail;
  final Color card;
  final Color card2;
  final Color line;
  final Color line2;
  final Color text;
  final Color text2;
  final Color muted;
  final Color grass;
  final Color grassDeep;
  final Color grassSoft;
  final Color diamond;
  final Color gold;
  final Color red;
  final Color onGrass;
  final Color gridLine;
  /// 主外壳顶栏渐变与前景色：由当前强调色/亮度派生，不写死某一套蓝色。
  final Color topBarStart;
  final Color topBarEnd;
  final Color onTopBar;

  static final _darkTopBar = _mcTopBarSet(
    Brightness.dark,
    const Color(0xFF86C955),
    const Color(0xFF5A9A38),
  );

  static final McColors dark = McColors._(
    page: const Color(0xFF0A0D0F),
    shell: const Color(0xFF12171A),
    bar: const Color(0xFF171E22),
    rail: const Color(0xFF0E1316),
    card: const Color(0xFF1A2126),
    card2: const Color(0xFF151B1F),
    line: const Color(0xFF2A343A),
    line2: const Color(0xFF212930),
    text: const Color(0xFFE6EBE6),
    text2: const Color(0xFFA5B0A8),
    muted: const Color(0xFF7B867E),
    grass: const Color(0xFF86C955),
    grassDeep: const Color(0xFF5A9A38),
    grassSoft: const Color(0xFF213323),
    diamond: const Color(0xFF52D9CB),
    gold: const Color(0xFFE7B54C),
    red: const Color(0xFFD8624A),
    onGrass: const Color(0xFF0D1408),
    gridLine: const Color(0x08FFFFFF),
    topBarStart: _darkTopBar.start,
    topBarEnd: _darkTopBar.end,
    onTopBar: _darkTopBar.on,
  );

  static final _lightTopBar = _mcTopBarSet(
    Brightness.light,
    const Color(0xFF4C8A2B),
    const Color(0xFF3B6F21),
  );

  static final McColors light = McColors._(
    page: const Color(0xFFDFE4DD),
    shell: const Color(0xFFF4F6F1),
    bar: const Color(0xFFE8EDE4),
    rail: const Color(0xFFEFF2EA),
    card: const Color(0xFFFFFFFF),
    card2: const Color(0xFFF7F9F4),
    line: const Color(0xFFD3DAD1),
    line2: const Color(0xFFE3E8DF),
    text: const Color(0xFF1A2420),
    text2: const Color(0xFF4C5852),
    muted: const Color(0xFF7A857C),
    grass: const Color(0xFF4C8A2B),
    grassDeep: const Color(0xFF3B6F21),
    grassSoft: const Color(0xFFE9F1E2),
    diamond: const Color(0xFF137F76),
    gold: const Color(0xFFA0721C),
    red: const Color(0xFFB44432),
    onGrass: const Color(0xFFF5FAF0),
    gridLine: const Color(0x0A1A2420),
    topBarStart: _lightTopBar.start,
    topBarEnd: _lightTopBar.end,
    onTopBar: _lightTopBar.on,
  );

  /// 按亮度 + 强调色派生调色板：只换主色系，中性色沿用基础版。
  /// custom 档由 [customAccentHex] 派生；HEX 非法时回退默认强调蓝。
  static McColors forAccent(
    Brightness brightness,
    McAccent accent, {
    String customAccentHex = '',
  }) {
    final base = brightness == Brightness.dark ? dark : light;
    final (main, deep, soft, on, diamond) = _accentSet(
      brightness,
      accent,
      customHex: customAccentHex,
    );
    final topBar = _mcTopBarSet(brightness, main, deep);
    return base.copyWith(
      grass: main,
      grassDeep: deep,
      grassSoft: soft,
      onGrass: on,
      diamond: diamond,
      topBarStart: topBar.start,
      topBarEnd: topBar.end,
      onTopBar: topBar.on,
    );
  }

  McColors copyWith({
    Color? page,
    Color? shell,
    Color? bar,
    Color? rail,
    Color? card,
    Color? card2,
    Color? line,
    Color? line2,
    Color? text,
    Color? text2,
    Color? muted,
    Color? grass,
    Color? grassDeep,
    Color? grassSoft,
    Color? onGrass,
    Color? diamond,
    Color? topBarStart,
    Color? topBarEnd,
    Color? onTopBar,
  }) {
    return McColors._(
      page: page ?? this.page,
      shell: shell ?? this.shell,
      bar: bar ?? this.bar,
      rail: rail ?? this.rail,
      card: card ?? this.card,
      card2: card2 ?? this.card2,
      line: line ?? this.line,
      line2: line2 ?? this.line2,
      text: text ?? this.text,
      text2: text2 ?? this.text2,
      muted: muted ?? this.muted,
      grass: grass ?? this.grass,
      grassDeep: grassDeep ?? this.grassDeep,
      grassSoft: grassSoft ?? this.grassSoft,
      diamond: diamond ?? this.diamond,
      gold: gold,
      red: red,
      onGrass: onGrass ?? this.onGrass,
      gridLine: gridLine,
      topBarStart: topBarStart ?? this.topBarStart,
      topBarEnd: topBarEnd ?? this.topBarEnd,
      onTopBar: onTopBar ?? this.onTopBar,
    );
  }

  /// 底色 / 文字色覆盖表。默认方案返回空，保持基础调色板不变。
  /// 只给中性色，强调色系（grass / diamond）完全不碰。
  /// custom 档用 [customHex] 派生；HEX 非法时回退原色，不崩溃。
  static ({Color page, Color shell, Color bar, Color rail, Color card,
      Color card2, Color line, Color line2})? _surfaceOverride(
    Brightness b,
    McSurfaceTone t, {
    String customHex = '',
  }) {
    if (t == McSurfaceTone.custom) {
      final parsed = mcParseSurfaceHex(customHex);
      return parsed == null ? null : _customSurfaceSet(parsed);
    }
    if (t == McSurfaceTone.natural) return null;
    if (b == Brightness.dark) {
      return switch (t) {
        McSurfaceTone.cool => (
          page: const Color(0xFF090D12),
          shell: const Color(0xFF101820),
          bar: const Color(0xFF151E26),
          rail: const Color(0xFF0C1218),
          card: const Color(0xFF17212A),
          card2: const Color(0xFF121A22),
          line: const Color(0xFF26333E),
          line2: const Color(0xFF1C262F),
        ),
        McSurfaceTone.warm => (
          page: const Color(0xFF0F0B09),
          shell: const Color(0xFF1A1512),
          bar: const Color(0xFF211A16),
          rail: const Color(0xFF14100D),
          card: const Color(0xFF241D19),
          card2: const Color(0xFF1D1714),
          line: const Color(0xFF3A2D26),
          line2: const Color(0xFF2B211C),
        ),
        McSurfaceTone.slate => (
          page: const Color(0xFF0B0D0E),
          shell: const Color(0xFF14181A),
          bar: const Color(0xFF1A2022),
          rail: const Color(0xFF101416),
          card: const Color(0xFF1D2426),
          card2: const Color(0xFF171E20),
          line: const Color(0xFF303A3D),
          line2: const Color(0xFF242D30),
        ),
        // 护眼豆绿：低饱和墨绿，长时间注视不刺眼。
        McSurfaceTone.eye => (
          page: const Color(0xFF0E1714),
          shell: const Color(0xFF15211C),
          bar: const Color(0xFF1B2A23),
          rail: const Color(0xFF111B17),
          card: const Color(0xFF1C2B24),
          card2: const Color(0xFF17251F),
          line: const Color(0xFF2C4035),
          line2: const Color(0xFF223129),
        ),
        // 静谧蓝：低亮度冷蓝，比默认冷灰更沉静。
        McSurfaceTone.navy => (
          page: const Color(0xFF0A0F1A),
          shell: const Color(0xFF111827),
          bar: const Color(0xFF172136),
          rail: const Color(0xFF0D1421),
          card: const Color(0xFF18223A),
          card2: const Color(0xFF131C2F),
          line: const Color(0xFF2A3A5C),
          line2: const Color(0xFF1F2C46),
        ),
        // 暖沙：低对比米褐，减少纯白刺激。
        McSurfaceTone.sand => (
          page: const Color(0xFF120F0C),
          shell: const Color(0xFF1E1914),
          bar: const Color(0xFF262019),
          rail: const Color(0xFF18140F),
          card: const Color(0xFF29221A),
          card2: const Color(0xFF221C15),
          line: const Color(0xFF403528),
          line2: const Color(0xFF30281E),
        ),
        McSurfaceTone.natural => null,
        McSurfaceTone.custom => null,
      };
    }
    return switch (t) {
      McSurfaceTone.cool => (
        page: const Color(0xFFDDE5EB),
        shell: const Color(0xFFF1F6FA),
        bar: const Color(0xFFE4EDF4),
        rail: const Color(0xFFEDF3F8),
        card: const Color(0xFFFFFFFF),
        card2: const Color(0xFFF5F9FC),
        line: const Color(0xFFCDD9E3),
        line2: const Color(0xFFDEE8F0),
      ),
      McSurfaceTone.warm => (
        page: const Color(0xFFEAE3D8),
        shell: const Color(0xFFFBF6EE),
        bar: const Color(0xFFF2EBE0),
        rail: const Color(0xFFF8F2E9),
        card: const Color(0xFFFFFFFF),
        card2: const Color(0xFFFDF9F3),
        line: const Color(0xFFDED2C2),
        line2: const Color(0xFFECE2D5),
      ),
      McSurfaceTone.slate => (
        page: const Color(0xFFDCE0E2),
        shell: const Color(0xFFF3F5F6),
        bar: const Color(0xFFE8ECEE),
        rail: const Color(0xFFEFF2F3),
        card: const Color(0xFFFFFFFF),
        card2: const Color(0xFFF7F9FA),
        line: const Color(0xFFCDD5D9),
        line2: const Color(0xFFDFE5E8),
      ),
      // 护眼豆绿浅色：豆沙绿低饱和，减少蓝光刺激。
      McSurfaceTone.eye => (
        page: const Color(0xFFDCE9D9),
        shell: const Color(0xFFF0F6ED),
        bar: const Color(0xFFE4F0DF),
        rail: const Color(0xFFEBF3E7),
        card: const Color(0xFFFCFEFB),
        card2: const Color(0xFFF2F8EF),
        line: const Color(0xFFC9DCC3),
        line2: const Color(0xFFDCE9D7),
      ),
      // 静谧蓝浅色：淡钢蓝。
      McSurfaceTone.navy => (
        page: const Color(0xFFDCE4F0),
        shell: const Color(0xFFF1F5FB),
        bar: const Color(0xFFE4ECF7),
        rail: const Color(0xFFEDF2FA),
        card: const Color(0xFFFDFEFF),
        card2: const Color(0xFFF4F7FC),
        line: const Color(0xFFC9D5E8),
        line2: const Color(0xFFDDE5F1),
      ),
      // 暖沙浅色：米黄褐，接近纸张色。
      McSurfaceTone.sand => (
        page: const Color(0xFFEFE7DA),
        shell: const Color(0xFFFAF6EE),
        bar: const Color(0xFFF2EBE0),
        rail: const Color(0xFFF7F1E8),
        card: const Color(0xFFFFFDF9),
        card2: const Color(0xFFF9F4EB),
        line: const Color(0xFFDCCFBB),
        line2: const Color(0xFFEAE0D0),
      ),
      McSurfaceTone.natural => null,
      McSurfaceTone.custom => null,
    };
  }

  static ({Color text, Color text2, Color muted})? _textOverride(
    Brightness b,
    McTextTone t,
    Color page,
    Color card,
  ) {
    if (t == McTextTone.natural) return null;
    if (t == McTextTone.auto) {
      // 色号由页面背景反相（切换底色时确实变化）；次级色向卡片色插值降对比。
      final base = _mcInvertedText(page);
      return (
        text: base,
        text2: Color.lerp(base, card, 0.20)!,
        muted: Color.lerp(base, card, 0.34)!,
      );
    }
    if (b == Brightness.dark) {
      return switch (t) {
        McTextTone.crisp => (
          text: const Color(0xFFF5F8F5),
          text2: const Color(0xFFC3CEC5),
          muted: const Color(0xFF95A199),
        ),
        McTextTone.soft => (
          text: const Color(0xFFD2DBD3),
          text2: const Color(0xFF97A199),
          muted: const Color(0xFF717C74),
        ),
        // 墨黑档在深色主题下用近白，保持最高对比。
        McTextTone.ink => (
          text: const Color(0xFFFFFFFF),
          text2: const Color(0xFFD5DBD6),
          muted: const Color(0xFFA7B0A9),
        ),
        // 藏青档：冷调浅蓝灰。
        McTextTone.navy => (
          text: const Color(0xFFDCE8FA),
          text2: const Color(0xFFA9BEDC),
          muted: const Color(0xFF8098B8),
        ),
        // 暖褐档：暖调浅米色。
        McTextTone.warm => (
          text: const Color(0xFFF6E9D6),
          text2: const Color(0xFFD3BC9B),
          muted: const Color(0xFFA98F6D),
        ),
        // 堇紫档：紫调浅丁香色。
        McTextTone.violet => (
          text: const Color(0xFFEDDFFF),
          text2: const Color(0xFFC6AEE3),
          muted: const Color(0xFF9C86BB),
        ),
        McTextTone.natural => null,
        McTextTone.auto => null,
      };
    }
    return switch (t) {
      McTextTone.crisp => (
        text: const Color(0xFF0C1611),
        text2: const Color(0xFF37443C),
        muted: const Color(0xFF5E6B62),
      ),
      McTextTone.soft => (
        text: const Color(0xFF36423A),
        text2: const Color(0xFF637067),
        muted: const Color(0xFF8E998F),
      ),
      McTextTone.ink => (
        text: const Color(0xFF080C09),
        text2: const Color(0xFF2A332C),
        muted: const Color(0xFF505B53),
      ),
      McTextTone.navy => (
        text: const Color(0xFF101E33),
        text2: const Color(0xFF344761),
        muted: const Color(0xFF5E7189),
      ),
      McTextTone.warm => (
        text: const Color(0xFF2B1D10),
        text2: const Color(0xFF513C27),
        muted: const Color(0xFF79624A),
      ),
      McTextTone.violet => (
        text: const Color(0xFF251438),
        text2: const Color(0xFF4B3364),
        muted: const Color(0xFF725C8C),
      ),
      McTextTone.natural => null,
      McTextTone.auto => null,
    };
  }

  /// 按 亮度 + 强调色 + 界面底色 + 正文色 派生完整调色板。
  /// auto 档的文字色号由当前底色反相推导，其余档位相互独立。
  static McColors forAppearance(
    Brightness brightness,
    McAccent accent,
    McSurfaceTone surface,
    McTextTone textTone, {
    String customSurfaceHex = '',
    String customAccentHex = '',
  }) {
    var c = forAccent(
      brightness,
      accent,
      customAccentHex: customAccentHex,
    );
    final s = _surfaceOverride(
      brightness,
      surface,
      customHex: customSurfaceHex,
    );
    if (s != null) {
      c = c.copyWith(
        page: s.page,
        shell: s.shell,
        bar: s.bar,
        rail: s.rail,
        card: s.card,
        card2: s.card2,
        line: s.line,
        line2: s.line2,
      );
    }
    // auto 档用「已套用底色覆盖之后」的页面色反相，文字色号因此总与当前底色相反。
    final t = _textOverride(brightness, textTone, c.page, c.card);
    if (t != null) {
      c = c.copyWith(text: t.text, text2: t.text2, muted: t.muted);
    }
    return c;
  }

  /// 优先读主题里注入的强调色板，未注入时回退默认绿（兼容未换装的测试壳）。
  static McColors of(BuildContext context) {
    final theme = Theme.of(context);
    final ext = theme.extension<McAccentTheme>();
    if (ext != null) return ext.colors;
    return theme.brightness == Brightness.dark ? dark : light;
  }

  /// 预览稿里的等宽字体（路径 / 日志时间 / 键名）。
  static const TextStyle mono = TextStyle(
    fontFamily: 'Cascadia Mono',
    fontFamilyFallback: ['Consolas', 'monospace'],
  );
}

/// 把当前调色板注入 Theme，让 [McColors.of] 能读到强调色。
/// copyWith / lerp 先给恒等实现：主题切换走 MaterialApp 重建，不做插值过渡。
class McAccentTheme extends ThemeExtension<McAccentTheme> {
  const McAccentTheme(this.colors);

  final McColors colors;

  @override
  McAccentTheme copyWith({McColors? colors}) =>
      McAccentTheme(colors ?? this.colors);

  @override
  McAccentTheme lerp(ThemeExtension<McAccentTheme>? other, double t) => this;
}

/// 卡片 / 对话框圆角配置，随 [buildMcTheme.cardRadius] 注入主题。
///
/// 组件用 [McCardRadius.of] 读取；未换装的测试壳回退 [mcCardRadius]。
class McShapeTheme extends ThemeExtension<McShapeTheme> {
  const McShapeTheme(this.cardRadius);

  final double cardRadius;

  @override
  McShapeTheme copyWith({double? cardRadius}) =>
      McShapeTheme(cardRadius ?? this.cardRadius);

  @override
  McShapeTheme lerp(ThemeExtension<McShapeTheme>? other, double t) => this;

  static double of(BuildContext context) {
    final ext = Theme.of(context).extension<McShapeTheme>();
    return ext?.cardRadius ?? mcCardRadius;
  }
}

/// 把预览稿的配色灌进 Material 主题，既有页面里的 Card / Button /
/// TextField / Switch / Chip 等无需逐个重写就能自动换装。
ThemeData buildMcTheme(
  Brightness brightness, {
  McAccent accent = McAccent.grass,
  McSurfaceTone surface = McSurfaceTone.natural,
  McTextTone textTone = McTextTone.auto,
  /// 自定义界面底色 HEX，仅 surface=custom 时生效。
  String customSurfaceHex = '',
  /// 自定义强调色 HEX，仅 accent=custom 时生效。
  String customAccentHex = '',
  /// 卡片 / 对话框圆角；默认沿用历史 12px。
  double cardRadius = mcCardRadius,
}) {
  final c = McColors.forAppearance(
    brightness,
    accent,
    surface,
    textTone,
    customSurfaceHex: customSurfaceHex,
    customAccentHex: customAccentHex,
  );
  final base = ThemeData(
    useMaterial3: true,
    brightness: brightness,
    fontFamily: 'Segoe UI',
    fontFamilyFallback: const ['Microsoft YaHei UI', 'Microsoft YaHei'],
  );
  final scheme = ColorScheme(
    brightness: brightness,
    primary: c.grass,
    onPrimary: c.onGrass,
    primaryContainer: c.grassSoft,
    onPrimaryContainer: c.grass,
    secondary: c.diamond,
    onSecondary: c.onGrass,
    secondaryContainer: c.grassSoft,
    onSecondaryContainer: c.diamond,
    tertiary: c.gold,
    onTertiary: c.onGrass,
    tertiaryContainer: c.card2,
    onTertiaryContainer: c.gold,
    error: c.red,
    onError: c.onGrass,
    errorContainer: c.card2,
    onErrorContainer: c.red,
    surface: c.card,
    onSurface: c.text,
    surfaceContainerHighest: c.card2,
    surfaceContainerHigh: c.card2,
    surfaceContainer: c.card2,
    surfaceContainerLow: c.card2,
    onSurfaceVariant: c.text2,
    outline: c.muted,
    outlineVariant: c.line,
    inverseSurface: c.text,
    onInverseSurface: c.shell,
    shadow: Colors.black,
    scrim: Colors.black,
  );

  final btnText = TextStyle(fontSize: 12.5, color: c.text2);
  final small = ButtonStyle(
    minimumSize: WidgetStateProperty.all(const Size(0, 34)),
    maximumSize: WidgetStateProperty.all(const Size(double.infinity, 34)),
    padding: WidgetStateProperty.all(
      const EdgeInsets.symmetric(horizontal: 13),
    ),
    shape: WidgetStateProperty.all(
      RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
    ),
    textStyle: WidgetStateProperty.all(btnText),
    iconSize: WidgetStateProperty.all(15),
  );

  return base.copyWith(
    extensions: {McAccentTheme(c), McShapeTheme(cardRadius)},
    colorScheme: scheme,
    scaffoldBackgroundColor: c.shell,
    canvasColor: c.shell,
    dividerColor: c.line2,
    hoverColor: c.grassSoft,
    splashColor: c.grassSoft.withValues(alpha: 0.55),
    highlightColor: c.grassSoft.withValues(alpha: 0.32),
    // Material 3 默认 InkSparkle（彩色闪烁偏花哨），工具软件改用简洁的
    // 圆形扩散水波，点击反馈清晰又不喧宾夺主。
    splashFactory: InkSplash.splashFactory,
    textTheme: base.textTheme
        .apply(
          bodyColor: c.text,
          displayColor: c.text,
          decorationColor: c.text,
        )
        .copyWith(
          bodySmall: TextStyle(fontSize: 11.5, color: c.muted),
          labelSmall: TextStyle(fontSize: 10.5, color: c.muted),
          titleMedium: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: c.text,
          ),
        ),
    appBarTheme: AppBarTheme(
      backgroundColor: c.bar,
      foregroundColor: c.text,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
    ),
    cardTheme: CardThemeData(
      color: c.card,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shadowColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(cardRadius),
        side: BorderSide(color: c.line),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: small
          .copyWith(
            // 按压/hover 反馈：hover 稍亮、按下加深，让点击有即时视觉响应，
            // 而不是"点在一张静态图上"。优先级 disabled > pressed > hovered > 常态。
            backgroundColor: WidgetStateProperty.resolveWith((states) {
              if (states.contains(WidgetState.disabled)) return c.card2;
              if (states.contains(WidgetState.pressed)) return c.grassDeep;
              if (states.contains(WidgetState.hovered)) {
                return c.grass.withValues(alpha: 0.86);
              }
              return c.grass;
            }),
            foregroundColor: WidgetStateProperty.resolveWith((states) {
              if (states.contains(WidgetState.disabled)) return c.muted;
              return c.onGrass;
            }),
            side: WidgetStateProperty.all(BorderSide(color: c.grass)),
            // 按下时轻微内缩，给出"按到了"的触感。
            padding: WidgetStateProperty.resolveWith((states) {
              if (states.contains(WidgetState.pressed)) {
                return const EdgeInsets.symmetric(horizontal: 12, vertical: 0);
              }
              return const EdgeInsets.symmetric(horizontal: 13, vertical: 0);
            }),
          )
          .copyWith(
            textStyle: WidgetStateProperty.all(
              TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
            ),
          ),
    ),
    elevatedButtonTheme: ElevatedButtonThemeData(
      style: small.copyWith(
        backgroundColor: WidgetStateProperty.all(c.grass),
        foregroundColor: WidgetStateProperty.all(c.onGrass),
        elevation: WidgetStateProperty.all(0),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: small.copyWith(
        backgroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.pressed)) return c.grassSoft;
          if (states.contains(WidgetState.hovered)) return c.grassSoft.withValues(alpha: 0.5);
          return c.card2;
        }),
        foregroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.hovered)) return c.grassDeep;
          return c.text2;
        }),
        side: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.hovered)) {
            return BorderSide(color: c.grass.withValues(alpha: 0.55));
          }
          return BorderSide(color: c.line);
        }),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: ButtonStyle(
        minimumSize: WidgetStateProperty.all(const Size(0, 30)),
        padding: WidgetStateProperty.all(
          const EdgeInsets.symmetric(horizontal: 8),
        ),
        foregroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) return c.muted;
          if (states.contains(WidgetState.pressed)) return c.grassDeep;
          if (states.contains(WidgetState.hovered)) return c.grass;
          return c.text2;
        }),
        backgroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.focused)) {
            return c.grassSoft.withValues(alpha: 0.45);
          }
          return Colors.transparent;
        }),
        overlayColor: WidgetStateProperty.all(c.grassSoft),
        textStyle: WidgetStateProperty.all(const TextStyle(fontSize: 12)),
        shape: WidgetStateProperty.all(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
        ),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: ButtonStyle(
        foregroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.disabled)) return c.muted;
          if (states.contains(WidgetState.hovered)) return c.grass;
          return c.text2;
        }),
        backgroundColor: WidgetStateProperty.resolveWith((states) {
          if (states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.focused)) {
            return c.grassSoft.withValues(alpha: 0.5);
          }
          return Colors.transparent;
        }),
        overlayColor: WidgetStateProperty.all(c.grassSoft),
        iconSize: WidgetStateProperty.all(18),
        minimumSize: WidgetStateProperty.all(const Size(30, 30)),
        padding: WidgetStateProperty.all(EdgeInsets.zero),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: c.card2,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
      labelStyle: TextStyle(fontSize: 11.5, color: c.muted),
      hintStyle: TextStyle(fontSize: 12, color: c.muted),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(5),
        borderSide: BorderSide(color: c.line),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(5),
        borderSide: BorderSide(color: c.line),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(5),
        borderSide: BorderSide(color: c.diamond),
      ),
    ),
    dropdownMenuTheme: DropdownMenuThemeData(
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: c.card2,
        isDense: true,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(5),
          borderSide: BorderSide(color: c.line),
        ),
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? c.grass : c.muted,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? c.grassSoft : c.card2,
      ),
      trackOutlineColor: WidgetStateProperty.all(c.line),
    ),
    checkboxTheme: CheckboxThemeData(
      side: BorderSide(color: c.line),
      fillColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? c.grass : Colors.transparent,
      ),
      checkColor: WidgetStateProperty.all(c.onGrass),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: c.card2,
      selectedColor: c.grassSoft,
      labelStyle: TextStyle(fontSize: 11.5, color: c.text2),
      side: BorderSide(color: c.line),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
    ),
    listTileTheme: ListTileThemeData(
      textColor: c.text,
      iconColor: c.text2,
      dense: true,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
    ),
    dividerTheme: DividerThemeData(color: c.line2, thickness: 1, space: 1),
    dialogTheme: DialogThemeData(
      backgroundColor: c.shell,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(cardRadius),
        side: BorderSide(color: c.line),
      ),
      titleTextStyle: TextStyle(
        fontSize: 13.5,
        fontWeight: FontWeight.w600,
        color: c.text,
      ),
      contentTextStyle: TextStyle(fontSize: 12, color: c.text2),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: c.card2,
        border: Border.all(color: c.line),
        borderRadius: BorderRadius.circular(5),
      ),
      textStyle: TextStyle(fontSize: 11.5, color: c.text2),
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: c.card2,
      contentTextStyle: TextStyle(fontSize: 12.5, color: c.text),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(6),
        side: BorderSide(color: c.line),
      ),
      behavior: SnackBarBehavior.floating,
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: c.grass,
      linearTrackColor: c.card2,
      circularTrackColor: c.card2,
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: c.card,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(6),
        side: BorderSide(color: c.line),
      ),
      textStyle: TextStyle(fontSize: 12.5, color: c.text2),
    ),
    scrollbarTheme: ScrollbarThemeData(
      thumbColor: WidgetStateProperty.all(c.line),
      thickness: WidgetStateProperty.all(6),
      radius: const Radius.circular(3),
    ),
    disabledColor: c.muted,
    hintColor: c.muted,
  );
}

/// 统一的卡片圆角（借鉴 PCL2 的大圆角白卡）：面板 / KPI / 对话框都用它。
const double mcCardRadius = 12;

/// 卡片微阴影：浅色主题给极淡投影制造层次，深色主题靠边框不靠阴影。
List<BoxShadow> mcCardShadow(Brightness brightness) =>
    brightness == Brightness.dark
        ? const []
        : const [
            BoxShadow(
              color: Color(0x0A1A2420),
              blurRadius: 12,
              offset: Offset(0, 3),
            ),
          ];

/// 预览稿的按钮形状常量，供自定义按钮复用。
final mcButtonShape = RoundedRectangleBorder(
  borderRadius: BorderRadius.circular(8),
);
