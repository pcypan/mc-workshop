/// 房客端 LAN 世界伪造广播（跨启动器联机用）。
///
/// 背景：MC 的 LAN 发现协议是 UDP 组播 224.0.2.60:4445，包体格式
/// `[MOTD]<世界名>[/MOTD][AD]<端口>[/AD]`。客户端用**数据包的源 IP** 作为
/// 服务器地址、从 [AD] 取端口。EasyTier 默认不转发组播，所以跨机时房客
/// 的多人列表看不到房主世界。
///
/// 本模块在房客本机做两件事：
/// 1. 起一个 TCP 代理监听本机随机端口，转发到房主 EasyTier 虚拟 IP:游戏端口；
/// 2. 每 1.5 秒向 224.0.2.60:4445 发 LAN 广播，[AD] 填**本机代理端口**。
///
/// 这样 MC 看到的「LAN 世界」源 IP 是本机，点击后连本机代理，代理再转给
/// 房主。既绕开了 EasyTier 组播限制，又保留了 LAN 类型（ServerData.Type.LAN），
/// 离线账号验证失败时服务端仍会放行。
///
/// 与方案1（EasyTier --enable-udp-broadcast-relay）叠加时的去重：调用方应先
/// 用 [detectReachableLanBroadcast] 探测真实广播是否可达，可达则不启用本模块。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Minecraft LAN 发现组播地址与端口（协议固定值）。
const String kLanMulticastAddress = '224.0.2.60';
const int kLanMulticastPort = 4445;

/// LAN 广播发包间隔。MC 原版为 1.5 秒，保持一致以免客户端条目被超时移除。
const Duration kLanAnnounceInterval = Duration(milliseconds: 1500);

/// 解析 `host:port` 形式的联机地址（IPv4 / 主机名）。格式非法时返回 null。
/// 从右侧第一个冒号切分，避免 IPv6 歧义场景误判（当前 EasyTier 仅 IPv4）。
///
/// 同时兼容 EasyTier CLI 的 CIDR 写法（`10.126.126.2/24:25565`）：host 部分
/// 若带 `/`，只取斜杠前的裸 IP。源头已在 easytier_service 统一剥离，这里
/// 再兜一层，防止手工输入 / 旧缓存地址绕过源头。
({String host, int port})? parseHostPort(String address) {
  final s = address.trim();
  final idx = s.lastIndexOf(':');
  if (idx <= 0 || idx == s.length - 1) return null;
  final rawHost = s.substring(0, idx).trim();
  final slash = rawHost.indexOf('/');
  final host = slash > 0 ? rawHost.substring(0, slash) : rawHost;
  if (host.isEmpty) return null;
  final port = int.tryParse(s.substring(idx + 1));
  if (port == null || port < 1 || port > 65535) return null;
  return (host: host, port: port);
}

/// 构造 LAN 广播包体。抽成纯函数便于测试，且保证 MOTD/端口拼接口径唯一。
String buildLanAnnouncement(String motd, int port) =>
    '[MOTD]$motd[/MOTD][AD]$port[/AD]';

/// 组播包体编码：一律 UTF-8。
///
/// ⚠️ 不能用 `String.fromCharCodes(bytes)` 解回来 —— 那会把每个 UTF-8 字节
/// 当成一个码点，中文 MOTD 解出来就是「æ¢éä¸ç」这种乱码（实测过）。
/// 解析侧必须用 [decodeLanAnnouncement]。
Uint8List encodeLanAnnouncement(String motd, int port) =>
    Uint8List.fromList(utf8.encode(buildLanAnnouncement(motd, port)));

/// 解组播包体（UTF-8）。非法字节按替换字符处理，不抛异常。
({String motd, int port})? decodeLanAnnouncement(List<int> bytes) =>
    parseLanAnnouncement(utf8.decode(bytes, allowMalformed: true));

/// 解析 LAN 广播包体。格式非法时返回 null。
/// 客户端允许 MOTD 缺失或前后有多余字符，这里按同样口径宽松处理。
({String motd, int port})? parseLanAnnouncement(String payload) {
  final m = RegExp(r'\[MOTD\](.*?)\[/MOTD\]\s*\[AD\](\d+)\[/AD\]',
      dotAll: true).firstMatch(payload);
  if (m == null) return null;
  final port = int.tryParse(m.group(2)!);
  if (port == null || port < 1 || port > 65535) return null;
  return (motd: m.group(1) ?? '', port: port);
}

