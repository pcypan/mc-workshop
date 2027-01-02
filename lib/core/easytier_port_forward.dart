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

  /// 等本机端口真正进入 LISTEN；EasyTier RPC 添加规则后监听可能稍晚就绪。
  Future<bool> _waitForListener(int port) async {
    final check = probe ?? _probeLocalPort;
    for (var i = 0; i < 8; i++) {
      if (await check(port)) return true;
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    return false;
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
