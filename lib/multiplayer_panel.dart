/// 「联机」子页：服务器列表一键加入 / 局域网助手 / 内网穿透引导。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'core/app_config.dart' show kAppVersionShort;
import 'core/web_launcher.dart';
import 'easytier_panel.dart';
import 'launcher/instance.dart';
import 'launcher/launch_plan.dart' show kLauncherDisplayName;
import 'launcher/multiplayer.dart';
import 'launcher_panels.dart' show smallBtn;
import 'ui/theme.dart';
import 'ui/widgets.dart';

class MultiplayerPanel extends StatefulWidget {
  const MultiplayerPanel({
    super.key,
    required this.c,
    required this.store,
    required this.instance,
    required this.modsDir,
    required this.gameVersion,
    required this.offlineNickname,
    this.dataDir = '',
    this.hasInstance = true,
    required this.onJoin,
    this.onJoinLan,
    required this.onLog,
    required this.onWarn,
    this.lanAddressMode = 'auto',
    this.onLanAddressModeChanged,
  });

  final McColors c;
  final MpServerStore store;
  final InstanceInfo? instance;
  final String modsDir;
  final String gameVersion;
  /// 当前离线账号昵称（用于加入前预检提示）。
  final String offlineNickname;
  /// 应用数据目录，EasyTier 组件下载到这里。
  final String dataDir;
  /// 是否已选好可启动实例。
  final bool hasInstance;
  /// 一键加入：把地址交给启动流程，由它启动游戏。
  final void Function(String address) onJoin;
  /// LAN 发现模式加入（启动到主菜单点 LAN 世界），仅 EasyTier 联机页用。
  /// [forwardPort] 非空表示已由 EasyTier port-forward 提供本机转发层。
  final void Function(String address, {int? forwardPort})? onJoinLan;
  final void Function(String) onLog;
  final void Function(String) onWarn;

  /// LAN 地址方案（auto / easytier / proxy / lan）与变更回调。
  final String lanAddressMode;
  final ValueChanged<String>? onLanAddressModeChanged;

  @override
  State<MultiplayerPanel> createState() => _MultiplayerPanelState();
}

class _MultiplayerPanelState extends State<MultiplayerPanel> {
  final TextEditingController _nameCtl = TextEditingController();
  final TextEditingController _addrCtl = TextEditingController();
  final TextEditingController _compareCtl = TextEditingController();
  List<(String, String)> _ips = const [];
  MpFingerprint? _fp;
  bool? _compareResult;
  ModListDiff? _diff;

  /// 联机入口：0 直连服务器，1 同一局域网，2 异地房间（EasyTier）。
  int _mode = 0;

  @override
  void initState() {
    super.initState();
    _refreshLan();
  }

  @override
  void dispose() {
    _nameCtl.dispose();
    _addrCtl.dispose();
    _compareCtl.dispose();
    super.dispose();
  }

  Future<void> _refreshLan() async {
    final ips = await lanAddresses();
    final fp = buildFingerprint(
      widget.instance,
      widget.modsDir,
      launcherName: kLauncherDisplayName,
      launcherVersion: kAppVersionShort,
    );
    if (!mounted) return;
    setState(() {
      _ips = ips;
      _fp = fp;
    });
  }