/// 嗅出本机「对局域网开放」的真实端口。
///
/// 房主在游戏里开 LAN 后，MC 每 1.5 秒向 224.0.2.60:4445 发
/// `[MOTD]…[/MOTD][AD]<端口>[/AD]`，源地址是本机。原版每次开局的端口都是
/// 随机的，让房主手抄到联机页很容易抄错，抄错的表现就是房客「连接失败」。
/// 这里把「记端口」自动化：房主侧嗅到后同步给联机中心，房客按中心的端口连。
///
/// 只接受源地址属于本机的包，避免抓到同网段其他人的世界。
///
/// [interfaceIp] 指定监听的网卡（null = 0.0.0.0 所有卡）。
///
/// ⚠️ 跨机场景必须传房主**物理网卡**的 IP：EasyTier 起来后虚拟网卡也成了
///「本机地址」，0.0.0.0 监听会把两个来源的包混在一起，再交给上层按端口判断，
/// 很容易把虚拟网卡上的一包当成本机广播。钉在物理卡上语义才唯一。
Future<int?> sniffLocalLanPort({
  Duration timeout = const Duration(seconds: 3),
  String? interfaceIp,
}) async {
  RawDatagramSocket? socket;
  try {
    final locals = await _localIPv4s();
    socket = await RawDatagramSocket.bind(
      interfaceIp == null
          ? InternetAddress.anyIPv4
          : InternetAddress(interfaceIp),
      kLanMulticastPort,
      reusePort: true,
    );
    socket.joinMulticast(InternetAddress(kLanMulticastAddress));
    final completer = Completer<int?>();
    final sub = socket.listen((event) {
      if (event != RawSocketEvent.read) return;
      final dg = socket?.receive();
      if (dg == null) return;
      if (!locals.contains(dg.address.address)) return;
      final parsed = decodeLanAnnouncement(dg.data);
      if (parsed == null) return;
      if (!completer.isCompleted) completer.complete(parsed.port);
    });
    final timer = Timer(timeout, () {
      if (!completer.isCompleted) completer.complete(null);
    });
    try {
      return await completer.future;
    } finally {
      timer.cancel();
      await sub.cancel();
    }
  } catch (_) {
    return null;
  } finally {
    socket?.close();
  }
}

/// 挑一张「像真实局域网」的 IPv4 当作组播出口。
///
/// 为什么必须显式挑：Windows 默认按路由 metric 给组播选出口，而开了 EasyTier
/// 虚拟网卡、或主机挂着蓝牙/虚拟共享网卡（169.254 自动私有地址）时，选中的
/// 那张卡不一定和 MC 客户端监听的卡是同一张。本机进程能收到，是因为
/// 4445 用 reusePort 在 0.0.0.0 上监听所有卡；房主机器若在虚拟网卡上出包，
/// 物理网卡上的 MC 就收不到。
///
/// 优先级：私有网段（192.168 / 10. / 172.16-31）且非 EasyTier 默认网段
/// 10.126.126.x → 其余私有网段 → 任意非 169.254 非回环 → null（交给系统）。
String? pickLanInterfaceIpv4(Iterable<String> addresses) {
  String? best;
  var bestScore = -99;
  for (final ip in addresses) {
    if (ip == '127.0.0.1' || ip.startsWith('169.254.')) continue;
    if (!_isIPv4(ip)) continue;
    var score = 0;
    if (_isPrivate(ip)) score += 2;
    // EasyTier 默认网段，排在同为私有的物理网卡之后（但仍是可用候选）。
    if (ip.startsWith('10.126.126.')) score -= 3;
    if (score > bestScore) {
      bestScore = score;
      best = ip;
    }
  }
  return best;
}

bool _isIPv4(String ip) {
  final parts = ip.split('.');
  if (parts.length != 4) return false;
  for (final p in parts) {
    final n = int.tryParse(p);
    if (n == null || n < 0 || n > 255) return false;
  }
  return true;
}

bool _isPrivate(String ip) {
  if (ip.startsWith('192.168.')) return true;
  if (ip.startsWith('10.')) return true;
  if (ip.startsWith('172.')) {
    final second = int.tryParse(ip.split('.')[1]) ?? 0;
    return second >= 16 && second <= 31;
  }
  return false;
}

