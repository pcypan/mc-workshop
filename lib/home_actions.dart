part of 'main.dart';

extension _HomeActions on _HomePageState {
  /// 窗口拖拽/缩放会高频触发，防抖 600ms 后再写入配置。
  ///
  /// 最大化时不要把全屏后的窗口尺寸当成普通尺寸写回配置，否则下次启动
  /// 记录的「还原尺寸」就等于全屏，点还原按钮会看起来完全没反应。
  void _scheduleWindowSave() {
    _windowSaveTimer?.cancel();
    _windowSaveTimer = Timer(const Duration(milliseconds: 600), () {
      unawaited(_saveWindowState());
    });
  }

  Future<void> _saveWindowState() async {
    try {
      final isMax = await windowManager.isMaximized();
      if (!isMax) {
        final bounds = await windowManager.getBounds();
        _cfg
          ..windowX = bounds.left
          ..windowY = bounds.top
          ..windowWidth = bounds.width
          ..windowHeight = bounds.height;
      }
      _cfg.windowMaximized = isMax;
      _cfg.saveConfig();
    } catch (_) {}
  }
  String _stamp() {
    final n = DateTime.now();
    String two(int v) => '$v'.padLeft(2, '0');
    return '[${two(n.hour)}:${two(n.minute)}:${two(n.second)}]';
  }

  void _logMsg(String s) {
    _translateLog.append('info', s);
    _appendLogLine(s);
  }

  /// 日志先进缓冲，120 ms 合并提交一次 [_log]。
  ///
  /// 直接 `_refreshUi(() => _log = '<新行>\n$_log')` 有两个坑：一是每条日志
  /// 都重建整页；二是字符串不可变，每次拼接都要把整份历史复制一遍，日志越
  /// 长单次分配越大，几万行后每次都是几百 KB 的短命对象，GC 被迫频繁跑
  /// major collection，界面就一顿一顿——这跟系统还剩多少物理内存无关。
  void _appendLogLine(String line) {
    if (!mounted) return;
    _logPending = '${_stamp()} $line\n$_logPending';
    if (_logFlushTimer?.isActive ?? false) return;
    _logFlushTimer = Timer(const Duration(milliseconds: 120), () {
      _logFlushTimer = null;
      if (!mounted) return;
      _refreshUi(() {
        _log = _trimLog('$_logPending$_log');
        _logPending = '';
      });
    });
  }

  /// 只保留最近 [_HomePageState._maxLogChars] 个字符（按行对齐），防止字符串无限变长。
  static String _trimLog(String s) {
    if (s.length <= _HomePageState._maxLogChars) return s;
    final cut = s.indexOf('\n', s.length - _HomePageState._maxLogChars);
    return cut > 0 ? s.substring(0, cut) : s.substring(s.length - _HomePageState._maxLogChars);
  }

  /// 立即把缓冲并进 [_log]：导出诊断包、复制日志时用，别丢最后几条。
  String _flushLogNow() {
    if (_logPending.isEmpty) return _log;
    _log = _trimLog('$_logPending$_log');
    _logPending = '';
    _logFlushTimer?.cancel();
    _logFlushTimer = null;
    return _log;
  }

  /// 失败队列条数变化时更新侧栏徽标；只在数字真变了才 setState。
  void _refreshFailureCount() {
    if (!mounted) return;
    final n = _failureQueue.unresolvedCount;
    if (n != _failureCount) _refreshUi(() => _failureCount = n);
  }