  Future<void> _copy(String text, String what) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) widget.onLog('已复制$what到剪贴板');
  }

  static void _openUrl(String url) => openWebUrl(url);

  void _addServer() {
    final addr = MpServerStore.normalizeAddress(_addrCtl.text);
    final err = MpServerStore.validateAddress(addr);
    if (err != null) {
      widget.onWarn('服务器地址无效：$err');
      return;
    }
    final name = _nameCtl.text.trim().isEmpty ? addr : _nameCtl.text.trim();
    widget.store.add(
      MpServer(
        name: name,
        address: addr,
        gameVersion: widget.gameVersion,
      ),
    );
    _nameCtl.clear();
    _addrCtl.clear();
    setState(() {});
    widget.onLog('已保存服务器：$name ($addr)');
  }

  void _join(MpServer s, int index) {
    // 预检：把可能导致"启动后黑屏/进不去"的原因提前用中文告诉用户。
    // 注意这些是提醒（除地址错误与无实例外不阻断），用户仍可选择继续尝试。
    final reason = preflightJoin(
      address: s.address,
      gameVersion: widget.gameVersion,
      hasInstance: widget.hasInstance,
      offlineNickname: widget.offlineNickname,
      serverVersion: s.gameVersion,
    );
    if (reason != null) {
      // 硬性阻断：地址非法 / 无实例；其余为提醒但从 onWarn 走同样可见。
      if (!widget.hasInstance ||
          MpServerStore.validateAddress(
                MpServerStore.normalizeAddress(s.address),
              ) !=
              null) {
        widget.onWarn(reason);
        return;
      }
      widget.onWarn('联机提醒：$reason（仍会尝试加入）');
    }
    widget.store.touch(index);
    setState(() {});
    widget.onLog('加入服务器 ${s.name}（${s.address}）…');
    widget.onJoin(s.address);
  }

  IconData _toolIcon(IconHint h) => switch (h) {
        IconHint.shield => Icons.shield_outlined,
        IconHint.router => Icons.router_outlined,
        IconHint.cloud => Icons.cloud_outlined,
        IconHint.link => Icons.link,
      };

  @override
  Widget build(BuildContext context) {
    final c = widget.c;
    return ListView(
      padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
      children: [
        _modeCards(c),
        const SizedBox(height: 12),
        Offstage(
          offstage: _mode != 0,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _serverPanel(c),
              const SizedBox(height: 12),
              _currentInstanceCard(c),
            ],
          ),
        ),
        Offstage(
          offstage: _mode != 1,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _lanPanel(c),
              const SizedBox(height: 12),
              _tunnelPanel(c),
            ],
          ),
        ),
        Offstage(
          offstage: _mode != 2,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.dataDir.isNotEmpty)
                EasyTierPanel(
                  c: c,
                  dataDir: widget.dataDir,
                  fingerprint: _fp,
                  onJoin: widget.onJoin,
                  onJoinLan: widget.onJoinLan,
                  onLog: widget.onLog,
                  onWarn: widget.onWarn,
                  lanAddressMode: widget.lanAddressMode,
                  onLanAddressModeChanged: widget.onLanAddressModeChanged,
                  modsDir: widget.modsDir,
                )
              else
                McPanel(
                  title: '异地房间',
                  note: 'EasyTier 虚拟局域网',
                  icon: Icons.hub_outlined,
                  child: Text(
                    '当前未配置应用数据目录，无法启动 EasyTier 房间组件。',
                    style: TextStyle(fontSize: 12, color: c.text2),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  /// 顶部三入口卡片：直连服务器 / 同一局域网 / 异地房间（对应效果图 05–07）。
  Widget _modeCards(McColors c) {
    const entries = <(String, String, IconData)>[
      ('直连服务器', '保存地址并直接进服', Icons.dns_outlined),
      ('同一局域网', 'IP、配置指纹与模组清单', Icons.wifi_tethering_outlined),
      ('异地房间', 'EasyTier 虚拟局域网', Icons.hub_outlined),
    ];
    Widget card(int i) {
      final selected = _mode == i;
      final (title, subtitle, icon) = entries[i];
      return Material(
        color: selected ? c.grassSoft : c.card,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => setState(() => _mode = i),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: selected ? c.grass : c.line,
                width: selected ? 1.4 : 1,
              ),
            ),
            child: Row(
              children: [
                Container(
                  width: 30,
                  height: 30,
                  decoration: BoxDecoration(
                    color: selected
                        ? c.grass.withValues(alpha: 0.14)
                        : c.card2,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Icon(icon, size: 17, color: c.grass),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w700,
                          color: c.text,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        subtitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(fontSize: 10.5, color: c.muted),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 760) {
          return Column(
            children: [
              for (var i = 0; i < entries.length; i++) ...[
                if (i > 0) const SizedBox(height: 8),
                card(i),
              ],
            ],
          );
        }
        return Row(
          children: [
            for (var i = 0; i < entries.length; i++) ...[
              if (i > 0) const SizedBox(width: 10),
              Expanded(child: card(i)),
            ],
          ],
        );
      },
    );
  }

  /// 当前实例信息卡：把启动时会带入的实例与账户列清楚（对应效果图 05 下半区）。
  Widget _currentInstanceCard(McColors c) {
    final inst = widget.instance;
    final loader = inst?.loader ?? '';
    final mods = inst?.modsEnabled ?? 0;
    final versionLine = [
      if (widget.gameVersion.isNotEmpty) widget.gameVersion,
      if (loader.isNotEmpty) loader,
      if (mods > 0) '$mods Mod',
    ].join(' · ');
    Widget row(String label, String value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 9),
      child: Row(
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w600,
              color: c.text,
            ),
          ),
          const SizedBox(width: 16),
          Expanded(
            child: Text(
              value,
              textAlign: TextAlign.right,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, color: c.muted),
            ),
          ),
        ],
      ),
    );
    return McPanel(
      title: '当前实例',
      note: '启动游戏时会带上当前选择的实例与账户',
      icon: Icons.layers_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _noticeBar(c),
          const SizedBox(height: 8),
          row('实例', inst?.id ?? (widget.hasInstance ? '已选择实例' : '未选择实例')),
          Divider(height: 1, color: c.line),
          row('版本', versionLine.isEmpty ? '未检测到实例版本' : versionLine),
          Divider(height: 1, color: c.line),
          row(
            '账户',
            widget.offlineNickname.isEmpty
                ? '未设置离线昵称'
                : '${widget.offlineNickname} · 离线',
          ),
          if ((inst?.javaMajor ?? 0) > 0) ...[
            Divider(height: 1, color: c.line),
            row('Java', '需要 Java ${inst!.javaMajor}'),
          ],
        ],
      ),
    );
  }

  /// 顶部提示：离线账号的能力边界，避免用户带着错误预期进服后黑屏。
  Widget _noticeBar(McColors c) {
    return Container(
      padding: const EdgeInsets.fromLTRB(11, 10, 11, 10),
      decoration: BoxDecoration(
        color: c.grass.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: c.grass.withValues(alpha: 0.22)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, size: 17, color: c.grass),
          const SizedBox(width: 9),
          Expanded(
            child: Text(
              '本工具使用离线账号登录，只能加入「允许离线/正版验证关闭」的服务器；'
              '需要微软正版账号验证的服务器（如多数大型商业服）无法进入，'
              '这属于账号体系限制，不是联机功能故障。局域网与内网穿透联机不受此限制。',
              style: TextStyle(fontSize: 11.5, color: c.text2, height: 1.35),
            ),
          ),
        ],
      ),
    );
  }

  Widget _serverPanel(McColors c) {
    return McPanel(
      title: '服务器列表',
      note: '${widget.store.servers.length} 个 · 一键加入',
      icon: Icons.dns_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '保存常用服务器地址，点「加入」会用 quickPlay 参数直接进服'
            '（ Minecraft 1.20.2+；旧版回退到 --server 参数）。'
            '首次加入需要先在设置里选好离线游戏昵称。',
            style: TextStyle(fontSize: 11.5, color: c.muted),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              SizedBox(
                width: 150,
                child: TextField(
                  controller: _nameCtl,
                  decoration: const InputDecoration(
                    hintText: '备注名（可选）',
                    isDense: true,
                  ),
                  onSubmitted: (_) => _addServer(),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: TextField(
                  controller: _addrCtl,
                  decoration: const InputDecoration(
                    hintText: '地址，如 mc.example.com:25565',
                    isDense: true,
                  ),
                  onSubmitted: (_) => _addServer(),
                ),
              ),
              const SizedBox(width: 8),
              smallBtn(
                context,
                label: '添加',
                icon: Icons.add,
                primary: true,
                onTap: _addServer,
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (widget.store.servers.isEmpty)
            Container(
              padding: const EdgeInsets.symmetric(vertical: 18),
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: c.card2,
                borderRadius: BorderRadius.circular(6),
              ),
              child: Text(
                '还没有服务器，先在上面添加一个',
                style: TextStyle(fontSize: 11.5, color: c.muted),
              ),
            )
          else
            Column(
              children: [
                for (var i = 0; i < widget.store.servers.length; i++)
                  _serverRow(c, widget.store.servers[i], i),
              ],
            ),
        ],
      ),
    );
  }

  Widget _serverRow(McColors c, MpServer s, int index) {
    final used = s.lastUsedMs > 0
        ? DateTime.fromMillisecondsSinceEpoch(s.lastUsedMs)
            .toLocal()
            .toString()
            .substring(0, 16)
        : '从未';
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
      decoration: BoxDecoration(
        color: c.card,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: c.line),
      ),
      child: Row(
        children: [
          Container(
            width: 34,
            height: 34,
            decoration: BoxDecoration(
              color: c.grassSoft,
              borderRadius: BorderRadius.circular(9),
            ),
            child: Icon(Icons.dns_outlined, size: 18, color: c.grass),
          ),
          const SizedBox(width: 11),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        s.name,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                          color: c.text,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 8),
                    McPill('直连', tone: McTone.ok),
                  ],
                ),
                const SizedBox(height: 3),
                Text(
                  '${s.address}  ·  上次 $used',
                  style: TextStyle(fontSize: 10.5, color: c.muted),
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          smallBtn(
            context,
            label: '复制',
            onTap: () => _copy(s.address, '服务器地址'),
          ),
          const SizedBox(width: 6),
          smallBtn(
            context,
            label: '加入',
            primary: true,
            onTap: () => _join(s, index),
          ),
          const SizedBox(width: 4),
          InkWell(
            borderRadius: BorderRadius.circular(5),
            onTap: () {
              widget.store.removeAt(index);
              setState(() {});
            },
            child: Padding(
              padding: const EdgeInsets.all(6),
              child: Icon(Icons.close, size: 14, color: c.muted),
            ),
          ),
        ],
      ),
    );
  }

  Widget _lanPanel(McColors c) {
    final fp = _fp;
    return McPanel(
      title: '局域网联机助手',
      note: 'Open to LAN',
      icon: Icons.wifi_tethering_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('① 房主进游戏后：单人游戏 → Esc → 对局域网开放 → 创建局域网世界。',
              style: TextStyle(fontSize: 11.5, color: c.text2)),
          const SizedBox(height: 4),
          Text('② 好友在多人游戏列表里找到房主的世界即可加入（同一网络下）。',
              style: TextStyle(fontSize: 11.5, color: c.text2)),
          const SizedBox(height: 4),
          Text('③ 不在同一网络？用下方内网穿透工具，或双方装同一个虚拟局域网。',
              style: TextStyle(fontSize: 11.5, color: c.text2)),
          const SizedBox(height: 12),
          Row(
            children: [
              Text('本机局域网 IP', style: TextStyle(fontSize: 11.5, color: c.muted)),
              const Spacer(),
              smallBtn(
                context,
                label: '刷新',
                icon: Icons.refresh,
                onTap: _refreshLan,
              ),
            ],
          ),
          const SizedBox(height: 6),
          if (_ips.isEmpty)
            Text('未检测到局域网 IP（可能只连了 VPN 或没有网络）',
                style: TextStyle(fontSize: 11, color: c.gold))
          else
            Wrap(
              spacing: 6,
              runSpacing: 6,
              children: [
                for (final (iface, ip) in _ips)
                  InkWell(
                    borderRadius: BorderRadius.circular(5),
                    onTap: () => _copy(ip, 'IP $ip'),
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 9,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: c.card2,
                        border: Border.all(color: c.line2),
                        borderRadius: BorderRadius.circular(5),
                      ),
                      child: Text(
                        '$ip  ($iface)',
                        style: TextStyle(fontSize: 11, color: c.diamond),
                      ),
                    ),
                  ),
              ],
            ),
          const SizedBox(height: 14),
          Text(
            '联机配置指纹 —— 发给好友对比，一致才不会进不去',
            style: TextStyle(fontSize: 11.5, color: c.muted),
          ),
          const SizedBox(height: 6),
          if (fp == null)
            Text('选择实例后显示', style: TextStyle(fontSize: 11, color: c.muted))
          else
            Container(
              padding: const EdgeInsets.all(10),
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
                      McPill('MC ${fp.mcVersion}', tone: McTone.ok),
                      const SizedBox(width: 6),
                      McPill(fp.loader, tone: McTone.run),
                      const SizedBox(width: 6),
                      McPill('${fp.modCount} 模组'),
                    ],
                  ),
                  const SizedBox(height: 8),
                  SelectableText(
                    fp.hash,
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                      color: c.grass,
                      letterSpacing: 1.5,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '${fp.launcherName}${fp.launcherVersion.isEmpty ? '' : ' v${fp.launcherVersion}'}'
                    ' · 指纹只按模组文件名计算，汉化不改变文件名的包仍判为一致',
                    style: TextStyle(fontSize: 10.5, color: c.muted),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      smallBtn(
                        context,
                        label: '复制指纹',
                        icon: Icons.copy,
                        onTap: () => _copy(fp.shareText, '联机配置'),
                      ),
                      const SizedBox(width: 8),
                      smallBtn(
                        context,
                        label: '复制模组清单',
                        icon: Icons.list_alt,
                        onTap: () => _copy(
                          buildModListText(fp),
                          '模组清单（${fp.modCount} 项）',
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _compareCtl,
                    minLines: 1,
                    maxLines: 4,
                    decoration: const InputDecoration(
                      hintText: '粘贴好友的指纹，或整份模组清单（含 .jar 行）来比对',
                      isDense: true,
                    ),
                    onChanged: (v) {
                      final t = v.trim();
                      setState(() {
                        _compareResult = null;
                        _diff = null;
                        if (t.isEmpty) return;
                        // 含 jar 行 = 清单对比（能列出具体差哪几个）；
                        // 否则按指纹比（只能回答一致/不一致）。
                        if (t.toLowerCase().contains('.jar')) {
                          _diff = diffModLists(buildModListText(fp), t);
                        } else {
                          _compareResult = fingerprintMatches(fp.hash, t);
                        }
                      });
                    },
                  ),
                  if (_compareResult != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      _compareResult!
                          ? '✓ 配置一致，可以联机'
                          : '✗ 配置不同，模组/版本需先对齐',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: _compareResult! ? c.grass : c.red,
                      ),
                    ),
                  ],
                  if (_diff != null) ...[
                    const SizedBox(height: 8),
                    _diffView(c, _diff!),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
  }

  /// 渲染模组清单差异：只说差的，不把几十个共同项铺满屏幕。
  Widget _diffView(McColors c, ModListDiff d) {
    if (d.same) {
      return Text(
        '✓ 模组清单完全一致（共同 ${d.common} 个），可以联机',
        style: TextStyle(fontSize: 11.5, color: c.grass),
      );
    }
    Widget group(String title, List<String> names, Color color) {
      if (names.isEmpty) return const SizedBox.shrink();
      return Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: TextStyle(fontSize: 11, color: color)),
            for (final n in names.take(8))
              Text(
                '· $n',
                style: TextStyle(fontSize: 10.5, color: c.text2),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            if (names.length > 8)
              Text(
                '· …另有 ${names.length - 8} 个',
                style: TextStyle(fontSize: 10.5, color: c.muted),
              ),
          ],
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(9),
      decoration: BoxDecoration(
        color: c.card2,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: c.red.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '✗ 模组清单不同（共同 ${d.common} 个）',
            style: TextStyle(fontSize: 11.5, color: c.red),
          ),
          group('你多出的模组（对方要补）', d.onlyLocal, c.gold),
          group('对方多出的模组（你要补）', d.onlyRemote, c.diamond),
          const SizedBox(height: 6),
          Text(
            '文件名不同通常就是版本不同，装上同一个版本即可。'
            '汉化只改 jar 内部文本、不改文件名，不影响联机。',
            style: TextStyle(fontSize: 10.5, color: c.muted, height: 1.4),
          ),
        ],
      ),
    );
  }

  Widget _tunnelPanel(McColors c) {
    return McPanel(
      title: '内网穿透工具',
      note: '异地联机',
      icon: Icons.hub_outlined,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            '不在同一局域网时，用这些工具把双方放进同一个网络，或把本机端口映射到公网。'
            '本工具只做引导，账号请到各官网注册。',
            style: TextStyle(fontSize: 11.5, color: c.muted),
          ),
          const SizedBox(height: 10),
          for (final t in kTunnelTools)
            Container(
              margin: const EdgeInsets.only(bottom: 7),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: c.card2,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: c.line2),
              ),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(_toolIcon(t.icon), size: 17, color: c.grass),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          t.name,
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: c.text,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          t.desc,
                          style: TextStyle(fontSize: 11, color: c.muted),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  smallBtn(
                    context,
                    label: '官网',
                    icon: Icons.open_in_new,
                    onTap: () => _openUrl(t.url),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