/// 把组播出卡钉在指定 IP 上（等价 C 的 `IP_MULTICAST_IF`）。
///
/// Dart 的 `RawDatagramSocket.multicastInterface` 收 `NetworkInterface` 且在
/// Windows 上被标为「未实现」，实测不可用；这里直接改 socket 原始选项。
/// IP_MULTICAST_IF 在 Winsock 里取值是 4 字节网络序 IPv4 地址。
void setMulticastOutgoingInterface(RawDatagramSocket socket, String ipv4) {
  final parts = ipv4.split('.').map(int.parse).toList();
  final bytes = [parts[0], parts[1], parts[2], parts[3]];
  socket.setRawOption(RawSocketOption(
    RawSocketOption.levelIPv4,
    RawSocketOption.IPv4MulticastInterface,
    Uint8List.fromList(bytes),
  ));
}

/// 本机所有 IPv4（含回环），用于判断 UDP 包是不是自己发的。
Future<Set<String>> _localIPv4s() async {
  final set = <String>{'127.0.0.1'};
  try {
    final list = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
    );
    for (final ni in list) {
      for (final a in ni.addresses) {
        set.add(a.address);
      }
    }
  } catch (_) {}
  return set;
}

/// 探测本机是否能收到真实 LAN 广播（方案1 广播中继生效时会有）。///
/// 绑定 4445 端口监听 [timeout] 时长；若收到指向 [gamePort] 的广播包返回 true。
/// 监听失败（端口被占等）返回 false，交给调用方启用伪造广播兜底。
Future<bool> detectReachableLanBroadcast(
  int gamePort, {
  Duration timeout = const Duration(seconds: 2),
}) async {
  RawDatagramSocket? socket;
  try {
    socket = await RawDatagramSocket.bind(
      InternetAddress.anyIPv4,
      kLanMulticastPort,
      reusePort: true,
    );
    socket.joinMulticast(InternetAddress(kLanMulticastAddress));
    var found = false;
    final completer = Completer<bool>();
    final sub = socket.listen((event) {
      if (event != RawSocketEvent.read) return;
      final dg = socket?.receive();
      if (dg == null) return;
      final text = utf8.decode(dg.data, allowMalformed: true);
      final parsed = parseLanAnnouncement(text);
      if (parsed?.port == gamePort) {
        found = true;
        if (!completer.isCompleted) completer.complete(true);
      }
    });
    final timer = Timer(timeout, () {
      if (!completer.isCompleted) completer.complete(found);
    });
    try {
      return await completer.future;
    } finally {
      timer.cancel();
      await sub.cancel();
    }
  } catch (_) {
    return false;
  } finally {
    socket?.close();
  }
}

/// 房客端 LAN 世界广播器。用完必须 [stop]，否则本机端口与定时器会残留。
class LanWorldAnnouncer {
  LanWorldAnnouncer({
    required this.motd,
    required this.targetHost,
    required this.targetPort,
    this.interval = kLanAnnounceInterval,
    this.useBuiltInProxy = true,
    this.externalPort,
    this.onStop,
    this.onError,
    this.connectTimeout = const Duration(seconds: 5),
    this.multicastInterface,
  });

  /// 广播里显示的世界名。应能让用户认出是房主世界。
  final String motd;

  /// 房主 EasyTier 虚拟 IP（联机中心 peers 里的 IPv4）。
  final String targetHost;

  /// 房主游戏端口（Scaffolding c:server_port 查询结果）。
  final int targetPort;

  /// 发包间隔，测试可缩短。
  final Duration interval;

  /// true：工坊自己开 TCP 代理（默认，地址模式 proxy）。
  /// false：用外部转发层（EasyTier port-forward），只发广播不建代理。
  final bool useBuiltInProxy;

  /// [useBuiltInProxy] 为 false 时必填：外部转发层的本机监听端口，即广播 [AD]。
  final int? externalPort;

  /// 停止时回调，用于移除 EasyTier port-forward 规则。仅在 start 成功后调用。
  final Future<void> Function()? onStop;

  /// 转发失败时的回调（房客点了列表里的世界，但代理连不上房主）。
  ///
  /// MC 只会显示「连接失败」，拿不到原因；这里把真实的 socket 错误交给 UI，
  /// 用户才知道是房主没开局域网、端口不对，还是虚拟网络没通。
  final void Function(String message)? onError;

