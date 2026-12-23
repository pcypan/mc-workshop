/// 统一的「暂停 / 继续」按钮：监听下载注册表，自动反映会话暂停状态。
///
/// - [DownloadPauseButton] 绑定某个明确会话，用于卡片/面板；
/// - [ActiveDownloadPauseButton] 自动找最新一条在途且可暂停的会话，
///   用于只显示一行状态文字的页面（如启动准备遮罩）。
library;

import 'package:material_ui/material_ui.dart';

import '../launcher/download_manager.dart';
import '../launcher/download_registry.dart';
import 'theme.dart';

class DownloadPauseButton extends StatefulWidget {
  final DownloadSession session;
  final DownloadManager? manager;
  final double fontSize;
  final bool iconOnly;
  final String tooltipPause;
  final String tooltipResume;

  const DownloadPauseButton({
    super.key,
    required this.session,
    this.manager,
    this.fontSize = 11,
    this.iconOnly = false,
    this.tooltipPause = '暂停下载',
    this.tooltipResume = '继续下载',
  });

  @override
  State<DownloadPauseButton> createState() => _DownloadPauseButtonState();
}

class _DownloadPauseButtonState extends State<DownloadPauseButton> {
  DownloadManager get _manager => widget.manager ?? DownloadManager.instance;
  DownloadRegistry get _registry => _manager.registry;

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _registry.addListener(_onChanged);
  }

  @override
  void didUpdateWidget(covariant DownloadPauseButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldReg = (oldWidget.manager ?? DownloadManager.instance).registry;
    if (!identical(oldReg, _registry)) {
      oldReg.removeListener(_onChanged);
      _registry.addListener(_onChanged);
    }
  }

  @override
  void dispose() {
    _registry.removeListener(_onChanged);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.session;
    final m = _manager;
    final running = s.status == DownloadSessionStatus.running ||
        s.status == DownloadSessionStatus.paused;
    if (!running || !m.sessionPausable(s)) return const SizedBox.shrink();
    final c = McColors.of(context);
    final paused = m.isSessionPaused(s);
    final icon = Icon(
      paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
      size: widget.fontSize + 4,
      color: c.text2,
    );
    final tip = paused ? widget.tooltipResume : widget.tooltipPause;
    if (widget.iconOnly) {
      return Tooltip(
        message: tip,
        child: IconButton(
          onPressed: () => m.toggleSessionPause(s),
          icon: icon,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 24, minHeight: 24),
        ),
      );
    }
    return TextButton.icon(
      onPressed: () => m.toggleSessionPause(s),
      icon: icon,
      label: Text(
        paused ? '继续' : '暂停',
        style: TextStyle(fontSize: widget.fontSize, color: c.text2),
      ),
      style: TextButton.styleFrom(
        minimumSize: Size.zero,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    );
  }
}

/// 自动绑定最新一条在途且可暂停的下载会话。
class ActiveDownloadPauseButton extends StatefulWidget {
  final DownloadManager? manager;
  final String? labelContains;
  final double fontSize;

  const ActiveDownloadPauseButton({
    super.key,
    this.manager,
    this.labelContains,
    this.fontSize = 11,
  });

  @override
  State<ActiveDownloadPauseButton> createState() =>
      _ActiveDownloadPauseButtonState();
}

class _ActiveDownloadPauseButtonState extends State<ActiveDownloadPauseButton> {
  DownloadManager get _manager => widget.manager ?? DownloadManager.instance;
  DownloadRegistry get _registry => _manager.registry;

  void _onChanged() {
    if (mounted) setState(() {});
  }

  @override
  void initState() {
    super.initState();
    _registry.addListener(_onChanged);
  }

  @override
  void didUpdateWidget(covariant ActiveDownloadPauseButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldReg = (oldWidget.manager ?? DownloadManager.instance).registry;
    if (!identical(oldReg, _registry)) {
      oldReg.removeListener(_onChanged);
      _registry.addListener(_onChanged);
    }
  }

  @override
  void dispose() {
    _registry.removeListener(_onChanged);
    super.dispose();
  }

  DownloadSession? _pick() {
    final m = _manager;
    for (final s in _registry.sessions) {
      final running = s.status == DownloadSessionStatus.running ||
          s.status == DownloadSessionStatus.paused;
      if (!running) continue;
      if (!m.sessionPausable(s)) continue;
      if (widget.labelContains != null &&
          widget.labelContains!.isNotEmpty &&
          !s.label.contains(widget.labelContains!)) {
        continue;
      }
      return s;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final s = _pick();
    if (s == null) return const SizedBox.shrink();
    return DownloadPauseButton(
      session: s,
      manager: _manager,
      fontSize: widget.fontSize,
    );
  }
}
