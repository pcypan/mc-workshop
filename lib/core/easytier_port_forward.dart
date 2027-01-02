/// EasyTier 运行时端口映射（LAN 地址方案之一）。
///
/// EasyTier 2.6.4 的 CLI 支持 `port-forward add/remove`，可以在 core 已经
/// 启动、拿到房主虚拟 IP 与游戏端口后**动态**添加映射，无需在 core 启动时
/// 预知这些信息。这正是陶瓦同款的地址方案：本机监听一个端口 → core 转发
/// 到虚拟网内的房主端口，伪造 LAN 广播的 [AD] 填这个本机端口即可。
///
/// 失败一律返回 null / 静默：调用方必须回退到工坊自己的 TCP 代理，不能让
/// 联机因为端口映射不可用而整体失败。
library;

import 'dart:async';
import 'dart:io';

import 'easytier_service.dart' show EasyTierBinaryRepo, easyTierRunRoot;

/// 拼装 port-forward 子命令参数。抽成纯函数便于测试。
List<String> buildPortForwardArgs({
  required bool add,
  required int bindPort,
  String rpcPortal = '127.0.0.1:15888',
  String? dstHost,
  int? dstPort,
}) {
  final args = <String>[
    '-p', rpcPortal,
    '-o', 'json',
    'port-forward',
    add ? 'add' : 'remove',
    'tcp',
    '0.0.0.0:$bindPort',
  ];
  if (add && dstHost != null && dstPort != null) {
    args.add('$dstHost:$dstPort');
  }
  return args;
}

/// EasyTier 端口映射的操作入口。
class EasyTierPortForward {
  EasyTierPortForward({
    required this.dataDir,
    this.rpcPortal = '127.0.0.1:15888',
    this.runner,
    this.probe,
  });

  final String dataDir;
  final String rpcPortal;

  /// 仅供测试注入 CLI 执行器；生产保持 null，走 [Process.run]。
  final Future<bool> Function(List<String> args)? runner;

  /// 仅供测试注入本机端口探活；生产保持 null，走 TCP 连接本机端口。
  final Future<bool> Function(int port)? probe;

  late final EasyTierBinaryRepo _repo =
      EasyTierBinaryRepo(dataDir, runRoot: easyTierRunRoot(dataDir: dataDir));

  /// 在本机挑空闲端口并映射到房主虚拟 IP:游戏端口。
  /// 成功返回本机监听端口；任何一步失败返回 null（调用方应回退代理模式）。
  Future<int?> add(String dstHost, int dstPort) async {
    if (dstHost.trim().isEmpty || dstPort < 1 || dstPort > 65535) return null;
    final bindPort = await _pickFreePort();
    if (bindPort == null) return null;
    final ok = await _run(buildPortForwardArgs(
      add: true,
      bindPort: bindPort,
      rpcPortal: rpcPortal,
      dstHost: dstHost.trim(),
      dstPort: dstPort,
    ));
    if (!ok) return null;
    // easytier-cli 在 RPC 连不上 / core 没启动时也会返回退出码 0 并打印
    // “Port forward rule add”，实际根本没有监听端口。若直接把它当成功，
    // 调用方会进入 EasyTier 映射模式而不启动内置代理，只发一个指向死端口
    // 的 LAN 广播，并把 127.0.0.1:死端口 写进 servers.dat：表现就是多人
    // 列表里的世界/服务器条目「连接被拒绝」，但手动输入房主 IP:端口能进。
    // 因此必须探活本机监听端口，失败则清理规则并回退到内置代理。
    if (!await _waitForListener(bindPort)) {
      await remove(bindPort);
      return null;
    }
    return bindPort;
  }

  /// 启动端口映射保活（自动续命）。
  ///
  /// 周期性探活 [bindPort]；一旦发现本机监听消失（EasyTier core 重启、
  /// RPC 重连、映射规则被清），自动用**同一本机端口**重建映射并重新探活，
  /// 直到调用 [PortForwardKeepAlive.stop]。必须复用同一端口：LAN 伪造广播
  /// 的 [AD] 和 MC 已缓存的局域网世界条目都钉死了这个端口号。
  PortForwardKeepAlive startKeepAlive({
    required int bindPort,
    required String dstHost,
    required int dstPort,
    Duration interval = const Duration(seconds: 2),
    Duration retryMax = const Duration(seconds: 8),
    void Function()? onRebuilt,
    void Function()? onRebuildFailed,
  }) {
    final keep = PortForwardKeepAlive._(
      this,
      interval,
      retryMax < interval ? interval : retryMax,
      bindPort: bindPort,
      dstHost: dstHost.trim(),
      dstPort: dstPort,
      onRebuilt: onRebuilt,
      onRebuildFailed: onRebuildFailed,
    );
    keep._arm(interval);
    return keep;
  }

  /// 等本机端口真正进入 LISTEN；EasyTier RPC 添加规则后监听可能稍晚就绪。
  Future<bool> _waitForListener(int port) async {
    for (var i = 0; i < 8; i++) {
      if (await _probeOnce(port)) return true;
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    return false;
  }

  Future<bool> _probeOnce(int port) {
    final check = probe ?? _probeLocalPort;
    return check(port);
  }

  Future<bool> _probeLocalPort(int port) async {
    Socket? socket;
    try {
      socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        port,
        timeout: const Duration(milliseconds: 400),
      );
      return true;
    } catch (_) {
      return false;
    } finally {
      socket?.destroy();
    }
  }