  /// 连房主的超时。不设的话房主虚拟 IP 不可达时，MC 会一直卡在「正在连接」，
  /// 直到系统默认超时（可能二十多秒）才放弃，看起来就像卡死。
  final Duration connectTimeout;

  /// 组播出包用的本机网卡 IP。null（默认）= 让系统按路由表挑。
  ///
  /// 实测教训：系统常把组播出在 169.254 自动私有地址或 EasyTier 虚拟网卡上，
  /// 与 MC 监听的物理网卡不是同一张；本机因为多张卡都在监听 4445 才「看起来
  /// 能收到」，房主机器上就会表现成「广播发了但收不到」。
  final String? multicastInterface;

  int _errorReports = 0;
  int _selfCheckFails = 0;

  RawDatagramSocket? _udp;
  ServerSocket? _proxy;
  Timer? _timer;
  int? _advertisePort;
  bool _onStopPending = false;
  final List<Socket> _upstreams = [];

  bool get isRunning => _advertisePort != null;

  /// 广播 [AD] 里填的端口：内置代理端口或外部映射端口。
  int? get localProxyPort => _advertisePort;

  /// 启动转发层与广播，返回广播 [AD] 里使用的本机端口。
  Future<int> start() async {
    final existing = _advertisePort;
    if (existing != null) return existing;

    final int advertisePort;
    if (useBuiltInProxy) {
      // 地址模式 proxy：工坊自己开 TCP 代理 0.0.0.0:随机端口 → 房主。
      // 监听 0.0.0.0 是为了无论 UDP 源 IP 是 127.0.0.1 还是虚拟网卡 IP 都能接住。
      final proxy = await ServerSocket.bind(InternetAddress.anyIPv4, 0);
      _proxy = proxy;
      proxy.listen(_onClient);
      advertisePort = proxy.port;
    } else {
      // 地址模式 easytier：转发层由 core 的 port-forward 提供。
      final port = externalPort;
      if (port == null || port < 1 || port > 65535) {
        throw StateError('EasyTier 映射模式缺少有效的 externalPort');
      }
      advertisePort = port;
    }
    _advertisePort = advertisePort;
    _onStopPending = onStop != null;

    // UDP socket：发往组播地址。源 IP 由系统路由决定，MC 会用它连接。
    // 指定了 [multicastInterface] 就把源 IP 钉在那张卡上，避免系统挑到
    // 169.254 私有地址或虚拟网卡（组播出了那张卡，MC 所在的物理网卡收不到）。
    final udp = await RawDatagramSocket.bind(
      multicastInterface ?? InternetAddress.anyIPv4,
      0,
    );
    _udp = udp;
    if (multicastInterface != null) {
      try {
        setMulticastOutgoingInterface(udp, multicastInterface!);
      } catch (_) {
        // 网卡已下线等情况：退回系统默认路由，不要因此中止广播。
      }
    }

    final payload = encodeLanAnnouncement(motd, advertisePort);
    final dest = InternetAddress(kLanMulticastAddress);
    void emit() {
      try {
        udp.send(payload, dest, kLanMulticastPort);
      } catch (_) {
        // 偶发 UDP 发送失败不影响下一次发包。
      }
    }

    emit(); // 立即发一包，避免等到第一个 interval 才出现在列表里。
    _timer = Timer.periodic(interval, (_) => emit());

    // 自检：在同一张卡上监听组播，看自己发的包能不能回来。
    //
    // 这是「广播发了但列表里没有世界」唯一的可观测判据。组播在 Windows 上
    // 只要出卡成功，本机同卡监听就必然收到；收不到说明出卡口不对（选到
    // 169.254 或虚拟网卡），此时把原因交给 UI，比让用户对着空列表猜要好。
    unawaited(_selfCheck(advertisePort));
    return advertisePort;
  }

  /// 端口是否能被本机绑定（用来判断 MC 是否正占着 4445）。
  /// 绑定失败即视为被占用；绝不在探测里打印任何东西。
  Future<bool> _portFree(int port) async {
    RawDatagramSocket? s;
    try {
      s = await RawDatagramSocket.bind(InternetAddress.anyIPv4, port);
      return true;
    } catch (_) {
      return false;
    } finally {
      s?.close();
    }
  }

