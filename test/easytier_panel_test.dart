/// 一键联机面板的渲染回归。widget binding 会拦截 HttpClient，
/// 单独成文件避免和真实网络测试混用。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/easytier_panel.dart';
import 'package:mc_localizer_flutter/launcher/multiplayer.dart';
import 'package:mc_localizer_flutter/multiplayer_panel.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';

/// 面板打开时会弹「安装联机组件」引导（测试环境的临时目录必然没有组件）。
/// 只测渲染与交互的用例先把它关掉，否则模态遮罩会吃掉后续点击和拖拽。
Future<void> _dismissInstallPrompt(WidgetTester tester) async {
  final later = find.text('稍后');
  if (later.evaluate().isEmpty) return;
  await tester.tap(later);
  await tester.pumpAndSettle();
}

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
    await _dismissInstallPrompt(tester);

    expect(find.textContaining('一键联机'), findsOneWidget);
    expect(find.text('创建房间'), findsOneWidget);
    expect(find.text('加入房间'), findsOneWidget);
    expect(find.textContaining('组件未就绪'), findsOneWidget);
    // 联机页常驻告知：离线皮肤/披风不可用，静默用默认皮肤（不弹窗）。
    expect(find.textContaining('无法使用离线皮肤和披风'), findsOneWidget);
    // 地址方案切换：默认自动，四种方案可选。
    expect(find.text('地址方案'), findsOneWidget);
    expect(find.text('自动'), findsOneWidget);
    expect(find.text('ET 映射'), findsOneWidget);
    expect(find.text('内置代理'), findsOneWidget);
    expect(find.text('仅 LAN'), findsOneWidget);
    // UDP 广播中继开关默认存在且为关闭态。
    expect(find.textContaining('EasyTier 广播中继'), findsOneWidget);
    expect(find.text('开启'), findsNWidgets(2)); // 广播中继 + 共享中继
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
    await _dismissInstallPrompt(tester);

    expect(find.textContaining('共享中继节点'), findsOneWidget);
    // 两个开关：广播中继在前、共享中继在后。这里操作共享中继的那个。
    expect(find.text('开启'), findsNWidgets(2));
    await tester.tap(find.text('开启').last);
    await tester.pumpAndSettle();
    await _dismissInstallPrompt(tester);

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
    await _dismissInstallPrompt(tester);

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
    await _dismissInstallPrompt(tester);

    expect(find.text('服务器列表'), findsOneWidget);
    await tester.tap(find.text('异地房间'));
    await tester.pumpAndSettle();
    expect(find.text('一键联机（虚拟局域网）'), findsOneWidget);
    await tester.tap(find.text('同一局域网'));
    await tester.pumpAndSettle();
    // ListView 只构建视口内的子节点；地址方案区块增高后，下面的面板在
    // 视口外，需先滚动进来再断言（不是功能缺失）。
    await tester.drag(find.byType(ListView).first, const Offset(0, -900));
    await tester.pumpAndSettle();
    expect(find.text('内网穿透工具'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
