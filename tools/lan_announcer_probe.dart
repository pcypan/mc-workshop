/// 广播链路实测探针（真实 socket，不是 mock）。
///
/// 验证两件生产环境必须成立的事：
/// 1. `LanWorldAnnouncer` 钉住物理网卡后，本机在 4445 上的组播监听能收到
///    它发的包，且 AD 端口 = 本机代理端口（这正是 MC 客户端看到的形态）；
/// 2. 代理端口确实能把 TCP 流量转到「房主」。
///
/// 用法：dart run tools/lan_announcer_probe.dart
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:mc_localizer_flutter/core/lan_announcer.dart';

Future<void> main() async {
  final ifaces = await NetworkInterface.list(type: InternetAddressType.IPv4);
  final all = ifaces.expand((n) => n.addresses).map((a) => a.address).toList();
  final picked = pickLanInterfaceIpv4(all);
  print('本机 IPv4: $all');
  print('选中出卡: $picked');

  // 假「房主」：echo 服务端，模拟 MC 服务端端口。
  final host = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
  host.listen((s) {
    s.listen((d) {
      s.add(d);
    });
  });

  final received = <({String motd, int port, String src})>[];
  RawDatagramSocket? listener;
  try {
    listener = await RawDatagramSocket.bind(InternetAddress.anyIPv4, kLanMulticastPort);
    listener.joinMulticast(InternetAddress(kLanMulticastAddress));
    listener.listen((e) {
      if (e != RawSocketEvent.read) return;
      final dg = listener!.receive();
      if (dg == null) return;
      final p = decodeLanAnnouncement(dg.data);
      if (p == null) return;
      received.add((motd: p.motd, port: p.port, src: dg.address.address));
    });
  } catch (e) {
    print('监听 4445 失败（可能被 MC 占用）: $e');
  }

  final announcer = LanWorldAnnouncer(
    motd: '探针世界',
    targetHost: '127.0.0.1',
    targetPort: host.port,
    interval: const Duration(milliseconds: 300),
    multicastInterface: picked,
  );
  final proxyPort = await announcer.start();
  print('代理端口: $proxyPort');
  await Future<void>.delayed(const Duration(milliseconds: 1200));

  // 1. 广播是否被收到
  final mine = received.where((r) => r.port == proxyPort).toList();
  print('收到广播 ${received.length} 包，其中指向本机代理端口的 ${mine.length} 包');
  if (mine.isNotEmpty) {
    print('  样例: motd=${mine.first.motd} AD=${mine.first.port} 源=${mine.first.src}');
  }

  // 2. 代理是否能把 TCP 转到房主
  var echoOk = false;
  try {
    final c = await Socket.connect(InternetAddress.loopbackIPv4, proxyPort,
        timeout: const Duration(seconds: 2));
    c.add(utf8.encode('probe'));
    final back = await c.first.timeout(const Duration(seconds: 2));
    echoOk = String.fromCharCodes(back) == 'probe';
    c.destroy();
  } catch (e) {
    print('代理连接失败: $e');
  }
  print('代理回显: ${echoOk ? '通过' : '失败'}');

  await announcer.stop();
  await host.close();
  listener?.close();

  final ok = mine.isNotEmpty && echoOk;
  print(ok ? '\n结论：广播+代理链路正常' : '\n结论：链路仍有断点（见上）');
  exit(ok ? 0 : 1);
}
