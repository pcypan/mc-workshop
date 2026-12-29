part of 'main.dart';

class _TopBarIconButton extends StatefulWidget {
  const _TopBarIconButton({
    super.key,
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.active = false,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final bool active;

  @override
  State<_TopBarIconButton> createState() => _TopBarIconButtonState();
}

class _TopBarIconButtonState extends State<_TopBarIconButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return Tooltip(
      message: widget.tooltip,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hover = true),
        onExit: (_) => setState(() => _hover = false),
        child: GestureDetector(
          onTap: widget.onTap,
          child: Container(
            width: 40,
            height: 38,
            margin: const EdgeInsets.symmetric(horizontal: 2),
            decoration: BoxDecoration(
              color: widget.active || _hover
                  ? c.onTopBar.withValues(alpha: widget.active ? 0.96 : 0.14)
                  : Colors.transparent,
              shape: BoxShape.circle,
            ),
            child: Icon(
              widget.icon,
              size: 20,
              color: widget.active ? c.topBarEnd : c.onTopBar,
            ),
          ),
        ),
      ),
    );
  }
}

class _AreaNavButton extends StatefulWidget {
  const _AreaNavButton({
    super.key,
    required this.label,
    required this.active,
    required this.onTap,
  });
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  State<_AreaNavButton> createState() => _AreaNavButtonState();
}

class _AreaNavButtonState extends State<_AreaNavButton> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    final active = widget.active;
    return MouseRegion(
      cursor: SystemMouseCursors.click,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onTap: widget.onTap,
        child: Container(
          height: 34,
          margin: const EdgeInsets.symmetric(horizontal: 2),
          padding: const EdgeInsets.symmetric(horizontal: 11),
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: active
                ? c.grassSoft
                : _hover
                ? c.grassSoft.withValues(alpha: 0.45)
                : Colors.transparent,
            borderRadius: BorderRadius.circular(7),
          ),
          child: Text(
            widget.label,
            style: TextStyle(
              color: active ? c.grassDeep : c.text2,
              fontSize: 12.5,
              fontWeight: active ? FontWeight.w700 : FontWeight.w500,
            ),
          ),
        ),
      ),
    );
  }
}

/// 标题栏右侧的窗口控制按钮（最小化 / 最大化·还原 / 关闭）。
/// 关闭按钮 hover 时红底白字，贴近 Windows 原生观感。
class _WinCtrlBtn extends StatefulWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback onPressed;
  final bool isClose;
  const _WinCtrlBtn({
    required this.icon,
    required this.tooltip,
    required this.onPressed,
    this.isClose = false,
  });

  @override
  State<_WinCtrlBtn> createState() => _WinCtrlBtnState();
}

class _WinCtrlBtnState extends State<_WinCtrlBtn> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final c = McColors.of(context);
    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: InkWell(
        onTap: widget.onPressed,
        hoverColor: widget.isClose
            ? Colors.redAccent
            : c.onTopBar.withValues(alpha: 0.14),
        child: Container(
          width: 42,
          height: 64,
          alignment: Alignment.center,
          child: Icon(
            widget.icon,
            size: 15,
            color: c.onTopBar.withValues(
              alpha: _hover && !widget.isClose ? 1 : 0.92,
            ),
          ),
        ),
      ),
    );
  }
}
