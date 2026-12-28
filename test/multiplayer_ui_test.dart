/// 联机页 UI 渲染回归。独立文件：widget binding 会拦截 HttpClient，
/// 不能和真实网络/纯 Dart 测试放在同一个文件里。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/multiplayer.dart';
import 'package:mc_localizer_flutter/multiplayer_panel.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';

void main() {
  testWidgets('联机页渲染无布局异常', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('mp_ui');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1200, 900));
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
                child: MultiplayerPanel(
                  c: c,
                  store: MpServerStore.load(tmp.path),
                  instance: null,
                  modsDir: '${tmp.path}${Platform.pathSeparator}mods',
                  gameVersion: '1.21.1',
                  offlineNickname: 'Steve',
                  hasInstance: false,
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
    expect(find.text('服务器列表'), findsOneWidget);
    // 顶部离线账号限制提示
    expect(find.textContaining('只能加入'), findsOneWidget);
    expect(find.text('局域网联机助手'), findsNothing);
    await tester.tap(find.text('同一局域网'));
    await tester.pumpAndSettle();
    expect(find.text('局域网联机助手'), findsOneWidget);
    expect(find.text('内网穿透工具'), findsOneWidget);
    expect(find.text('服务器列表'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
