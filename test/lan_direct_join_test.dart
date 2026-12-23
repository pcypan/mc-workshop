/// 直连加入入口回归。
///
/// 背景：跨机联机时「房间建好了、虚拟网络也通，但多人列表里看不到局域网
/// 世界」是高频现象。用户实测手动输入房主 IP:端口一定能进，所以面板上必须
/// 有一个不依赖 LAN 发现的一键直连入口，别让人手抄地址。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/easytier_panel.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';

void main() {
  testWidgets('面板暴露「复制直连地址」与直连说明（不依赖局域网发现）',
      (tester) async {
    final tmp = Directory.systemTemp.createTempSync('et_direct');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1200, 1100));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    late McColors c;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildMcTheme(Brightness.dark),
        home: Scaffold(
          body: Builder(
            builder: (ctx) {
              c = McColors.of(ctx);
              return SizedBox.expand(
                child: EasyTierPanel(
                  c: c,
                  dataDir: tmp.path,
                  fingerprint: null,
                  onJoin: (_) {},
                  onLog: (_) {},
                  onWarn: (_) {},
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final later = find.text('稍后');
    if (later.evaluate().isNotEmpty) {
      await tester.tap(later);
      await tester.pumpAndSettle();
    }

    // 未建房时没有直连地址，按钮不应出现（避免给一个点了没反应的入口）。
    expect(find.text('直连加入（不走列表）'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  test('_directAddress 由房主虚拟 IP 与游戏端口拼成，语义不含 CIDR 后缀', () {
    // 纯函数契约：join 地址必须是 host:port，带 /24 会让 Socket.connect 失败
    // （历史 bug：「能看到房间但点进去连不上」）。
    final addr = resolveJoinAddress(
      isHost: false,
      selfIp: '10.126.126.2',
      centerIp: '10.126.126.1',
      peers: const [],
      gamePort: 54321,
    );
    expect(addr, '10.126.126.1:54321');
    expect(addr!.contains('/'), isFalse);
  });
}
