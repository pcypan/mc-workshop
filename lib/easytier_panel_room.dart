// ignore_for_file: invalid_use_of_protected_member
// part of 同一 library：可直接访问 _EasyTierPanelState 私有成员，
// 调用点写法不变；仅为按职责拆文件，无行为改动。
part of 'easytier_panel.dart';

extension _EasyTierRoomOps on _EasyTierPanelState {
  Future<void> _createRoom() async {
    final port = int.tryParse(_portCtl.text.trim());
    if (port == null || port <= 0 || port > 65535) {
      widget.onWarn('游戏端口无效：请填 1–65535 之间的数字');
      return;
    }
    final relay = _relayConfig();
    if (relay.enabled && !relay.isValid) {
      widget.onWarn('中继监听端口无效：请填 1–65535 之间的数字');
      return;
    }
    if (!await _ensureBinary()) return;
    setState(() => _busy = true);
    try {
      // 生成通用房间码：ET1. 自家码与 U/ 通用码共用同一 EasyTier 网络，
      // 好友用任意一种都能加入。网络名/密钥由 U/ 码决定。
      final shared = ScaffoldingRoom.generate();
      final room = RoomCode(
        networkName: shared.networkName,
        networkSecret: shared.networkSecret,
        gamePort: port,
        modFingerprint: widget.fingerprint?.hash ?? '',
        relayEndpoint: relay.enabled ? relay.normalizedEndpoint : '',
      );
      _sharedRoom = shared;

      // 重复建房：旧联机中心的 TCP 端口必须先释放。直接 new 一个 server
      // 会覆盖字段，旧 socket 没人 close —— 端口一直占着，且上一轮写进
      // EasyTier hostname 的端口号会和新 server 随机到的端口对不上。
      await _server?.stop();
      _server = null;
      // 先起联机中心拿到端口，再把它写进 EasyTier hostname 让房客发现。
      _server = ScaffoldingServer(
        hostName: _playerName(),
        vendor: 'mc-workshop',
      );
      final centerPort = await _server!.start();
      _server!.setGamePort(port);
      final hostname = '$kScaffoldingHostPrefix$centerPort';

      await _controller.start(
        room: room,
        relay: relay,
        hostname: hostname,
        enableBroadcastRelay: _broadcastRelay,
      );
      _flushCleanupNotice();
      if (!mounted) return;
      setState(() {
        _room = room;
        _isHost = true;
        _centerPort = centerPort;
      });
      widget.onLog('已创建联机房间，通用联机中心端口 $centerPort');
      _collapseFlowAfterAction();
      _startPolling();
      _startPortSniffing();
      await _copy(room.encode(), '房间码');
    } catch (e) {
      // 启动失败时回收已起的 TCP 服务端，避免端口残留。
      await _server?.stop();
      _server = null;
      _sharedRoom = null;
      widget.onWarn('创建房间失败：$e（若弹出 UAC 请点「是」）');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 房主显示名（联机中心玩家列表用）。
  String _playerName() {
    final user = Platform.environment['USERNAME'];
    return (user == null || user.isEmpty) ? 'MC玩家' : user;
  }

  /// 读取当前中继贡献配置。对外端点留空时依旧开启监听（可被同网段/UPnP 发现）。
  EasyTierRelayConfig _relayConfig() {
    return EasyTierRelayConfig(
      enabled: _relayEnabled,
      listenPort: int.tryParse(_relayPortCtl.text.trim()) ?? 0,
      publicEndpoint: _relayEndpointCtl.text,
    );
  }

  Future<void> _joinRoom() async {
    final text = _codeCtl.text;

    // 两种房间码分流：U/ 是陶瓦等启动器通用的 Scaffolding 码，
    // ET1. 是工坊自家码。后者才带 Mod 指纹与中继端点。
    RoomCode? code;
    ScaffoldingRoom? shared;
    if (ScaffoldingRoom.looksLike(text)) {
      shared = ScaffoldingRoom.decode(text);
      if (shared == null) {
        widget.onWarn('通用房间码无效：应为 U/XXXX-XXXX-XXXX-XXXX 且校验通过');
        return;
      }
      // 游戏端口要等联机中心发现后查询，先用合法占位值建 RoomCode。
      code = RoomCode(
        networkName: shared.networkName,
        networkSecret: shared.networkSecret,
        gamePort: 25565,
      );
    } else {
      code = RoomCode.decode(text);
      if (code == null) {
        widget.onWarn('房间码无效：支持 ET1. 工坊码或 U/ 通用房间码');
        return;
      }
    }

    // Mod 一致性只对自家码有效：Scaffolding 码不带指纹字段。
    _fingerprintWarning = null;
    final mine = widget.fingerprint?.hash ?? '';
    if (code.modFingerprint.isNotEmpty &&
        mine.isNotEmpty &&
        !fingerprintMatches(mine, code.modFingerprint)) {
      const warn = '双方 Mod / 版本配置不一致，可能进不去世界';
      _fingerprintWarning = warn;
      widget.onWarn(warn);
    }

    if (!await _ensureBinary()) return;
    // 房主开了中继贡献时，房间码会带上对外端点；优先直连它，
    // 公共节点仍保留作为兜底（房主可能只做了 UPnP、端点临时不可达）。
    List<String>? joinNodes;
    if (code.relayEndpoint.isNotEmpty) {
      joinNodes = [code.relayEndpoint, ...code.nodes];
    }
    setState(() => _busy = true);
    try {
      await _controller.start(
        room: code,
        extraNodes: joinNodes,
        enableBroadcastRelay: _broadcastRelay,
      );
      _flushCleanupNotice();
      if (!mounted) return;
      setState(() {
        _room = code;
        _isScaffolding = shared != null;
        _scaffoldingCenter = null;
        _scaffoldingStatus = shared != null ? '正在寻找联机中心…' : null;
      });
      widget.onLog(shared != null
          ? '已加入通用房间，正在寻找联机中心…'
          : code.relayEndpoint.isEmpty
              ? '已加入房间，正在连接房主…'
              : '已加入房间，正在通过房主中继节点连接…');
      _collapseFlowAfterAction();
      _startPolling();
      if (shared != null) _startScaffoldingDiscovery();
    } catch (e) {
      widget.onWarn('加入房间失败：$e（若弹出 UAC 请点「是」）');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// 陶瓦兼容房：等 peers 里出现联机中心，查游戏端口并启动心跳。
  void _startScaffoldingDiscovery() {
    _heartbeat?.cancel();
    var attempts = 0;
    _heartbeat = Timer.periodic(const Duration(seconds: 2), (timer) async {
      attempts++;
      if (!mounted || !_isScaffolding) {
        timer.cancel();
        return;
      }
      final peers = await _controller.peers();
      if (!mounted) return;
      final center = ScaffoldingCenter.fromPeers(peers);
      if (center == null) {
        // 备用公共节点从冷启动到建立 peer 可能要 20~30 秒，
        // 原 10 次（20 秒）超时会把「正在连中继」误判成「房主没开世界」。
        setState(() => _scaffoldingStatus = '等待联机中心上线…（$attempts/30）');
        if (attempts >= 30) {
          timer.cancel();
          setState(() => _scaffoldingStatus = '未找到联机中心，请确认房主已建世界');
          widget.onWarn('联机中心发现失败：房主可能还没在游戏里「对局域网开放」');
        }
        return;
      }

      // 找到中心后先查端口，成功后转为 5 秒心跳。
      final client = ScaffoldingClient(center.ipv4, center.port);
      try {
        final gamePort = await client.serverPort();
        if (!mounted) return;
        setState(() {
          _scaffoldingCenter = center;
          _scaffoldingStatus = '联机中心就绪 · 游戏端口 $gamePort';
          _room = RoomCode(
            networkName: _room!.networkName,
            networkSecret: _room!.networkSecret,
            gamePort: gamePort,
          );
        });
        widget.onLog('联机中心已发现：${center.ipv4}:${center.port}，游戏端口 $gamePort');
        timer.cancel();
        _startHeartbeat(center);
      } on ScaffoldingException catch (e) {
        // 服务器未启动（状态 32）时继续等，不算失败。
        if (attempts <= 5 || e.status != 32) {
          setState(() => _scaffoldingStatus = e.status == 32
              ? '房主世界还没开放局域网，等待中…'
              : '联机中心查询失败：${e.message}');
        }
        if (e.status != 32 && attempts >= 5) timer.cancel();
      }
    });
  }

  /// 规范要求的 5 秒玩家心跳。
  void _startHeartbeat(ScaffoldingCenter center) {
    _heartbeat?.cancel();
    final client = ScaffoldingClient(center.ipv4, center.port);
    Future<void> beat() async {
      try {
        await client.playerPing(
          name: 'MC玩家',
          machineId: _machineId(),
          vendor: 'mc-workshop',
        );
      } catch (_) {
        // 心跳失败不打断联机（可能只是中心瞬时抖动），下一轮重试。
      }
    }

    beat();
    _heartbeat = Timer.periodic(const Duration(seconds: 5), (_) => beat());
  }

  /// 稳定的设备标识：取机器名+用户名，避免多机碰撞。
  String _machineId() {
    final name = Platform.environment['COMPUTERNAME'] ?? 'unknown';
    final user = Platform.environment['USERNAME'] ?? '';
    return '$name-$user';
  }

  /// 房主侧：周期嗅本机 LAN 广播，把 MC 的真实端口同步给联机中心。
  ///
  /// 原版「对局域网开放」的端口每次随机（常见 5xxxx），房主手抄到联机页很容易
  /// 抄错，抄错的表现就是房客在多人列表点进去「连接失败」。房客改从联机中心
  /// 取端口后，就不再依赖房间码里那个可能过期的值。
  ///
  /// 监听 0.0.0.0（默认组播接口）而不是物理网卡：EasyTier 虚拟网卡启用后
  /// MC 的广播可能从虚拟网卡发出，钉物理网卡会漏掉真实端口。来源仍由
  /// sniffLocalLanPort 内部按「本机 IPv4」过滤，不会混入其他机器的世界。
  void _startPortSniffing() {
    _portSniff?.cancel();
    Future<void> tick() async {
      if (!mounted || !_isHost || _server == null) return;
      final port = await sniffLocalLanPort(
        timeout: const Duration(seconds: 2),
      );
      if (!mounted || port == null) return;
      final current = _server?.gamePort;
      if (current == port) return;
      setState(() {
        _server?.setGamePort(port);
        final r = _room;
        if (r != null) {
          _room = RoomCode(
            networkName: r.networkName,
            networkSecret: r.networkSecret,
            gamePort: port,
            modFingerprint: r.modFingerprint,
            relayEndpoint: r.relayEndpoint,
          );
        }
      });
      widget.onLog(
        '已自动识别游戏端口 $port'
        '${current != null && current != port ? '（联机页原填 $current）' : ''}，'
        '房客会按这个端口连接',
      );
    }

    unawaited(tick());
    _portSniff = Timer.periodic(const Duration(seconds: 5), (_) => tick());
  }
}
