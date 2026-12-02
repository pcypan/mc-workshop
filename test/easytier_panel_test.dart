/// 一键联机面板的渲染回归。widget binding 会拦截 HttpClient，
/// 单独成文件避免和真实网络测试混用。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/easytier_panel.dart';
import 'package:mc_localizer_flutter/launcher/multiplayer.dart';
import 'package:mc_localizer_flutter/multiplayer_panel.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';

void main() {
  testWidgets('EasyTier 面板渲染：未安装时显示自动下载提示和双入口',
      (tester) async {
    final tmp = Directory.systemTemp.createTempSync('et_ui');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1200, 1000));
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
                  fingerprint: MpFingerprint(
                    mcVersion: '1.20.1',
                    loader: 'Forge',
                    modCount: 12,
                    hash: 'abcdef1234567890',
                    modNames: const ['mod-a.jar', 'mod-b.jar'],
                  ),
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

    expect(find.textContaining('一键联机'), findsOneWidget);
    expect(find.text('创建房间'), findsOneWidget);
    expect(find.text('加入房间'), findsOneWidget);
    expect(find.textContaining('组件未就绪'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('中继贡献开关可开关并可展开设置', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('et_relay_ui');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1200, 1000));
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

    expect(find.textContaining('共享中继节点'), findsOneWidget);
    expect(find.text('开启'), findsOneWidget);
    await tester.tap(find.text('开启'));
    await tester.pumpAndSettle();

    expect(find.text('关闭'), findsOneWidget);
    expect(find.text('设置'), findsOneWidget);
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    expect(find.text('收起'), findsOneWidget);
    expect(find.byType(TextField), findsNWidgets(4));
    expect(tester.takeException(), isNull);
  });

  testWidgets('房间码输入框同时提示工坊码与通用码', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('et_hint');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1200, 1000));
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

    expect(
      find.textContaining('ET1. 工坊码或 U/ 通用房间码'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('已有指纹时联机页整体渲染仍正常', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('mp_et_ui');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1200, 1000));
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
                  dataDir: tmp.path,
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

    expect(find.text('一键联机（虚拟局域网）'), findsOneWidget);
    expect(find.text('服务器列表'), findsOneWidget);
    expect(find.text('内网穿透工具'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
