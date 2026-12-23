/// 资源搜索"不打断输入"回归：
/// 1. 搜索进行中输入框必须保持可编辑（不再 enabled:!_busy 吞输入/丢焦点）。
/// 2. 搜索期间输入的新词不会被吞，搜索结束后自动补搜最新关键词。
///
/// 用注入的假 HTTP client 让搜索挂起，稳定制造 _busy=true 窗口。
library;

import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mc_localizer_flutter/core/http_client.dart';
import 'package:mc_localizer_flutter/download_center_panel.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';

Future<void> _pumpPanel(WidgetTester tester) async {
  final tmp = Directory.systemTemp.createTempSync('dc_no_interrupt');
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

void main() {
  setUp(() => resetHttpClientFactory());
  tearDown(() => resetHttpClientFactory());

  testWidgets('搜索进行中输入框仍可编辑，输入的词被保留', (tester) async {
    // 假 client 用可控 completer 挂起搜索 → 稳定制造 _busy=true 窗口。
    // 统计调用次数：第一次搜索 1 次，期间输入新词后应补搜再 1 次。
    final completer = Completer<http.Response>();
    var callCount = 0;
    setHttpClientFactoryForTesting(
      () => MockClient((_) {
        callCount++;
        return completer.future;
      }),
    );
    addTearDown(() {
      if (!completer.isCompleted) completer.completeError('teardown');
      resetHttpClientFactory();
    });

    await _pumpPanel(tester);
    final field = find.byType(TextField).first;

    await tester.enterText(field, 'jei');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump(const Duration(milliseconds: 100));

    // 搜索已挂起（状态栏出现「搜索 jei…」），_busy=true。
    expect(
      find.textContaining('搜索 jei').evaluate().isNotEmpty,
      isTrue,
      reason: '回车应已发起搜索并挂起',
    );
    // 关键断言：搜索进行中，输入框依然 enabled。
    final tf = tester.widget<TextField>(field);
    expect(tf.enabled, isNot(false),
        reason: '搜索期间不能禁用输入框，否则丢焦点、吞输入');

    // 忙时继续输入——文字应进入输入框（不被吞），并标记待补搜。
    await tester.enterText(field, 'jei extra');
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.widget<TextField>(field).controller!.text, 'jei extra',
        reason: '搜索期间输入的新词必须留在输入框里');

    // 放行第一次搜索，让其收尾；期间输入的新词应触发补搜（再次进入搜索态）。
    completer.complete(
      http.Response('{"hits":[]}', 200,
          headers: {'content-type': 'application/json'}),
    );
    await tester.pump(const Duration(milliseconds: 100));
    // 补搜的 450ms 防抖到点后应再次发起 → mock client 被二次调用。
    await tester.pump(const Duration(milliseconds: 500));
    expect(callCount, greaterThanOrEqualTo(2),
        reason: '搜索结束后应自动补搜期间输入的最新关键词（client 至少被调用 2 次）');

    // 收尾：让补搜请求也返回，避免 pending timer / 挂起 future。
    await tester.pumpAndSettle();
  });
}
