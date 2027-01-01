/// 下载中心搜索防抖回归：验证打字停顿 450ms 后才自动搜索，
/// 以及回车立即搜索不被防抖延后。
/// 网络由 widget binding 的 HttpClient 拦截，搜索会快速失败但不影响断言。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/download_center_panel.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';

Future<void> _pumpPanel(WidgetTester tester) async {
  final tmp = Directory.systemTemp.createTempSync('dc_debounce');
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
              child: DownloadCenterPanel(
                c: c,
                mcDir: tmp.path,
                modsDir: '${tmp.path}${Platform.pathSeparator}mods',
                gameVersion: '1.21.1',
                loader: 'forge',
                onLog: (_) {},
                onWarn: (_) {},
                onInstalled: () {},
                browseOnStart: false, // 离线渲染：不自动拉热门
              ),
            );
          },
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

bool _searchStarted(WidgetTester tester) =>
    find.textContaining('搜索 jei').evaluate().isNotEmpty ||
    find.textContaining('搜索失败').evaluate().isNotEmpty;

void main() {
  testWidgets('输入后 450ms 内不搜索，超过后自动搜索', (tester) async {
    await _pumpPanel(tester);
    final field = find.byType(TextField).first;
    expect(field, findsOneWidget);

    await tester.enterText(field, 'jei');
    // 只推进 200ms：尚未到 450ms，不应触发搜索（状态栏还是空的）。
    await tester.pump(const Duration(milliseconds: 200));
    expect(_searchStarted(tester), isFalse);

    // 再推进 300ms：累计 500ms，防抖触发，出现搜索状态。
    await tester.pump(const Duration(milliseconds: 300));
    expect(_searchStarted(tester), isTrue, reason: '停顿超过 450ms 后应自动发起搜索');
    // 让 CurseForge Key 池的 250ms 节流定时器在测试结束前跑完，避免 CI 负载下
    // 留下 pending timer 把后续用例误判成失败。
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('回车立即搜索，不等防抖', (tester) async {
    await _pumpPanel(tester);
    final field = find.byType(TextField).first;
    await tester.enterText(field, 'jei');
    // 立刻回车：不应等 450ms。
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump(const Duration(milliseconds: 50));
    expect(_searchStarted(tester), isTrue, reason: '回车应立即触发搜索');
    // 搜索会经过 CurseForge Key 池节流（最长 250ms）；推进到定时器结束，
    // 否则测试框架会因 _verifyInvariants 的 !timersPending 断言失败。
    await tester.pump(const Duration(seconds: 1));
  });

  testWidgets('连续输入重置定时器，最后一次才生效', (tester) async {
    await _pumpPanel(tester);
    final field = find.byType(TextField).first;
    await tester.enterText(field, 'j');
    await tester.pump(const Duration(milliseconds: 150));
    await tester.enterText(field, 'je');
    await tester.pump(const Duration(milliseconds: 150));
    await tester.enterText(field, 'jei');
    // 每次输入都重置定时器；总时长已过 300ms 但最后一次输入才刚发生。
    await tester.pump(const Duration(milliseconds: 150));
    expect(_searchStarted(tester), isFalse, reason: '距最后一次输入仅 150ms，不应提前搜索');
  });
}
