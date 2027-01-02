/// EasyTier 公共节点池与健康探测。
///
/// 职责边界：
/// - 维护一组带来源/层级标注的候选节点（扩充 + 定期更新只改这里）
/// - 启动组网前按当前网络实测节点可达性并排序，避免某个域名故障拖垮联机
///
/// 设计取舍：探测结果只做「降权」不做「删除」。EasyTier core 对多个 -p 是
/// 并行尝试的，多带一个暂时不通的节点代价很小；但如果误删一个实际可用的
/// 节点（TCP 探测不通不代表 UDP 不通、DNS 抖动、防火墙临时拒绝），联机就
/// 直接失败了。所以可达的排前面、不可达的排后面，全部交给 core 自己判断。
library;

import 'dart:async';
import 'dart:io';

/// 节点来源层级。数字越小优先级越高（同延迟时作为排序依据）。
enum EasyTierNodeTier {
  /// EasyTier 官方 README 明确列出的共享节点。
  official,

  /// 陶瓦 / PCL 等同类启动器实测可用的节点。
  verified,

  /// 社区资料提及但未进官方 README，需运行时探测确认。
  community,
}

/// 池中的一个候选节点。
class EasyTierNode {
  final String address;
  final EasyTierNodeTier tier;

  /// 来源说明与实测记录，便于发版前复核。
  final String note;

  const EasyTierNode({
    required this.address,
    required this.tier,
    required this.note,
  });
}

/// 内置节点池。
///
/// 维护规则：
/// 1. 新增节点必须有可核实来源（官方 README / 同类启动器实测 / 社区资料）；
/// 2. 每次发版前跑 `tool/probe_easytier_nodes.dart` 实测一遍，长期不通的
///    降级到 [EasyTierNodeTier.community] 或移除；
/// 3. 运行时还会按用户当前网络再探测一次，所以这里保留候选是安全的。
const List<EasyTierNode> kEasyTierNodePool = [
  EasyTierNode(
    address: 'tcp://public.easytier.cn:11010',
    tier: EasyTierNodeTier.official,
    note: '官方 README 主共享节点；2026-12 本机 DNS/连通异常',
  ),
  EasyTierNode(
    address: 'udp://public.easytier.cn:11010',
    tier: EasyTierNodeTier.official,
    note: '官方 README「连接多个共享节点」示例；域名故障时同上',
  ),
  EasyTierNode(
    address: 'tcp://183.66.27.22:39409',
    tier: EasyTierNodeTier.verified,
    note: '陶瓦 / PCL Proto 实测可用；2026-12 本机 TCP 66ms（仅当牵线节点，双方对称 NAT 时不中转数据）',
  ),
  EasyTierNode(
    address: 'udp://et.basd1.de:11010',
    tier: EasyTierNodeTier.verified,
    note: '2027-01 社区公共节点监控：枣庄 BGP / 可中转，本机 UDP 直连成功；双方对称 NAT 打洞失败时由它中继数据',
  ),
  EasyTierNode(
    address: 'tcp://public.easytier.top:11010',
    tier: EasyTierNodeTier.community,
    note: '社区资料提及的官方备用域名；2026-12 本机 TCP 超时，留作异地兜底',
  ),
];

/// 默认节点列表（保持 const，供 RoomCode 默认参数使用）。
///
/// 与 [kEasyTierNodePool] 手工保持一致——Dart 默认参数要求编译期常量，
/// 无法从池子派生。改池子时记得同步这里。
const List<String> kEasyTierDefaultNodes = [
  'tcp://public.easytier.cn:11010',
  'udp://public.easytier.cn:11010',
  'tcp://183.66.27.22:39409',
  'udp://et.basd1.de:11010',
  'tcp://public.easytier.top:11010',
];

/// 单个节点探测超时。跨网 TCP 握手通常 < 300ms，1 秒足够区分通/不通。
const Duration kNodeProbeTimeout = Duration(seconds: 1);

/// 探测成功缓存有效期。一次联机会话内不重复探测。
const Duration kNodeProbeTtl = Duration(minutes: 5);

/// 探测失败的缓存有效期：比成功短，让临时故障能较快恢复。
const Duration kNodeProbeFailTtl = Duration(seconds: 30);

class _NodeHealth {
  /// null 表示上次探测不通。
  final int? latencyMs;
  final DateTime checkedAt;

  const _NodeHealth(this.latencyMs, this.checkedAt);

  bool get fresh =>
      DateTime.now().difference(checkedAt) <
      (latencyMs == null ? kNodeProbeFailTtl : kNodeProbeTtl);
}

