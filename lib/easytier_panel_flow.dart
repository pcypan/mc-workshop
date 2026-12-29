// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 _EasyTierPanelState 私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'easytier_panel.dart';

extension _EasyTierFlowOps on _EasyTierPanelState {
  /// 房主端口探测不通时的确认框，返回 true 表示用户选择「仍然加入」。
  ///
  /// 默认（取消 / 点遮罩关闭）不启动：让用户先去催房主开局域网，比让他在
  /// 多人列表里对着一个连不上的条目反复点入要清楚得多。
  Future<bool> _confirmHostNotOpen(String address) async {
    final c = McColors.of(context);
    final go = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: c.card,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        titlePadding: const EdgeInsets.fromLTRB(18, 16, 18, 0),
        contentPadding: const EdgeInsets.fromLTRB(18, 10, 18, 0),
        actionsPadding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
        title: Row(
          children: [
            Icon(Icons.wifi_tethering_off, size: 18, color: c.gold),
            const SizedBox(width: 8),
            Text(
              '房主还没有开放世界',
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
                '连不上 $address。',
                style: TextStyle(fontSize: 12.5, color: c.text2, height: 1.55),
              ),
              const SizedBox(height: 8),
              Text(
                '最常见的原因是房主还没在游戏里点「对局域网开放」，'
                '其次是房主的端口与房间码里的 $address 不一致（「对局域网开放」'
                '每次的端口都是随机的），或双方的虚拟网络还没连通。',
                style: TextStyle(fontSize: 12.5, color: c.text2, height: 1.55),
              ),
              const SizedBox(height: 8),
              Text(
                '建议让房主开放好，再回来点「加入房主世界」。',
                style: TextStyle(fontSize: 12.5, color: c.grass, height: 1.55),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('等房主开放'),
          ),
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('仍然加入'),
          ),
        ],
      ),
    );
    return go ?? false;
  }

  /// 联机会话结果条：启动失败、崩溃原因、房主端口未开放等跨页消息。
  Widget _sessionNotice(McColors c) {
    final notice = LanSessionNotice.instance;
    return AnimatedBuilder(
      animation: notice,
      builder: (context, _) {
        final msg = notice.message;
        if (msg == null) return const SizedBox.shrink();
        final tone = notice.isError ? c.red : c.gold;
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Container(
            padding: const EdgeInsets.fromLTRB(9, 7, 5, 7),
            decoration: BoxDecoration(
              color: c.card2,
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: tone.withValues(alpha: 0.5)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(
                  notice.isError
                      ? Icons.error_outline
                      : Icons.info_outline,
                  size: 14,
                  color: tone,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    msg,
                    style: TextStyle(fontSize: 11, color: tone, height: 1.45),
                  ),
                ),
                InkWell(
                  onTap: notice.clear,
                  borderRadius: BorderRadius.circular(4),
                  child: Padding(
                    padding: const EdgeInsets.all(3),
                    child: Icon(Icons.close, size: 13, color: c.muted),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// 记下「流程已看过」。失败不影响功能，纯 UI 偏好。
  Future<void> _markFlowSeen() async {
    try {
      final f = File(_flowFlagPath);
      if (!f.existsSync()) await f.writeAsString('1');
    } catch (_) {}
  }

  Future<void> _toggleFlow() async {
    final next = !_flowOpen;
    setState(() => _flowOpen = next);
    if (!next) await _markFlowSeen();
  }

  /// 房间建好后自动收起流程卡：此时用户需要的是房间码和下一步，
  /// 而不是再看一遍「怎么建房」。
  void _collapseFlowAfterAction() {
    if (!_flowOpen) return;
    setState(() => _flowOpen = false);
    unawaited(_markFlowSeen());
  }

  Future<void> _copy(String text, String what) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) widget.onLog('已复制$what到剪贴板');
  }
}
