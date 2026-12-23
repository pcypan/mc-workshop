/// 一键联机「使用流程」卡：默认展开、可收起并落盘标记、二次进入自动收起。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/easytier_panel.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';

void main() {
  late Directory tmp;
  late McColors c;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('et_flow_guide');
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<void> pumpPanel(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 1400));
    addTearDown(() => tester.binding.setSurfaceSize(null));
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
    // 组件缺失时面板会先弹「安装联机组件」；本文件只测流程卡，先关掉它，
    // 避免模态遮罩挡住后面的点击。
    final later = find.text('稍后');
    if (later.evaluate().isNotEmpty) {
      await tester.tap(later);
      await tester.pumpAndSettle();
    }
  }

  testWidgets('首次进入默认展开，房主与房客各三步都在', (tester) async {
    await pumpPanel(tester);

    expect(find.text('使用流程'), findsOneWidget);
    expect(find.textContaining('我是房主'), findsOneWidget);
    expect(find.textContaining('我是房客'), findsOneWidget);
    expect(find.textContaining('对局域网开放'), findsWidgets);
    expect(find.textContaining('房间码'), findsWidgets);
    expect(find.text('收起流程'), findsOneWidget,
        reason: '展开态应给「收起流程」而不是「展开流程」');
  });

  testWidgets('点收起后折叠，并写入已读标记', (tester) async {
    await pumpPanel(tester);
    expect(find.textContaining('我是房主'), findsOneWidget);

    await tester.tap(find.byKey(const Key('mp_flow_toggle')));
    await tester.pumpAndSettle();

    expect(find.textContaining('我是房主'), findsNothing,
        reason: '收起后步骤内容应隐藏');
    expect(find.text('展开流程'), findsOneWidget);
    expect(File('${tmp.path}${Platform.pathSeparator}mp_flow_seen').existsSync(),
        isTrue, reason: '收起即视为看过，下次进来不再打扰');
  });

  testWidgets('已有已读标记时默认收起，仍可手动展开', (tester) async {
    File('${tmp.path}${Platform.pathSeparator}mp_flow_seen')
        .writeAsStringSync('1');
    await pumpPanel(tester);

    expect(find.textContaining('我是房主'), findsNothing,
        reason: '看过一次的老用户不该每次被流程卡挡住');
    expect(find.text('展开流程'), findsOneWidget);

    await tester.tap(find.byKey(const Key('mp_flow_toggle')));
    await tester.pumpAndSettle();
    expect(find.textContaining('我是房主'), findsOneWidget,
        reason: '仍要能随时翻出来看');
  });
}
