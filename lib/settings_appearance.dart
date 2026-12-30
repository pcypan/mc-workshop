part of 'settings_tab.dart';

extension _SettingsAppearance on _SettingsTabState {
  Widget _themeModeCard(McColors c, String value, String label) {
    final selected = widget.cfg.themeMode == value;
    Widget pane(bool dark) => Container(
      color: dark ? const Color(0xFF222E38) : const Color(0xFFF1F4F8),
      padding: const EdgeInsets.all(8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 16,
            height: 5,
            decoration: BoxDecoration(
              color: dark ? const Color(0xFF3A4A57) : const Color(0xFFD7DEE7),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
          const SizedBox(height: 5),
          Container(
            width: 28,
            height: 5,
            decoration: BoxDecoration(
              color: dark ? const Color(0xFF33434F) : const Color(0xFFE0E6ED),
              borderRadius: BorderRadius.circular(2),
            ),
          ),
        ],
      ),
    );
    return InkWell(
      key: Key('settings_theme_$value'),
      borderRadius: BorderRadius.circular(9),
      onTap: () {
        if (selected) return;
        _refreshUi(() => widget.cfg.themeMode = value);
        widget.cfg.saveConfig();
        widget.onLog('主题模式已切换为：$label');
        widget.onThemeChanged?.call();
      },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        width: 112,
        padding: const EdgeInsets.all(7),
        decoration: BoxDecoration(
          color: c.card,
          borderRadius: BorderRadius.circular(9),
          border: Border.all(
            color: selected ? c.grass : c.line2,
            width: selected ? 1.6 : 1,
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: SizedBox(
                height: 40,
                child: value == 'system'
                    ? Row(
                        children: [
                          Expanded(child: pane(false)),
                          Expanded(child: pane(true)),
                        ],
                      )
                    : pane(value == 'dark'),
              ),
            ),
            const SizedBox(height: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: selected ? FontWeight.w700 : FontWeight.w500,
                color: selected ? c.grassDeep : c.text2,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _accentDot(String value, String label, Color swatch) {
    final selected = widget.cfg.accentColor == value;
    return Tooltip(
      message: label,
      child: InkWell(
        key: Key('settings_accent_$value'),
        customBorder: const CircleBorder(),
        onTap: () {
          if (selected) return;
          _refreshUi(() => widget.cfg.accentColor = value);
          widget.cfg.saveConfig();
          widget.onLog('强调色 已切换为：$label');
          widget.onThemeChanged?.call();
        },
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 150),
          width: 30,
          height: 30,
          padding: const EdgeInsets.all(3),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(
              color: selected ? swatch : Colors.transparent,
              width: 2,
            ),
          ),
          child: Container(
            decoration: BoxDecoration(color: swatch, shape: BoxShape.circle),
          ),
        ),
      ),
    );
  }

  Widget _appearanceRow(
    McColors c, {
    required String title,
    required String subtitle,
    required Widget trailing,
  }) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: TextStyle(
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                    color: c.text,
                  ),
                ),
                const SizedBox(height: 2),
                Text(subtitle, style: TextStyle(fontSize: 11, color: c.muted)),
              ],
            ),
          ),
          const SizedBox(width: 12),
          trailing,
        ],
      ),
    );
  }

  /// 配色色块：强调色 / 界面底色 / 正文色共用同一套外观与交互。
  /// 选中态加外圈 + 色点，切换后重建 MaterialApp 即时生效。
  Widget _toneChip({
    required String group,
    required String value,
    required String label,
    required Color swatch,
    VoidCallback? onTap,
  }) {
    final selected = switch (group) {
      'accent' => widget.cfg.accentColor == value,
      'surface' => widget.cfg.surfaceColor == value,
      _ => widget.cfg.textColor == value,
    };
    final groupLabel = switch (group) {
      'accent' => '强调色',
      'surface' => '界面底色',
      _ => '正文色',
    };
    final c = McColors.of(context);
    final lowContrast = swatch.computeLuminance() > 0.9;
    return InkWell(
      key: Key('settings_${group}_$value'),
      borderRadius: BorderRadius.circular(20),
      onTap:
          onTap ??
          () {
            if (selected) return;
            _refreshUi(() {
              switch (group) {
                case 'accent':
                  widget.cfg.accentColor = value;
                case 'surface':
                  widget.cfg.surfaceColor = value;
                default:
                  widget.cfg.textColor = value;
              }
            });
            widget.cfg.saveConfig();
            widget.onLog('$groupLabel 已切换为：$label');
            widget.onThemeChanged?.call();
          },
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 160),
        padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
        decoration: BoxDecoration(
          color: selected
              ? swatch.withValues(alpha: 0.12)
              : (lowContrast ? c.page : Theme.of(context).cardTheme.color),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(
            color: selected
                ? c.grass
                : (lowContrast ? c.line2 : swatch.withValues(alpha: 0.35)),
            width: selected ? 1.6 : 1,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 13,
              height: 13,
              decoration: BoxDecoration(
                color: swatch,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white.withValues(alpha: 0.5)),
              ),
            ),
            const SizedBox(width: 7),
            Text(
              label,
              style: TextStyle(
                fontSize: 12,
                color: selected ? (lowContrast ? c.grassDeep : swatch) : null,
                fontWeight: selected ? FontWeight.w600 : null,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Color _accentPreviewColor() {
    final hex = mcParseSurfaceHex(widget.cfg.accentCustomHex);
    if (hex != null) return hex;
    final current = widget.cfg.accentColor;
    for (final opt in kAccentOptions) {
      if (opt.value == current) return opt.swatch;
    }
    return McColors.of(context).grass;
  }

  /// 打开可视化拾色器设置自定义强调色；确认后写回配置并即时重建主题。
  Future<void> _pickCustomAccentColor() async {
    final current = _accentPreviewColor();
    final picked = await ColorPickerDialog.show(
      context,
      initialColor: current,
      title: '选择强调色',
    );
    if (picked == null || !mounted) return;
    final hex = mcColorToHex(picked);
    _refreshUi(() {
      widget.cfg.accentCustomHex = hex;
      widget.cfg.accentColor = 'custom';
      _accentCustomCtl.text = hex;
    });
    widget.cfg.saveConfig();
    widget.onLog('强调色已切换为：$hex');
    widget.onThemeChanged?.call();
  }

  /// 打开可视化拾色器设置界面底色；确认后写回配置并即时重建主题。
  Future<void> _pickCustomSurfaceColor() async {
    final current =
        mcParseSurfaceHex(widget.cfg.surfaceCustomHex) ??
        McColors.of(context).card;
    final picked = await ColorPickerDialog.show(
      context,
      initialColor: current,
      title: '选择界面底色',
    );
    if (picked == null || !mounted) return;
    final hex = mcColorToHex(picked);
    _refreshUi(() {
      widget.cfg.surfaceCustomHex = hex;
      widget.cfg.surfaceColor = 'custom';
      _surfaceCustomCtl.text = hex;
    });
    widget.cfg.saveConfig();
    widget.onLog('界面底色已切换为：$hex');
    widget.onThemeChanged?.call();
  }

  Future<void> _pickWallpaper() async {
    final result = await FilePicker.platform.pickFiles(
      dialogTitle: '选择壁纸图片',
      type: FileType.custom,
      allowedExtensions: ['png', 'jpg', 'jpeg', 'webp', 'bmp'],
    );
    if (result == null || result.files.single.path == null) return;
    _refreshUi(() {
      widget.cfg.wallpaperPath = result.files.single.path!;
      // 旧配置可能把透明度调成 0（完全遮住壁纸）；重新选择壁纸时
      // 自动恢复到默认可见度，避免选完壁纸却看不到任何变化。
      if (widget.cfg.wallpaperOpacity <= 0) {
        widget.cfg.wallpaperOpacity = 0.18;
      }
    });
    widget.cfg.saveConfig();
    widget.onLog('已设置壁纸：${widget.cfg.wallpaperPath}');
    widget.onThemeChanged?.call();
  }
}
