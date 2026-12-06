/// Scaffolding 联机互通协议（陶瓦 / HMCL / PCL CE 等启动器共用）。
///
/// 本模块按 Scaffolding-MC 公开规范实现「客机侧」能力：
/// - 解析通用房间码 `U/NNNN-NNNN-SSSS-SSSS`（base34 + 校验）
/// - 把房间码换算成 EasyTier 网络名 / 网络密钥
/// - 从 EasyTier peers 中按 hostname 发现联机中心
/// - 通过 TCP 基础协议向联机中心询问 Minecraft 游戏端口
///
/// 只实现协议、不打包陶瓦二进制、不链接其代码：Scaffolding 是公开规范，
/// 本文件是独立实现，无 AGPL 传染问题。协议原文见：
/// https://github.com/Scaffolding-MC/Scaffolding-MC
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'easytier_service.dart' show EasyTierPeerInfo;

/// 房间码字符表：0-9、A-H、J-N、P-Z，共 34 个（去掉易混淆的 I / O）。
const String kScaffoldingAlphabet = '0123456789ABCDEFGHJKLMNPQRSTUVWXYZ';

/// 联机中心 TCP 端口合法范围（规范要求 1025–65535）。
const int kScaffoldingPortMin = 1025;
const int kScaffoldingPortMax = 65535;

/// 联机中心 hostname 前缀：`scaffolding-mc-server-{port}`。
const String kScaffoldingHostPrefix = 'scaffolding-mc-server-';

/// 协议列表分隔符（ASCII NUL）。
const String kScaffoldingProtocolSeparator = '\x00';

/// 通用房间码解析结果。
///
/// 房间码 `U/NNNN-NNNN-SSSS-SSSS` 直接对应 EasyTier 网络参数：
/// - 网络名：`scaffolding-mc-NNNN-NNNN`
/// - 网络密钥：`SSSS-SSSS`
class ScaffoldingRoom {
  final String networkPart; // NNNN-NNNN
  final String secretPart; // SSSS-SSSS

  const ScaffoldingRoom({
    required this.networkPart,
    required this.secretPart,
  });

  String get networkName => 'scaffolding-mc-$networkPart';
  String get networkSecret => secretPart;

  /// 还原成可复制的房间码。
  String get code => 'U/$networkPart-$secretPart';

  /// 解析 U/ 房间码。格式、字符表、校验位任一不符返回 null。
  ///
  /// 校验规则（规范原文）：16 个字符按字符表映射为 [0,33] 后，
  /// 以「小端序」读得的整型应能被 7 整除。等价于
  /// `sum(digit[i] * 34^i) % 7 == 0`，i 从 0（第一个字符）起。
  static ScaffoldingRoom? decode(String text) {
    final raw = text.trim().toUpperCase();
    if (!raw.startsWith('U/')) return null;
    // 去掉 U/ 和三个连字符，必须是 16 位合法字符。
    final body = raw.substring(2).replaceAll('-', '');
    if (body.length != 16) return null;
    for (final ch in body.codeUnits) {
      if (!kScaffoldingAlphabet.codeUnits.contains(ch)) return null;
    }
    // 校验：34^i mod 7 循环，用 BigInt 完整还原整数避免溢出。
    var value = BigInt.zero;
    var power = BigInt.one;
    final base = BigInt.from(34);
    for (var i = 0; i < body.length; i++) {
      value += BigInt.from(kScaffoldingAlphabet.indexOf(body[i])) * power;
      power *= base;
    }
    if (value % BigInt.from(7) != BigInt.zero) return null;

    return ScaffoldingRoom(
      networkPart: '${body.substring(0, 4)}-${body.substring(4, 8)}',
      secretPart: '${body.substring(8, 12)}-${body.substring(12, 16)}',
    );
  }

