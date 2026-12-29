// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 _EasyTierPanelState 私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'easytier_panel.dart';

extension _EasyTierSettingsUi on _EasyTierPanelState {
  /// LAN 地址方案选择：自动 / EasyTier 映射 / 内置代理 / 仅真实 LAN。
  /// 只在未建房时显示——core 已启动后改模式不影响已建立的转发规则。
  Widget _addressModeSection(McColors c) {
    const modes = <String, String>{
      'auto': '自动',
      'easytier': 'ET 映射',
      'proxy': '内置代理',
      'lan': '仅 LAN',
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.alt_route, size: 14, color: c.muted),
              const SizedBox(width: 6),
              Text('地址方案', style: TextStyle(fontSize: 11.5, color: c.text2)),
            ],
          ),
          const SizedBox(height: 5),
          Wrap(
            spacing: 5,
            runSpacing: 4,
            children: [
              for (final entry in modes.entries)
                smallBtn(
                  context,
                  label: entry.value,
                  primary: _lanAddressMode == entry.key,
                  onTap: _busy || _preparing
                      ? null
                      : () {
                          setState(() => _lanAddressMode = entry.key);
                          widget.onLanAddressModeChanged?.call(entry.key);
                        },
                ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            '自动：真实广播 → EasyTier 映射 → 内置代理，逐级兜底',
            style: TextStyle(fontSize: 10, color: c.muted),
          ),
        ],
      ),
    );
  }

  /// 广播中继由 `instance/windows_udp_broadcast.rs` 用 WinDivert 抓包实现
  /// （不是 Npcap 的 Packet.dll —— 那只是 libpcap 兼容层，EasyTier 用的是
  /// 纯 Rust 的 pnet_packet 解析）。组件包为降低杀软误判已不带 WinDivert，
  /// 因此默认不可开；用户自己把驱动放回组件目录仍可用。
  bool get _broadcastRelayUsable => File(
        '${_repo.versionDir}${Platform.pathSeparator}WinDivert64.sys',
      ).existsSync();

  /// UDP 广播中继开关：让 EasyTier 转发 LAN 发现广播，作为跨机发现房主世界
  /// 的第二条路径。默认关闭（工坊已内置伪造广播兜底），高级用户可按需开启。
  Widget _broadcastRelaySection(McColors c) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.line2),
      ),
      child: Row(
        children: [
          Icon(Icons.broadcast_on_personal, size: 14, color: c.muted),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              'EasyTier 广播中继${_broadcastRelay ? '（已开启）' : ''}',
              style: TextStyle(fontSize: 11.5, color: c.text2),
            ),
          ),
          smallBtn(
            context,
            label: _broadcastRelay ? '关闭' : '开启',
            onTap: _busy || _preparing
                ? null
                : () {
                    // 中继在 Windows 上由 windows_udp_broadcast.rs 调 WinDivert
                    // 抓包实现。组件包为降低杀软误判已不带这个内核驱动，缺它
                    // 时 core 会在 relay 初始化阶段失败。与其让用户开了之后
                    // 联机整体起不来，不如在这里挡住并说明默认路径已经够用。
                    if (!_broadcastRelay && !_broadcastRelayUsable) {
                      widget.onWarn(
                        'EasyTier 广播中继需要 WinDivert 内核驱动，为降低杀软误判'
                        '已从安装包移除；默认的「伪造 LAN 广播」已能跨机发现房主世界，'
                        '无需开启这一项。',
                      );
                      return;
                    }
                    setState(() => _broadcastRelay = !_broadcastRelay);
                  },
          ),
        ],
      ),
    );
  }

  /// 中继贡献配置区：默认折叠，避免干扰普通用户；开启后随房间码带给好友。
  Widget _relaySection(McColors c) {
    return Container(
      padding: const EdgeInsets.all(9),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(Icons.hub_outlined, size: 14, color: c.muted),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  '共享中继节点${_relayEnabled ? '（已开启）' : ''}',
                  style: TextStyle(fontSize: 11.5, color: c.text2),
                ),
              ),
              smallBtn(
                context,
                label: _relayEnabled ? '关闭' : '开启',
                onTap: _busy || _preparing
                    ? null
                    : () {
                        setState(() => _relayEnabled = !_relayEnabled);
                      },
              ),
              if (_relayEnabled) ...[
                const SizedBox(width: 8),
                smallBtn(
                  context,
                  label: _relayExpanded ? '收起' : '设置',
                  onTap: () => setState(() => _relayExpanded = !_relayExpanded),
                ),
              ],
            ],
          ),
          if (_relayEnabled && _relayExpanded) ...[
            const SizedBox(height: 6),
            Text(
              '本机在房间内额外开放监听端口，打洞失败时可帮好友中转；'
              '有公网 IP 时填对外端点，好友会优先直连。',
              style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.4),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                SizedBox(
                  width: 92,
                  child: TextField(
                    controller: _relayPortCtl,
                    decoration: const InputDecoration(
                      hintText: '监听端口',
                      isDense: true,
                    ),
                    keyboardType: TextInputType.number,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _relayEndpointCtl,
                    decoration: const InputDecoration(
                      hintText: '对外端点（可选）tcp://IP:端口',
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }

  Widget _downloadProgress(McColors c) {
    final ratio = _downloadRatio;
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(9),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.line2),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            _installingBundled
                ? '正在安装内置联机组件…'
                : (ratio == null
                    ? '正在下载 EasyTier…'
                    : '下载中 ${(ratio * 100).toStringAsFixed(0)}%'),
            style: TextStyle(fontSize: 11, color: c.text2),
          ),
          const SizedBox(height: 6),
          LinearProgressIndicator(
            value: ratio,
            minHeight: 4,
            color: c.grass,
            backgroundColor: c.line2,
          ),
        ],
      ),
    );
  }
}