  /// 移除映射。幂等、失败静默——游戏退出时 core 可能已经停了。
  Future<void> remove(int bindPort) async {
    await _run(buildPortForwardArgs(
      add: false,
      bindPort: bindPort,
      rpcPortal: rpcPortal,
    ));
  }

  Future<int?> _pickFreePort() async {
    try {
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = socket.port;
      await socket.close();
      return port;
    } catch (_) {
      return null;
    }
  }

  Future<bool> _run(List<String> args) async {
    final injected = runner;
    if (injected != null) return injected(args);
    try {
      final result = await Process.run(
        _repo.cliPath,
        args,
        runInShell: false,
      );
      return result.exitCode == 0;
    } catch (_) {
      return false;
    }
  }
}

/// 端口映射保活句柄（自动续命），由 [EasyTierPortForward.startKeepAlive] 创建。
///
/// 只在映射存续期间（房客进入游戏、LAN 广播开启）工作；房主退出游戏时
/// 下面的 `LanWorldAnnouncer.onStop` 会先停保活再移规则，不会出现「刚移除
/// 又被续上」的残留。
///
/// 续命策略：
/// - 正常情况下每 [interval] 探活一次本机 [bindPort]；
/// - 连续两次探不到监听才判定掉线（单次失败可能只是本机瞬时抖动）；
/// - 掉线后先 remove 再以**同一端口**重新 add，等待本机重新进入 LISTEN；
/// - 重建失败按 [interval] → 翻倍 → [retryMax] 退避重试，直到恢复或 [stop]；
/// - 只在状态切换时回调 [onRebuildFailed] / [onRebuilt]，不会逐次刷屏。
class PortForwardKeepAlive {
  PortForwardKeepAlive._(
    this._owner,
    this._interval,
    this._retryMax, {
    required this.bindPort,
    required this.dstHost,
    required this.dstPort,
    this.onRebuilt,
    this.onRebuildFailed,
  }) : _retryDelay = _interval;

  final EasyTierPortForward _owner;

  /// 本机监听端口（LAN 广播 [AD] 指向的端口，重建时必须原样复用）。
  final int bindPort;
  final String dstHost;
  final int dstPort;
  final Duration _interval;
  final Duration _retryMax;

  /// 重建成功（映射已恢复可连接）时回调。
  final void Function()? onRebuilt;

  /// 判定掉线、首次重建失败（进入重试）时回调。
  final void Function()? onRebuildFailed;

  Timer? _timer;
  Future<void>? _inFlight;
  Duration _retryDelay;
  bool _stopped = false;
  bool _down = false;
  int _probeFails = 0;

  /// 当前是否处于「已掉线、正在重试重建」状态。
  bool get isDown => _down;

  /// 停止保活并等待进行中的探活/重建收尾；返回后不会再改动 core。
  Future<void> stop() async {
    _stopped = true;
    _timer?.cancel();
    _timer = null;
    final running = _inFlight;
    if (running != null) {
      try {
        await running;
      } catch (_) {}
    }
  }

  void _arm(Duration delay) {
    _timer?.cancel();
    if (_stopped) return;
    _timer = Timer(delay, () {
      final run = _tick();
      _inFlight = run;
      run.whenComplete(() {
        if (identical(_inFlight, run)) _inFlight = null;
      });
    });
  }

  Future<void> _tick() async {
    if (_stopped) return;
    final alive = await _owner._probeOnce(bindPort);
    if (_stopped) return;
    if (alive) {
      _probeFails = 0;
      _retryDelay = _interval;
      _arm(_interval);
      return;
    }
    _probeFails++;
    // 单次探不到可能只是瞬时抖动；连续两次失败（或已在重试恢复中）才动手。
    if (_probeFails < 2 && !_down) {
      _arm(_interval);
      return;
    }
    final restored = await _revive();
    if (_stopped) return;
    if (restored) {
      _down = false;
      _probeFails = 0;
      _retryDelay = _interval;
      onRebuilt?.call();
      _arm(_interval);
      return;
    }
    if (!_down) {
      _down = true;
      onRebuildFailed?.call();
    }
    _arm(_retryDelay);
    final next = _retryDelay * 2;
    _retryDelay = next > _retryMax ? _retryMax : next;
  }

  /// 用同一端口重建映射。先 remove 清掉 core 里可能残留的僵死规则，再 add。
  Future<bool> _revive() async {
    final removeArgs = buildPortForwardArgs(
      add: false,
      bindPort: bindPort,
      rpcPortal: _owner.rpcPortal,
    );
    await _owner._run(removeArgs);
    if (_stopped) return false;
    final ok = await _owner._run(buildPortForwardArgs(
      add: true,
      bindPort: bindPort,
      rpcPortal: _owner.rpcPortal,
      dstHost: dstHost,
      dstPort: dstPort,
    ));
    if (!ok) return false;
    final listening = await _owner._waitForListener(bindPort);
    if (_stopped) {
      // stop 发生在重建途中：调用方可能不再执行 onStop 的 remove，这里主动清掉。
      await _owner._run(removeArgs);
      return false;
    }
    return listening;
  }
}