  /// 生成合法通用房间码（房主侧）。
  ///
  /// 前 15 位用安全随机数，第 16 位由校验方程解出，确保
  /// `sum(d[i] * 34^i) % 7 == 0`。这样生成的码可被任何
  /// Scaffolding 客户端（陶瓦 / HMCL / PCL CE）直接识别。
  factory ScaffoldingRoom.generate() {
    final rnd = Random.secure();
    const digits = kScaffoldingAlphabet;
    final body = List<String>.filled(16, '0');
    var weighted = BigInt.zero;
    var power = BigInt.one;
    final base = BigInt.from(34);
    for (var i = 0; i < 15; i++) {
      final idx = rnd.nextInt(digits.length);
      body[i] = digits[idx];
      weighted += BigInt.from(idx) * power;
      power *= base;
    }
    // 第 16 位权重 34^15 mod 7 = 6（34 ≡ -1 mod 7，15 为奇数）。
    // 解 6·d ≡ -weighted (mod 7)，6 的逆元是 6，故 d ≡ weighted (mod 7)。
    final sumMod7 = (weighted % BigInt.from(7)).toInt();
    final candidates = <int>[
      for (var d = sumMod7; d < digits.length; d += 7) d,
    ];
    final last = candidates[rnd.nextInt(candidates.length)];
    body[15] = digits[last];

    final chars = body.join();
    return ScaffoldingRoom(
      networkPart: '${chars.substring(0, 4)}-${chars.substring(4, 8)}',
      secretPart: '${chars.substring(8, 12)}-${chars.substring(12, 16)}',
    );
  }

  /// 文本是否看起来是通用房间码（用于输入框分流，不做完整校验）。
  static bool looksLike(String text) =>
      text.trim().toUpperCase().startsWith('U/');
}

/// 从 EasyTier peer 的 hostname 解析联机中心的 TCP 端口。
///
/// 规范：`scaffolding-mc-server-{port}`，port 为 1025–65535 的十进制整数。
/// 不符合返回 null（该 peer 不是联机中心）。
int? parseScaffoldingCenterPort(String hostname) {
  final raw = hostname.trim().toLowerCase();
  if (!raw.startsWith(kScaffoldingHostPrefix)) return null;
  final digits = raw.substring(kScaffoldingHostPrefix.length);
  if (digits.isEmpty || digits.length > 5) return null;
  if (!RegExp(r'^\d+$').hasMatch(digits)) return null;
  final port = int.tryParse(digits);
  if (port == null || port < kScaffoldingPortMin || port > kScaffoldingPortMax) {
    return null;
  }
  return port;
}

/// 从 peer 列表找出联机中心（有合法 hostname + 虚拟 IP）。
class ScaffoldingCenter {
  final String ipv4;
  final int port;
  final String hostname;

  const ScaffoldingCenter({
    required this.ipv4,
    required this.port,
    required this.hostname,
  });

  static ScaffoldingCenter? fromPeers(List<EasyTierPeerInfo> peers) {
    for (final p in peers) {
      final port = parseScaffoldingCenterPort(p.hostname);
      if (port != null && p.ipv4.isNotEmpty) {
        return ScaffoldingCenter(ipv4: p.ipv4, port: port, hostname: p.hostname);
      }
    }
    return null;
  }
}

/// Scaffolding 联机信息协议异常。
class ScaffoldingException implements Exception {
  final String message;

  /// 协议返回的状态码（32–64 为协议定义错误，255 为未知错误）。
  final int? status;

  const ScaffoldingException(this.message, {this.status});

  @override
  String toString() => message;
}

/// 联机中心 TCP 协议客户端。
///
/// 报文格式（大端序）：
/// - 请求：uint8 类型长度 + 类型串(ascii) + uint32 体长 + 请求体
/// - 响应：uint8 状态 + uint32 体长 + 响应体
///
/// 状态 0 为成功；[32,64) 为协议错误；255 为未知错误（体为 UTF8 详情）。
class ScaffoldingClient {
  ScaffoldingClient(
    this.host,
    this.port, {
    // 1.5 秒而不是 5 秒：虚拟网络内的 TCP 握手是几十毫秒级（实测 P2P 直连
    // 78 ms），5 秒只会让「房主的联机中心端口已失效」这种很常见的情况在界面
    // 上白等 5 秒才打出红字。失败本来就有房间码端口兜底，早失败早回退。
    this.timeout = const Duration(milliseconds: 1500),
  });

  final String host;
  final int port;
  final Duration timeout;

