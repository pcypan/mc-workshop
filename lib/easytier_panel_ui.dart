// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 _EasyTierPanelState 私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'easytier_panel.dart';

extension _EasyTierUiParts on _EasyTierPanelState {
  /// 软件内运行日志：替代原先 easytier-core 的独立黑色控制台。
  ///
  /// 提权进程无法把 stdout 直接管道回普通权限的 Dart 进程，所以 core 本身
  /// 继续写 --file-log-dir；这里只读取滚动日志尾部。收起时保留入口和最新
  /// 一行，展开后显示最近 80 行，不新增或复制任何组网状态。
  Widget _coreLogPanel(McColors c) {
    final lines = _controller.recentLogLines(maxLines: 80);
    final latest = lines.isEmpty ? '' : lines.last;
    return Container(
      key: const Key('easytier_embedded_log'),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(7),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: const Key('easytier_embedded_log_toggle'),
            borderRadius: BorderRadius.circular(7),
            onTap: () => setState(() => _logExpanded = !_logExpanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
              child: Row(
                children: [
                  Icon(Icons.terminal_rounded, size: 15, color: c.diamond),
                  const SizedBox(width: 7),
                  Text(
                    '联机组件日志',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: c.text,
                    ),
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      latest.isEmpty ? '控制台已收进软件，等待组件输出…' : latest,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 10.5, color: c.muted),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    _logExpanded ? '收起' : '展开',
                    style: TextStyle(fontSize: 10.5, color: c.diamond),
                  ),
                  Icon(
                    _logExpanded
                        ? Icons.expand_less_rounded
                        : Icons.expand_more_rounded,
                    size: 17,
                    color: c.muted,
                  ),
                ],
              ),
            ),
          ),
          if (_logExpanded)
            Container(
              constraints: const BoxConstraints(maxHeight: 190),
              margin: const EdgeInsets.fromLTRB(9, 0, 9, 9),
              padding: const EdgeInsets.all(9),
              decoration: BoxDecoration(
                color: c.page,
                borderRadius: BorderRadius.circular(5),
                border: Border.all(color: c.line2),
              ),
              child: lines.isEmpty
                  ? Text(
                      '暂无组件日志。创建或加入房间后，EasyTier 的网络、节点与网卡信息会显示在这里。',
                      style: TextStyle(fontSize: 10.5, color: c.muted),
                    )
                  : SingleChildScrollView(
                      child: SelectableText(
                        lines.join('\n'),
                        style: McColors.mono.copyWith(
                          fontSize: 10,
                          height: 1.45,
                          color: c.text2,
                        ),
                      ),
                    ),
            ),
        ],
      ),
    );
  }

  /// 使用流程卡：房主 / 房客两条线，各三步。
  ///
  /// 联机这件事的难点不在点按钮，而在「游戏里对局域网开放」和「多人列表刷新」
  /// 这两个游戏内动作——用户找不到就会以为联机坏了。所以流程必须写清游戏内
  /// 那一步，并且默认展开给第一次用的人看。
  Widget _usageFlow(McColors c) {
    return Container(
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          InkWell(
            key: const Key('mp_flow_toggle'),
            borderRadius: BorderRadius.circular(6),
            onTap: _toggleFlow,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 8),
              child: Row(
                children: [
                  Icon(Icons.route_outlined, size: 14, color: c.grass),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      '使用流程',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: c.text,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  Text(
                    _flowOpen ? '收起流程' : '展开流程',
                    style: TextStyle(fontSize: 10.5, color: c.muted),
                  ),
                  Icon(
                    _flowOpen ? Icons.expand_less : Icons.expand_more,
                    size: 16,
                    color: c.muted,
                  ),
                ],
              ),
            ),
          ),
          if (_flowOpen)
            Padding(
              padding: const EdgeInsets.fromLTRB(9, 0, 9, 9),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _flowRoleHeader(c, '我是房主（开世界的人）', true),
                  _flowStep(c, 1, '进游戏创建世界，按 Esc →「对局域网开放」，'
                      '记下游戏给的端口号（默认 25565）。', c.grass),
                  _flowStep(c, 2, '回到这里填这个端口，点「创建房间」——'
                      '房间码会自动复制到剪贴板。', c.grass),
                  _flowStep(c, 3, '把房间码发给好友（QQ / 微信直接粘贴即可）。'
                      '好友加入后，你继续在游戏里正常玩，好友会看到你的世界。', c.grass),
                  const SizedBox(height: 6),
                  const Divider(height: 1),
                  const SizedBox(height: 6),
                  _flowRoleHeader(c, '我是房客（加入的人）', false),
                  _flowStep(c, 1, '粘贴房主给的房间码，点「加入房间」。', c.diamond),
                  _flowStep(c, 2, '等「本机虚拟 IP」出现——首次会从安装包解压联机组件，'
                      '大约十几秒（这步不用下载）；联机本身需要联网。', c.diamond),
                  _flowStep(c, 3, '房主开好局域网后，点「加入房主世界」；'
                      '若多人列表没刷出来，返回主菜单再进一次。', c.diamond),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color: c.card,
                      borderRadius: BorderRadius.circular(5),
                      border: Border.all(color: c.line2),
                    ),
                    child: Text(
                      '开始前确认：① 双方的 MC 版本与 Mod 必须一致（房间码自带配置指纹，'
                      '不一致会红字提示）；② 两端的游戏昵称必须不同，都叫 Steve 会被踢'
                      '（报「此名称已被占用」），进游戏前先在设置里改成不同名字；'
                      '③ 联机时自动使用默认皮肤，离线皮肤和披风不会生效。',
                      style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.45),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _flowRoleHeader(McColors c, String text, bool host) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Icon(
            host ? Icons.wifi_tethering : Icons.login,
            size: 13,
            color: host ? c.grass : c.diamond,
          ),
          const SizedBox(width: 5),
          Text(
            text,
            style: TextStyle(
              fontSize: 11,
              color: c.text,
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  Widget _flowStep(McColors c, int n, String text, Color accent) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 15,
            height: 15,
            margin: const EdgeInsets.only(top: 1),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: accent.withValues(alpha: 0.16),
              shape: BoxShape.circle,
            ),
            child: Text(
              '$n',
              style: TextStyle(
                fontSize: 9.5,
                color: accent,
                fontWeight: FontWeight.w700,
                height: 1.1,
              ),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 11, color: c.text2, height: 1.45),
            ),
          ),
        ],
      ),
    );
  }

  /// 房间里的「下一步该做什么」。按角色和当前进度给一句明确指令，
  /// 用户不用回头翻流程——这是建房后最容易卡住的地方。
  String? _nextStepText() {
    if (_room == null) return null;
    if (_isHost) {
      if (roomMembers(_peers, selfIp: _node?.ipv4).isEmpty) {
        return '下一步：把房间码发给好友。好友加入后，你再去游戏里「对局域网开放」。';
      }
      return '成员已进房间：现在去游戏里「对局域网开放」，让好友点「加入房主世界」。';
    }
    if (_isScaffolding && _scaffoldingCenter == null) {
      return '正在等房主的联机中心上线，通常 10~30 秒，先别退房间。';
    }
    return '下一步：房主开好局域网后点「加入房主世界」；列表没刷出来就返回主菜单重进一次。';
  }

  Widget _nextStepBar(McColors c) {
    final text = _nextStepText();
    if (text == null) return const SizedBox.shrink();
    return Container(
      key: const Key('mp_next_step'),
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
      decoration: BoxDecoration(
        color: c.grass.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.grass.withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.arrow_forward, size: 13, color: c.grass),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              text,
              style: TextStyle(fontSize: 11, color: c.text2, height: 1.45),
            ),
          ),
        ],
      ),
    );
  }
}