  /// 统一的分级提示条：图标 + 语义配色 + 圆角阴影，比纯文字更醒目。
  /// [kind]：success=成功 / warn=警告错误 / info=普通信息。
  void _showToast(
    String s, {
    required IconData icon,
    required Color color,
    required Color fg,
    required Duration duration,
  }) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      try {
        final messenger = ScaffoldMessenger.maybeOf(context);
        if (messenger == null) return;
        messenger.showSnackBar(
          SnackBar(
            content: Row(
              children: [
                Icon(icon, size: 18, color: fg),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    s,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12.5,
                      color: Theme.of(context).colorScheme.onSurface,
                      height: 1.35,
                    ),
                  ),
                ),
              ],
            ),
            backgroundColor: color,
            behavior: SnackBarBehavior.floating,
            duration: duration,
            elevation: 4,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
              side: BorderSide(color: fg.withValues(alpha: 0.5)),
            ),
            margin: const EdgeInsets.fromLTRB(20, 0, 20, 22),
          ),
        );
      } catch (_) {
        // 提示失败不影响主流程，错误仍已记入日志页。
      }
    });
  }

  void _warnMsg(String s) {
    // 所有警告同时写结构化日志与 crash log：前者供 UI 检索，后者供诊断包。
    _translateLog.append('warn', s);
    logDiagnostic(s);
    if (mounted) {
      _refreshUi(() {
        _issues.insert(0, s);
        // 提示列表同样封顶：批量失败时几百条全留在内存里，日志页每次
        // build 还要重新过滤一遍，越用越卡。
        if (_issues.length > _HomePageState._maxIssues) {
          _issues.removeRange(_HomePageState._maxIssues, _issues.length);
        }
      });
      _appendLogLine('⚠ $s');
      // 失败/警告同时出现在当前界面，不再只藏进「日志」页。
      // 相同文案 2 秒内不重复弹，避免批量失败时刷屏。
      final now = DateTime.now();
      if (s != _lastSnack ||
          now.difference(_lastSnackAt).inMilliseconds > 2000) {
        _lastSnack = s;
        _lastSnackAt = now;
        // 延到帧后再弹：子页可能在 initState 里就 onWarn，此时 Scaffold 尚未挂载。
        final c = McColors.of(context);
        _showToast(
          s,
          icon: Icons.error_outline,
          color: c.card2,
          fg: c.red,
          duration: const Duration(seconds: 6),
        );
      }
    }
  }

  /// 成功类提示：绿色图标 + 边框，不写入「问题」列表（与 _warnMsg 区分语义）。
  void _noticeMsg(String s) {
    if (!mounted) return;
    _logMsg(s);
    final c = McColors.of(context);
    _showToast(
      s,
      icon: Icons.check_circle_outline,
      color: c.card2,
      fg: c.grass,
      duration: const Duration(seconds: 4),
    );
  }

  /// 一键链路协调器：下载中心把落盘的 Mod JAR 交回来后，
  /// 用当前实例的目录 / 版本，串起「汉化→导出资源包→装进实例」，
  /// 完成后跳回「游戏启动」页，让用户直接开玩。
  Future<void> _localizeAndInstall(String jarPath) async {
    final instanceDir = _resourceStore.minecraftDir;
    if (instanceDir.isEmpty || !Directory(instanceDir).existsSync()) {
      _warnMsg('还没有设置有效的 Minecraft 游戏目录，无法应用汉化包。请先在「游戏启动」里选择目录。');
      return;
    }
    final instance = _launcherKey.currentState?.currentInstance;
    final gameVersion = (instance?.mcVersion ?? '').isEmpty
        ? _cfg.workshopMcVersion
        : instance!.mcVersion;
    final modsDir = '$instanceDir${Platform.pathSeparator}mods';
    _noticeMsg('已开始一键汉化：${jarPath.split(Platform.pathSeparator).last}，请稍候…');
    try {
      final result = await runOneClickLocalize(
        cfg: _cfg,
        modsDir: modsDir,
        instanceDir: instanceDir,
        gameVersion: gameVersion,
        onStage: (stage) => _logMsg('一键汉化：${oneClickStageLabel(stage)}'),
      );
      if (!mounted) return;
      if (!result.ok) {
        _warnMsg('一键汉化未完成：${result.error}');
        return;
      }
      _goTab(9); // 回到游戏启动页
      _noticeMsg(
        '一键完成：汉化 ${result.modCount} 个 Mod（新译 ${result.appliedKeys} 条），'
        '中文资源包已装进游戏并可启动。',
      );
      for (final w in result.warnings) {
        _logMsg('⚠ $w');
      }
      _launcherKey.currentState?.refreshInstances();
    } catch (e) {
      _warnMsg('一键汉化失败：$e');
    }
  }

  void _toggleTheme() {
    final next = Theme.of(context).brightness == Brightness.dark
        ? 'light'
        : 'dark';
    _cfg.themeMode = next;
    _cfg.saveConfig();
    widget.onThemeChanged?.call();
    _logMsg('主题已切换为：${next == 'dark' ? '深色' : '浅色'}');
  }

  void _openDataDir() {
    try {
      Process.start('explorer', [_cfg.dataDir]);
    } catch (_) {}
  }

  void _minimize() => windowManager.minimize();

  Future<void> _toggleMaximize() async {
    // 以真实窗口状态为准；还原后 WindowListener 也会二次校正。
    await toggleWindowMaximize();
    final isMax = await windowManager.isMaximized();
    if (mounted && isMax != _isMax) _refreshUi(() => _isMax = isMax);
  }

  void _close() => windowManager.close();

  bool get _focusInTextField {
    final focus = FocusManager.instance.primaryFocus;
    return focus != null && focus.context?.widget is EditableText;
  }

  void _goShortcutTab(int index) {
    if (index < 0 || index >= kShortcutTabs.length) return;
    _goTab(kShortcutTabs[index]);
  }

  /// Esc：先收起输入焦点；若当前有正在运行的任务，再触发全局取消。
  /// 各任务页通过自己的取消回调走完异常路径并写回任务中心状态，这里只触发入口。
  void _onEscape() {
    FocusManager.instance.primaryFocus?.unfocus();
    if (TaskRegistry.instance.hasActive) {
      final n = TaskRegistry.instance.cancelAll();
      if (n > 0) _logMsg('已取消 $n 个正在运行的任务');
    }
  }
}
