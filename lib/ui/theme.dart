// MC 风格主题：对应 UI 预览稿里的 CSS 变量（深/浅两套）。
// 这里只管外观，不含任何业务逻辑。
library;

import 'package:flutter/material.dart';

/// 强调色方案：草绿（默认）之外提供蓝 / 紫 / 橙 / 青，参考 HMCL 的主题自定义。
/// 只替换主色系（grass / grassDeep / grassSoft / onGrass / diamond），
/// 中性色（页面 / 卡片 / 文字 / 边框）保持两套亮度原样，保证对比度稳定。
enum McAccent { grass, blue, purple, orange, cyan }

McAccent mcAccentFromString(String? v) => switch (v) {
  'blue' => McAccent.blue,
  'purple' => McAccent.purple,
  'orange' => McAccent.orange,
  'cyan' => McAccent.cyan,
  _ => McAccent.grass,
};

/// 返回 (主色, 深主色, 软背景, 主色上文字, 辅助色)。
(Color, Color, Color, Color, Color) _accentSet(
  Brightness b,
  McAccent a,
) {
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
  };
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
  );

  /// 按亮度 + 强调色派生调色板：只换主色系，中性色沿用基础版。
  static McColors forAccent(Brightness brightness, McAccent accent) {
    final base = brightness == Brightness.dark ? dark : light;
    if (accent == McAccent.grass) return base;
    final (main, deep, soft, on, diamond) = _accentSet(brightness, accent);
    return base.copyWith(
      grass: main,
      grassDeep: deep,
      grassSoft: soft,
      onGrass: on,
      diamond: diamond,
    );
  }

  McColors copyWith({
    Color? grass,
    Color? grassDeep,
    Color? grassSoft,
    Color? onGrass,
    Color? diamond,
  }) {
    return McColors._(
      page: page,
      shell: shell,
      bar: bar,
      rail: rail,
      card: card,
      card2: card2,
      line: line,
      line2: line2,
      text: text,
      text2: text2,
      muted: muted,
      grass: grass ?? this.grass,
      grassDeep: grassDeep ?? this.grassDeep,
      grassSoft: grassSoft ?? this.grassSoft,
      diamond: diamond ?? this.diamond,
      gold: gold,
      red: red,
      onGrass: onGrass ?? this.onGrass,
      gridLine: gridLine,
    );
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

/// 把预览稿的配色灌进 Material 主题，既有页面里的 Card / Button /
/// TextField / Switch / Chip 等无需逐个重写就能自动换装。
ThemeData buildMcTheme(
  Brightness brightness, {
  McAccent accent = McAccent.grass,
}) {
  final c = McColors.forAccent(brightness, accent);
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
    extensions: {McAccentTheme(c)},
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
        borderRadius: BorderRadius.circular(mcCardRadius),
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
        borderRadius: BorderRadius.circular(mcCardRadius),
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