  /// 起一个短命监听，确认广播确实回到了本机。结果只报一次。
  ///
  /// 前提限制（Windows）：Dart 运行时在 Windows 上**不支持 reusePort**
  /// （`socket_win.cc` 明确报错）。4445 若已被 MC 独占，这里绑不上 →
  /// 属于预期，静默跳过，绝不让「自检失败」变成用户看到的告警。
  Future<void> _selfCheck(int advertisePort) async {
    // Windows 上 reusePort 不被支持，绑定会直接往 stderr 打一行 Socket ERROR。
    // 这是运行时限制而不是配置错误，所以干脆不去抢这个端口：只要 4445 已被
    // 占用（MC 正开着），就认为「客户端正在监听」，跳过自检。
    if (!await _portFree(kLanMulticastPort)) return;
    RawDatagramSocket? probe;
    try {
      probe = await RawDatagramSocket.bind(
        multicastInterface == null
            ? InternetAddress.anyIPv4
            : InternetAddress(multicastInterface!),
        kLanMulticastPort,
        reusePort: true,
      );
      probe.joinMulticast(InternetAddress(kLanMulticastAddress));
      final found = Completer<bool>();
      final sub = probe.listen((event) {
        if (event != RawSocketEvent.read) return;
        final dg = probe?.receive();
        if (dg == null) return;
        final parsed =
            decodeLanAnnouncement(dg.data);
        if (parsed?.port == advertisePort && !found.isCompleted) {
          found.complete(true);
        }
      });
      final timer = Timer(const Duration(seconds: 2), () {
        if (!found.isCompleted) found.complete(false);
      });
      final ok = await found.future;
      timer.cancel();
      await sub.cancel();
      if (!ok && _selfCheckFails++ < 1) {
        onError?.call(
          '局域网广播发出去了，但本机没有收到（网卡出口 '
          '${multicastInterface ?? '系统默认'}）。'
          '多人列表看不到世界时，用「复制直连地址」进游戏点「直接连接」。',
        );
      }
    } catch (_) {
      // 端口被独占等情况：自检失败不代表广播失败，静默。
    } finally {
      probe?.close();
    }
  }

  /// 每个客户端连接：建一条到房主的 TCP 上游，双向转发。
  void _onClient(Socket client) {
    Socket? upstream;
    Future<void> bridge() async {
      try {
        upstream = await Socket.connect(
          targetHost,
          targetPort,
          timeout: connectTimeout,
        );
        _upstreams.add(upstream!);
      } catch (e) {
        // 只报前 3 次：多人列表刷新会不断重连，避免把日志刷满。
        if (_errorReports < 3) {
          _errorReports++;
          onError?.call(
            '连不上房主 $targetHost:$targetPort（$e）：'
            '房主可能还没在游戏里「对局域网开放」，或端口与联机页填的不一致。',
          );
        }
        client.close();
        return;
      }
      // 客户端 → 房主
      final c = client.listen(
        upstream!.add,
        onError: (_) => upstream?.close(),
        onDone: () => upstream?.close(),
        cancelOnError: true,
      );
      // 房主 → 客户端
      final u = upstream!.listen(
        client.add,
        onError: (_) => client.close(),
        onDone: () => client.close(),
        cancelOnError: true,
      );
      Future.wait([c.asFuture<void>(), u.asFuture<void>()])
          .whenComplete(() {
            _upstreams.remove(upstream);
            // destroy() 幂等，重复调用安全；两端任一关闭时另一端的 listen 会 done。
            client.destroy();
            upstream!.destroy();
          })
          // 桥接任一端异常断开是常态（对方退出/网络抖动），吞掉避免未捕获异步异常。
          .then((_) {}, onError: (Object _) {});
    }

    bridge();
  }

  /// 停止广播、代理与所有上游连接。可重复调用。
  Future<void> stop() async {
    _timer?.cancel();
    _timer = null;
    _udp?.close();
    _udp = null;
    _advertisePort = null;
    final proxy = _proxy;
    _proxy = null;
    await proxy?.close();
    for (final s in List<Socket>.from(_upstreams)) {
      try {
        s.destroy();
      } catch (_) {}
    }
    _upstreams.clear();
    if (_onStopPending) {
      _onStopPending = false;
      try {
        await onStop?.call();
      } catch (_) {
        // 清理映射失败不影响游戏退出（core 可能已停止）。
      }
    }
  }
}