  /// 一次请求-响应往返。每次新建短连接，避免长连接的心跳/断线状态维护。
  ///
  /// Scaffolding 的联机信息协议本身是无状态查询，短连接符合规范且更稳。
  Future<_ScaffoldingResponse> _request(
    String type,
    List<int> body, {
    bool allowStatus = false,
  }) async {
    final typeBytes = utf8.encode(type);
    if (typeBytes.length > 255) {
      throw const ScaffoldingException('协议类型名过长');
    }
    final request = <int>[
      typeBytes.length,
      ...typeBytes,
      ..._be32(body.length),
      ...body,
    ];

    Socket? socket;
    try {
      socket = await Socket.connect(host, port, timeout: timeout);
      socket.add(request);
      // 一次订阅收完整响应：header 与 body 可能同一包到达，分两次 read
      // 会丢数据，这里用共享 buffer 累积到 5+bodyLen 字节。
      final bytes = await _readResponse(socket, timeout);
      final status = bytes[0];
      final bodyLen = _fromBe32(bytes, 1);
      final payload = bytes.sublist(5, 5 + bodyLen);
      if (status != 0 && !allowStatus) {
        final detail = status == 255
            ? utf8.decode(payload, allowMalformed: true)
            : '协议错误 $status';
        throw ScaffoldingException(detail, status: status);
      }
      return _ScaffoldingResponse(status: status, body: payload);
    } on SocketException catch (e) {
      throw ScaffoldingException('连接联机中心失败：$e');
    } finally {
      socket?.destroy();
    }
  }

  /// 测试联机中心是否存活：请求体原样返回。
  Future<bool> ping() async {
    const probe = <int>[1, 2, 3, 4];
    final r = await _request('c:ping', probe);
    if (r.body.length != probe.length) return false;
    for (var i = 0; i < probe.length; i++) {
      if (r.body[i] != probe[i]) return false;
    }
    return true;
  }

  /// 查询 Minecraft 服务器在联机中心上的端口。
  ///
  /// 状态 32 表示「服务器未启动」，此处转成可读错误。
  Future<int> serverPort() async {
    final r = await _request('c:server_port', const [], allowStatus: true);
    if (r.status == 32) {
      throw const ScaffoldingException('房主的游戏世界尚未启动', status: 32);
    }
    if (r.status != 0) {
      throw ScaffoldingException('查询游戏端口失败（状态 ${r.status}）',
          status: r.status);
    }
    if (r.body.length < 2) {
      throw const ScaffoldingException('游戏端口响应格式错误');
    }
    final port = (r.body[0] << 8) | r.body[1];
    if (port < 1 || port > 65535) {
      throw ScaffoldingException('游戏端口无效：$port');
    }
    return port;
  }

  /// 与联机中心协商协议列表（请求体为自身支持的协议，\0 分隔）。
  Future<List<String>> protocols([
    List<String> supported = kScaffoldingBaseProtocols,
  ]) async {
    final r = await _request(
      'c:protocols',
      utf8.encode(supported.join(kScaffoldingProtocolSeparator)),
    );
    if (r.body.isEmpty) return const [];
    return utf8
        .decode(r.body, allowMalformed: true)
        .split(kScaffoldingProtocolSeparator)
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
  }

  /// 获取玩家列表（含房主）。
  Future<List<ScaffoldingPlayer>> profiles() async {
    final r = await _request('c:player_profiles_list', const []);
    final data = jsonDecode(utf8.decode(r.body, allowMalformed: true));
    if (data is! List) return const [];
    return data.whereType<Map<String, dynamic>>().map((m) {
      final machineId = m['machine_id']?.toString() ?? '';
      return ScaffoldingPlayer(
        name: m['name']?.toString() ?? '',
        machineId: machineId,
        vendor: m['vendor']?.toString() ?? '',
        easytierId: m['easytier_id']?.toString(),
        isHost: m['kind']?.toString().toUpperCase() == 'HOST',
      );
    }).toList(growable: false);
  }

  /// 发送一次玩家心跳（规范每 5 秒一次）。
  ///
  /// [name] 玩家名、[machineId] 设备标识、[vendor] 客户端标识。
  /// 基础协议只需这三个字段，不协商 c:player_easytier_id 扩展。
  Future<void> playerPing({
    required String name,
    required String machineId,
    required String vendor,
  }) async {
    final body = utf8.encode(jsonEncode({
      'name': name,
      'machine_id': machineId,
      'vendor': vendor,
    }));
    await _request('c:player_ping', body);
  }