/// 进程内探测缓存。按节点地址索引，跨房间复用。
final Map<String, _NodeHealth> _probeCache = {};

/// 仅供测试清空缓存，避免用例之间串扰。
void clearEasyTierNodeProbeCache() => _probeCache.clear();

/// 探测单个节点是否可达，返回 TCP 握手延迟（毫秒）；不可达返回 null。
///
/// 对 `udp://` 节点同样探测其 host:port 的 TCP 连通性——EasyTier 官方节点
/// tcp/udp 同端口开放，TCP 可达性可作为「主机可达」的启发式判据。探测只
/// 用于排序，不会删除节点，所以判错的代价很低。
Future<int?> probeEasyTierNode(
  String address, [
  Duration timeout = kNodeProbeTimeout,
]) async {
  final uri = Uri.tryParse(address);
  if (uri == null || uri.host.isEmpty || uri.port == 0) return null;
  final sw = Stopwatch()..start();
  Socket? socket;
  try {
    // 外层再包一层 timeout：DNS 解析卡住时 Socket.connect 的内置 timeout
    // 不一定生效，外层兜底保证不会拖住启动流程。
    socket = await Socket.connect(uri.host, uri.port, timeout: timeout).timeout(
      timeout + const Duration(milliseconds: 300),
    );
    sw.stop();
    return sw.elapsedMilliseconds;
  } catch (_) {
    return null;
  } finally {
    socket?.destroy();
  }
}

int _tierRank(String address) {
  for (final node in kEasyTierNodePool) {
    if (node.address == address) return node.tier.index;
  }
  // 自定义节点（如房主中继端点）不在池里，按最低层级处理。
  return EasyTierNodeTier.values.length;
}

/// 可注入的探测函数，便于测试排序/缓存逻辑而不依赖真实网络。
typedef EasyTierNodeProbe = Future<int?> Function(
  String address,
  Duration timeout,
);

/// 并发探测候选节点并排序：可达优先、延迟升序、同延迟按来源层级。
///
/// - [pinFirst] 为 true 时第一个节点强制留在首位（房主中继端点，优先级最高），
///   且不参与探测，避免自建节点的 TCP 探测方式不匹配被误降权。
/// - 不可达节点不删除，降到末尾保留给 core 自行尝试。
/// - 探测结果带 TTL 缓存；传 [useCache: false] 可强制重探。
/// - [probe] 仅用于测试注入，生产走 [probeEasyTierNode]。
Future<List<String>> sortEasyTierNodesByHealth(
  List<String> candidates, {
  bool pinFirst = false,
  Duration timeout = kNodeProbeTimeout,
  bool useCache = true,
  EasyTierNodeProbe? probe,
}) async {
  // 去重且保序，去掉空白项。
  final unique = <String>[];
  for (final candidate in candidates) {
    final value = candidate.trim();
    if (value.isEmpty || unique.contains(value)) continue;
    unique.add(value);
  }
  if (unique.isEmpty) return const <String>[];

  final pinned = pinFirst ? unique.first : null;
  final rest = pinned == null ? unique : unique.skip(1).toList();
  // 显式标注为 EasyTierNodeProbe：若这里省略类型，probeEasyTierNode 的
  // 可选位置参数签名与 typedef 的推断会退化成宽松 Function，静态检查放过，
  // 运行时再把 Duration 当命名参数传就会抛 NoSuchMethodError。
  final EasyTierNodeProbe probeFn = probe ?? probeEasyTierNode;

  final latency = <String, int?>{};
  await Future.wait(rest.map((address) async {
    final cached = useCache ? _probeCache[address] : null;
    if (cached != null && cached.fresh) {
      latency[address] = cached.latencyMs;
      return;
    }
    final ms = await probeFn(address, timeout);
    latency[address] = ms;
    if (useCache) {
      _probeCache[address] = _NodeHealth(ms, DateTime.now());
    }
  }));

  final reachable = <String>[];
  final unreachable = <String>[];
  for (final address in rest) {
    final ms = latency[address];
    if (ms == null) {
      unreachable.add(address);
    } else {
      reachable.add(address);
    }
  }

  reachable.sort((a, b) {
    final byLatency = latency[a]!.compareTo(latency[b]!);
    return byLatency != 0 ? byLatency : _tierRank(a).compareTo(_tierRank(b));
  });
  unreachable.sort((a, b) => _tierRank(a).compareTo(_tierRank(b)));

  return [
    ?pinned,
    ...reachable,
    ...unreachable,
  ];
}
