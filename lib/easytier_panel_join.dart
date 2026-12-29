// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 _EasyTierPanelState 私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'easytier_panel.dart';

extension _EasyTierJoinOps on _EasyTierPanelState {
  void _startPolling() {    _poll?.cancel();
    // easytier-core 首次启动要初始化虚拟网卡与 STUN，实测 6 秒以上才有 RPC。
    // 首次延迟 6 秒再查，避免开局连续超时刷警告；之后每 3 秒刷新。
    _poll = Timer(const Duration(seconds: 6), () {
      _pollStatus();
      _poll?.cancel();
      _poll = Timer.periodic(const Duration(seconds: 3), (_) => _pollStatus());
    });
  }

  Future<void> _pollStatus() async {
    final node = await _controller.nodeInfo();
    final peers = await _controller.peers();
    if (!mounted) return;
    setState(() {
      _node = node;
      _peers = peers;
      // 房客侧：无论用哪种码加入，只要网络里有联机中心，
      // 「加入游戏」就应连它的虚拟 IP，而不是本机 IP。
      if (!_isHost) {
        final center = ScaffoldingCenter.fromPeers(peers);
        if (center != null && center.ipv4 != node?.ipv4) {
          _scaffoldingCenter = center;
        }
      }
    });
    // core 起不来（TUN 被杀软拦、端口冲突、缺 DLL）时 RPC 永远不响应，
    // UI 只会停在「获取中…」。连续 3 次（约 15 秒）无应答就把 core 日志
    // 尾部说出来，用户才知道该加白名单还是换节点。
    if (node == null) {
      _pollMisses++;
      if (_pollMisses == 3) {
        final tail = _controller.logTail();
        widget.onWarn(tail.isEmpty
            ? 'EasyTier 启动后一直没有响应：可能被杀毒软件拦住了虚拟网卡，'
                '或公共节点都不可达。可退出房间重试，并允许本程序通过防火墙。'
            : 'EasyTier 启动后一直没有响应，core 日志：$tail');
      }
    } else {
      _pollMisses = 0;
    }
  }

