/// 房客点「局域网世界」后连接失败时，代理要把真实原因交给 UI。
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/lan_announcer.dart';

void main() {
  test('代理连不上房主时把原因交给 onError，且最多报 3 次', () async {
    // 192.0.2.1 是 TEST-NET-1 保留地址，正常机器上不可达；配合极短超时
    // 让失败可控，不依赖「哪个端口没人监听」这种环境相关前提。
    final errors = <String>[];
    final announcer = LanWorldAnnouncer(
      motd: '测试世界',
      targetHost: '192.0.2.1',
      targetPort: 25565,
      interval: const Duration(milliseconds: 100),
      connectTimeout: const Duration(milliseconds: 300),
      onError: errors.add,
    );
    final localPort = await announcer.start();
    try {
      for (var i = 0; i < 5; i++) {
        final c = await Socket.connect(InternetAddress.loopbackIPv4, localPort);
        // 先别立刻断：accept 与上游 connect 都是异步的。
        await Future<void>.delayed(const Duration(milliseconds: 400));
        c.destroy();
      }
      expect(errors, isNotEmpty);
      expect(errors.first, contains('连不上房主'));
      // 多人列表反复连会不断重连，日志不能被刷满。
      expect(errors.length, lessThanOrEqualTo(3));
    } finally {
      await announcer.stop();
    }
  });
}