  static List<int> _be32(int value) => [
        (value >> 24) & 0xff,
        (value >> 16) & 0xff,
        (value >> 8) & 0xff,
        value & 0xff,
      ];

  static int _fromBe32(List<int> bytes, int offset) =>
      (bytes[offset] << 24) |
      (bytes[offset + 1] << 16) |
      (bytes[offset + 2] << 8) |
      bytes[offset + 3];

  /// 读取一个完整响应：5 字节头（状态+体长）+ 请求体。
  ///
  /// header 与 body 常在同一 TCP 包到达，必须一次订阅累积 buffer，
  /// 否则分两次读会把已到的数据丢掉。
  static Future<List<int>> _readResponse(Socket socket, Duration timeout) async {
    final buffer = <int>[];
    final completer = Completer<void>();
    StreamSubscription? sub;
    void maybeDone() {
      if (buffer.length < 5 || completer.isCompleted) return;
      final len = (buffer[1] << 24) |
          (buffer[2] << 16) |
          (buffer[3] << 8) |
          buffer[4];
      if (len < 0 || len > 1024 * 1024) {
        if (!completer.isCompleted) {
          completer.completeError(ScaffoldingException('响应体长度异常：$len'));
        }
        return;
      }
      if (buffer.length >= 5 + len) completer.complete();
    }

    sub = socket.listen(
      (chunk) {
        buffer.addAll(chunk);
        maybeDone();
      },
      onError: (Object e) {
        if (!completer.isCompleted) completer.completeError(e);
      },
      onDone: () {
        if (!completer.isCompleted) {
          completer.completeError(
            const ScaffoldingException('联机中心提前断开连接'),
          );
        }
      },
    );
    try {
      await completer.future.timeout(timeout, onTimeout: () {
        throw ScaffoldingException('联机中心响应超时（${timeout.inSeconds}s）');
      });
    } finally {
      await sub.cancel();
    }
    final len = (buffer[1] << 24) |
        (buffer[2] << 16) |
        (buffer[3] << 8) |
        buffer[4];
    return buffer.sublist(0, 5 + len);
  }
}

class _ScaffoldingResponse {
  final int status;
  final List<int> body;

  const _ScaffoldingResponse({required this.status, required this.body});
}

/// Scaffolding 基础协议名（联机中心必须全部实现）。
const List<String> kScaffoldingBaseProtocols = [
  'c:ping',
  'c:protocols',
  'c:server_port',
  'c:player_ping',
  'c:player_profiles_list',
];

/// 一个联机成员（玩家列表条目）。
class ScaffoldingPlayer {
  final String name;
  final String machineId;
  final String vendor;
  final String? easytierId;
  final bool isHost;
  DateTime lastSeen;

  ScaffoldingPlayer({
    required this.name,
    required this.machineId,
    required this.vendor,
    this.easytierId,
    required this.isHost,
    DateTime? lastSeen,
  }) : lastSeen = lastSeen ?? DateTime.now();

  Map<String, dynamic> toJson() => {
        'name': name,
        'machine_id': machineId,
        'vendor': vendor,
        if (easytierId != null) 'easytier_id': easytierId,
        'kind': isHost ? 'HOST' : 'GUEST',
      };
}

/// 本机作为 Scaffolding 联机中心的 TCP 服务端。
///
/// 房主建好 EasyTier 网络并启动游戏后开启，向加入同一网络的
/// 陶瓦 / HMCL / PCL CE 客户端提供游戏端口与玩家列表。
/// 协议与客户端共用同一套报文格式，不依赖陶瓦二进制。
class ScaffoldingServer {
  ScaffoldingServer({
    required this.hostName,
    this.vendor = 'mc-workshop',
  });

  /// 房主显示名（写入玩家列表的 HOST 条目）。
  final String hostName;
  final String vendor;

  ServerSocket? _socket;
  int? _gamePort;

  /// 当前游戏端口；null 表示房主游戏世界还没开放局域网。
  int? get gamePort => _gamePort;

  bool get isRunning => _socket != null;

  /// 玩家列表：machine_id → 玩家（房主 + 最近心跳的房客）。
  final Map<String, ScaffoldingPlayer> _players = {};