  Future<void> _stopRoom() async {
    _poll?.cancel();
    _poll = null;
    _heartbeat?.cancel();
    _heartbeat = null;
    _portSniff?.cancel();
    _portSniff = null;
    await _server?.stop();
    _server = null;
    setState(() => _busy = true);
    try {
      await _controller.stop();
      if (mounted) {
        setState(() {
          _room = null;
          _node = null;
          _peers = const [];
          _pollMisses = 0;
          _fingerprintWarning = null;
          _isHost = false;
          _sharedRoom = null;
          _centerPort = null;
          _isScaffolding = false;
          _scaffoldingCenter = null;
          _scaffoldingStatus = null;
        });
      }
      widget.onLog('已退出联机房间');
    } catch (e) {
      widget.onWarn('退出房间失败：$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _joinGame() async {
    final room = _room;
    if (room == null || _busy) return;
    // 新一次尝试开始：清掉上一轮留在顶部的启动失败/崩溃提示。
    LanSessionNotice.instance.clear();
    // 端口映射是异步的，期间必须锁住按钮，否则连点会添加多条映射规则。
    setState(() => _busy = true);
    try {
      // 房主自己连本机 IP；房客必须连房主（联机中心或房主节点）的 IP。
      // 绝不能回退到本机 IP —— 那等于连自己的机器，必然连不上，而且表面上
      // 没有任何报错，用户只会看到「进不去」。
      // 房主的真实端口以联机中心上报的为准：MC「对局域网开放」每次端口都
      // 随机，房间码里可能是房主手抄的旧值。查不到再退回房间码里的端口。
      var gamePort = room.gamePort;
      final center = _scaffoldingCenter;
      if (!_isHost && center != null) {
        try {
          final reported =
              await ScaffoldingClient(center.ipv4, center.port).serverPort();
          if (reported > 0) gamePort = reported;
        } on ScaffoldingException catch (e) {
          widget.onLog('联机中心未报告游戏端口（${e.message}），'
              '改用房间码端口 $gamePort');
        } catch (_) {
          // 中心协议异常不阻断：房间码端口仍是合法兜底。
        }
      }

      final address = resolveJoinAddress(
        isHost: _isHost,
        selfIp: _node?.ipv4,
        centerIp: center?.ipv4,
        peers: _peers,
        gamePort: gamePort,
      );
      if (address == null) {
        widget.onWarn(_isHost
            ? '还没有拿到虚拟 IP，请先等几秒再试'
            : '还没发现房主节点：加入房间后通常需要 10 秒左右同步，'
                '请稍等一下再点「加入房主世界」。');
        return;
      }
      widget.onLog(_isHost
          ? '房主本机地址：$address'
          : _scaffoldingCenter != null
              ? '通过联机中心加入房主世界：$address'
              : '通过房主虚拟 IP 加入：$address');

      // LAN 发现模式：启动到主菜单，让用户在多人列表点 LAN 世界加入。
      // quickPlay 直连写死 ServerData.Type.OTHER，离线账号会被断连。
      final joinLan = widget.onJoinLan;
      if (joinLan == null) {
        widget.onJoin(address);
        return;
      }

      // 启动前先 TCP 摸一下房主端口：不通时先问一句再决定启动。
      //
      // 不能直接拦死：游戏「对局域网开放」后服务端有几秒空窗，房主刚点完
      // 就试的用户会被误判。所以给一个显式的「仍然加入」出口 —— LAN 广播
      // 会持续发，房主开放后回本页再点一次即可。
      final probe = parseHostPort(address);
      if (probe != null && !await _probeTcp(probe.host, probe.port)) {
        final go = await _confirmHostNotOpen(address);
        if (!go) {
          widget.onLog('已暂停加入：$address 暂未开放，'
              '等房主在游戏里「对局域网开放」后再点');
          return;
        }
        LanSessionNotice.instance.report(
          '房主端口 $address 暂未开放，已按你的选择继续启动；'
          '进游戏后多人列表里没有世界，等房主开放再回本页点一次。',
          isError: false,
        );
      }

      // auto / easytier 模式先尝试 EasyTier 运行时端口映射（陶瓦同款）。
      // 失败不阻断：不传 forwardPort，启动层会回退到工坊内置 TCP 代理。
      int? forwardPort;
      if (_lanAddressMode == 'auto' || _lanAddressMode == 'easytier') {
        final parsed = parseHostPort(address);
        if (parsed != null) {
          final portForward = EasyTierPortForward(dataDir: widget.dataDir);
          forwardPort = await portForward.add(parsed.host, parsed.port);
          if (forwardPort == null && _lanAddressMode == 'easytier') {
            widget.onWarn('EasyTier 端口映射不可用，已回退到工坊内置代理');
          }
        }
      }
      joinLan(address, forwardPort: forwardPort);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 一键直连：拿到房主虚拟 IP:端口，直接以「直接连接」方式进游戏。
  ///
  /// 与 [_joinGame] 的区别：这里**不伪造 LAN 广播**，也不依赖多人列表 ——
  /// 地址直接注入启动参数。适用场景是「联机房间里能建/进房，但多人列表里
  /// 看不到局域网世界」；用户实测手动输入 IP:端口一定能进，这条路就是它的
  /// 一键版，省掉抄地址的步骤。
  ///
  /// 只对房客有意义：房主连自己是 127.0.0.1 之外的虚拟 IP，也能进，
  /// 但没有任何必要（列表里本来就能看到）。
  Future<void> _joinDirect() async {
    final address = _directAddress;
    if (address == null || _busy) return;
    LanSessionNotice.instance.clear();
    setState(() => _busy = true);
    try {
      // 端口以联机中心上报为准（房主每次「对局域网开放」端口都会变）。
      final center = _scaffoldingCenter;
      var target = address;
      if (center != null && !_isHost) {
        try {
          final reported =
              await ScaffoldingClient(center.ipv4, center.port).serverPort();
          final parsed = parseHostPort(address);
          if (reported > 0 && parsed != null) {
            target = '${parsed.host}:$reported';
          }
        } catch (_) {
          // 中心查不到端口就沿用当前地址，别让直连因为查询失败而不可用。
        }
      }
      widget.onLog('直连加入房主世界：$target（跳过局域网列表）');
      widget.onJoin(target);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 3 秒内能否建立到房主游戏端口的 TCP 连接。只用于给出人话原因，不阻断。
  Future<bool> _probeTcp(String host, int port) async {
    try {
      final socket = await Socket.connect(
        host,
        port,
        timeout: const Duration(seconds: 3),
      );
      socket.destroy();
      return true;
    } catch (_) {
      return false;
    }
  }
}
