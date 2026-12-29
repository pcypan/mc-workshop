// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 _EasyTierPanelState 私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'easytier_panel.dart';

extension _EasyTierInstallOps on _EasyTierPanelState {
  /// 进页面时只探测、不清理：清理需要提权弹 UAC，不该在用户刚打开页面时
  /// 突然弹窗。把决定权交给提示条上的「清理」按钮。
  Future<void> _checkOrphanOnOpen() async {
    final pid = await _controller.findCorePid('127.0.0.1:15888');
    if (!mounted || pid == null) return;
    setState(() => _orphanPid = pid);
    widget.onLog('检测到上次遗留的联机进程（PID $pid），'
        '点联机页顶部的「清理」后再建房/入房');
  }

  Future<void> _cleanOrphan() async {
    final pid = _orphanPid;
    if (pid == null || _busy) return;
    setState(() => _busy = true);
    try {
      await _controller.killOrphanCore('127.0.0.1:15888');
      if (!mounted) return;
      setState(() => _orphanPid = null);
      _flushCleanupNotice();
      widget.onLog('遗留联机进程已清理（PID $pid），现在可以正常建房/入房');
    } catch (e) {
      widget.onWarn('清理遗留联机进程失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _refreshInstall({bool promptIfMissing = false}) async {
    final state = _repo.inspect();
    if (!mounted) return;
    setState(() => _install = state);
    if (promptIfMissing && !state.ready) _scheduleInstallPrompt();
  }

  /// 组件缺失时主动弹安装引导。
  ///
  /// 必须等一帧：initState 阶段拿不到可用的 [showDialog] 宿主（此时面板
  /// 还没挂到 Overlay 上），直接调会在调试模式下抛 context 相关断言。
  void _scheduleInstallPrompt() {
    if (_installPromptScheduled) return;
    _installPromptScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // 一帧之内可能已被自动安装（例如内置组件复制很快）或被别处刷新，
      // 再次确认，避免对已就绪的组件弹窗。
      if (_install?.ready ?? false) return;
      _showInstallPrompt();
    });
  }

  Future<void> _showInstallPrompt() async {
    final c = McColors.of(context);
    final bundled = _repo.hasBundled;
    final detail = _install?.detail.trim() ?? '';
    final accepted = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: c.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        titlePadding: const EdgeInsets.fromLTRB(18, 16, 18, 0),
        contentPadding: const EdgeInsets.fromLTRB(18, 10, 18, 0),
        actionsPadding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
        title: Row(
          children: [
            Icon(Icons.extension_outlined, size: 18, color: c.grass),
            const SizedBox(width: 8),
            Text(
              '安装联机组件',
              style: TextStyle(
                fontSize: 14.5,
                fontWeight: FontWeight.w600,
                color: c.text,
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 380,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '联机功能依赖 EasyTier 组网组件（组网核心、控制端、虚拟网卡驱动），'
                '当前未检测到可用的组件。',
                style: TextStyle(fontSize: 12.5, color: c.text2, height: 1.55),
              ),
              const SizedBox(height: 8),
              Text(
                bundled
                    ? '组件已随安装包提供，约 34 MB，安装不需要联网。'
                    : '需要联网下载，约 34 MB。',
                style: TextStyle(fontSize: 12.5, color: c.text2, height: 1.55),
              ),
              if (detail.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  '检测结果：$detail',
                  style: TextStyle(fontSize: 11, color: c.muted, height: 1.5),
                ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            style: TextButton.styleFrom(foregroundColor: c.text2),
            child: const Text('稍后'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            style: TextButton.styleFrom(
              backgroundColor: c.grass,
              foregroundColor: c.onGrass,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(6),
              ),
            ),
            child: const Text('立即安装'),
          ),
        ],
      ),
    );
    if (!mounted || accepted != true) return;
    await _installNow();
  }

  /// 安装组件并给出明确的首尾反馈。中途进度沿用页面内的进度卡。
  Future<void> _installNow() async {
    widget.onLog('正在安装 EasyTier 联机组件…');
    final ok = await _ensureBinary();
    if (!mounted) return;
    widget.onLog(
      ok ? '联机组件已就绪，现在可以创建或加入房间了' : '联机组件安装未完成，可稍后重试',
    );
  }

  Future<bool> _ensureBinary() async {
    if (_repo.inspect().ready) return true;
    if (!mounted) return false;
    final bundled = _repo.hasBundled;
    setState(() {
      _installingBundled = bundled;
      _downloading = !bundled;
      _downloadRatio = bundled ? null : 0;
    });
    try {
      await _repo.ensureInstalled(
        onProgress: (p) {
          if (!mounted) return;
          final ratio = p.total > 0 ? p.done / p.total : null;
          setState(() => _downloadRatio = ratio);
        },
      );
      if (mounted) {
        widget.onLog(bundled
            ? 'EasyTier 内置组件已就绪（$kEasyTierVersion）'
            : 'EasyTier 已下载并就绪（$kEasyTierVersion）');
      }
      await _refreshInstall();
      return true;
    } on EasyTierCancelled {
      return false;
    } catch (e) {
      widget.onWarn('EasyTier 安装失败：$e');
      return false;
    } finally {
      if (mounted) {
        setState(() {
          _downloading = false;
          _installingBundled = false;
        });
      }
    }
  }

  /// 显示 core 启动时顺手清掉的遗留进程（升级 / 崩溃重启场景）。
  /// start() 内部清理，UI 这里读一次并清空，避免同一条日志反复出现。
  void _flushCleanupNotice() {
    final notice = _controller.lastCleanupNotice;
    if (notice == null) return;
    _controller.lastCleanupNotice = null;
    // start() 已清掉孤儿 core：顶部探测提示随之作废，别让同一件事提示两次。
    if (_orphanPid != null && mounted) setState(() => _orphanPid = null);
    widget.onLog(notice);
  }

  /// 遗留 core 提示条。只在未建房、且探测到 PID 时出现。
  Widget _orphanNotice(McColors c) {
    final pid = _orphanPid;
    if (pid == null) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Container(
        padding: const EdgeInsets.fromLTRB(9, 7, 7, 7),
        decoration: BoxDecoration(
          color: c.card2,
          borderRadius: BorderRadius.circular(6),
          border: Border.all(color: c.red.withValues(alpha: 0.5)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.warning_amber_outlined, size: 14, color: c.red),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                '检测到上次遗留的联机进程（PID $pid）：它占着联机端口，'
                '新建的房间会「假启动」，房客拿新码也进不来。建议先清理。',
                style: TextStyle(fontSize: 11, color: c.red, height: 1.45),
              ),
            ),
            const SizedBox(width: 8),
            smallBtn(
              context,
              label: '清理',
              icon: Icons.delete_outline,
              primary: true,
              onTap: _busy ? null : _cleanOrphan,
            ),
          ],
        ),
      ),
    );
  }
}