  /// 启动监听。[port] 为 0 时由系统分配，用 [boundPort] 读取实际端口。
  Future<int> start({int port = 0, String host = '0.0.0.0'}) async {
    if (_socket != null) return _socket!.port;
    final socket = await ServerSocket.bind(InternetAddress(host), port);
    _socket = socket;
    _players.clear();
    // 房主条目始终存在，机器 id 用固定值避免与房客冲突。
    _players['mc-workshop-host'] = ScaffoldingPlayer(
      name: hostName,
      machineId: 'mc-workshop-host',
      vendor: vendor,
      isHost: true,
    );
    socket.listen(_onConnection);
    return socket.port;
  }

  int get boundPort {
    final s = _socket;
    if (s == null) throw const ScaffoldingException('联机中心尚未启动');
    return s.port;
  }

  /// 游戏端口变化后调用（房主在游戏里「对局域网开放」拿到端口）。
  void setGamePort(int? port) {
    _gamePort = port;
  }

  Future<void> stop() async {
    final s = _socket;
    _socket = null;
    _gamePort = null;
    _players.clear();
    await s?.close();
  }

  void _onConnection(Socket socket) {
    final buffer = <int>[];
    socket.listen(
      (chunk) {
        buffer.addAll(chunk);
        // 短连接一次只发一条请求；头部至少 5 字节。
        while (buffer.length >= 5) {
          final typeLen = buffer[0];
          if (typeLen == 0 || buffer.length < 1 + typeLen + 4) break;
          final bodyLenOffset = 1 + typeLen;
          final bodyLen = (buffer[bodyLenOffset] << 24) |
              (buffer[bodyLenOffset + 1] << 16) |
              (buffer[bodyLenOffset + 2] << 8) |
              buffer[bodyLenOffset + 3];
          final bodyStart = bodyLenOffset + 4;
          if (buffer.length < bodyStart + bodyLen) break;
          final type = utf8.decode(
            buffer.sublist(1, 1 + typeLen),
            allowMalformed: true,
          );
          final body = buffer.sublist(bodyStart, bodyStart + bodyLen);
          buffer.removeRange(0, bodyStart + bodyLen);
          socket.add(_handle(type, body));
        }
      },
      onError: (_) {},
      onDone: () {},
      cancelOnError: false,
    );
  }

  /// 处理一条请求，返回完整响应（状态+体长+体）。
  List<int> _handle(String type, List<int> body) {
    final responseBody = <int>[];
    var status = 0;
    switch (type) {
      case 'c:ping':
        responseBody.addAll(body);
      case 'c:protocols':
        responseBody.addAll(
          utf8.encode(kScaffoldingBaseProtocols.join(kScaffoldingProtocolSeparator)),
        );
      case 'c:server_port':
        final port = _gamePort;
        if (port == null) {
          status = 32; // 服务器未启动
        } else {
          responseBody.addAll([(port >> 8) & 0xff, port & 0xff]);
        }
      case 'c:player_ping':
        _recordPlayer(body);
      case 'c:player_profiles_list':
        responseBody.addAll(utf8.encode(jsonEncode(
          _players.values.map((p) => p.toJson()).toList(),
        )));
      default:
        status = 255;
        responseBody.addAll(utf8.encode('unsupported protocol: $type'));
    }
    return [
      status,
      (responseBody.length >> 24) & 0xff,
      (responseBody.length >> 16) & 0xff,
      (responseBody.length >> 8) & 0xff,
      responseBody.length & 0xff,
      ...responseBody,
    ];
  }

  void _recordPlayer(List<int> body) {
    Map<String, dynamic> m;
    try {
      m = jsonDecode(utf8.decode(body, allowMalformed: true))
          as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    final machineId = m['machine_id']?.toString() ?? '';
    if (machineId.isEmpty || machineId == 'mc-workshop-host') return;
    final existing = _players[machineId];
    if (existing != null) {
      existing.lastSeen = DateTime.now();
      return;
    }
    _players[machineId] = ScaffoldingPlayer(
      name: m['name']?.toString() ?? '玩家',
      machineId: machineId,
      vendor: m['vendor']?.toString() ?? '',
      easytierId: m['easytier_id']?.toString(),
      isHost: false,
    );
  }

  /// 读取当前玩家列表快照（供 UI 展示）。
  List<ScaffoldingPlayer> get players =>
      _players.values.map((p) => p).toList(growable: false);
}
