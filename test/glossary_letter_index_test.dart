// 术语表字母索引（通讯录式分块跳转）回归：
// 英文升/降序显示索引、点字母跳到分组首行、非字母排序隐藏索引、
// 搜索后索引随结果更新、矮窗口索引栏不溢出。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/core/glossary_audit.dart';
import 'package:mc_localizer_flutter/glossary_tab.dart';

AppConfig _cfg({String sort = 'enAsc'}) {
  final cfg = AppConfig(dataDir: '.');
  cfg.glossarySort = sort;
  // A 组 120 条 + T 组 120 条，足够超过一屏，点击 T 才会真正滚动。
  cfg.glossary = {
    for (var i = 0; i < 120; i++) 'Alpha term $i': '甲译文 $i',
    for (var i = 0; i < 120; i++) 'Term number $i': '乙译文 $i',
  };
  return cfg;
}

/// 有界等待，不用 `pumpAndSettle`。
///
/// 页面带滚动空闲定时器（200/320ms）和随滚动重建的列表；`pumpAndSettle`
/// 会一直等到没有新帧，并发负载高的机器上这一步可能被拖到分钟级，进而
/// 把整个测试套件挂到被标成 `did not complete`。这里按已知动画/定时器
/// 时长推进固定帧，每条用例再设 60s 上限兜底。
Future<void> _pump(
  WidgetTester tester,
  AppConfig cfg, {
  Size size = const Size(1280, 800),
}) async {
  await tester.binding.setSurfaceSize(size);
  await tester.pumpWidget(MaterialApp(
    theme: ThemeData(brightness: Brightness.dark),
    home: Scaffold(
      body: SizedBox.expand(child: GlossaryTab(cfg: cfg, onLog: (_) {})),
    ),
  ));
  await tester.pump(const Duration(milliseconds: 200)); // AnimatedContainer 120ms
  await tester.pump(const Duration(milliseconds: 50));
}

const _caseTimeout = Timeout(Duration(seconds: 60));

void main() {
  testWidgets('英文升序显示字母索引，点 T 跳到 T 组首行', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pump(tester, _cfg());

    expect(find.byKey(const ValueKey<String>('letter_rail_A')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('letter_rail_T')), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey<String>('letter_rail_T')));
    await tester.pump(const Duration(milliseconds: 250)); // animateTo 180ms
    await tester.pump(const Duration(milliseconds: 250)); // 滚动空闲定时器 200ms

    final list = tester.widget<ListView>(find.byType(ListView));
    // A 组 120 行 × 64px = 7680，跳到 T 组应接近该位置。
    expect(list.controller!.offset, greaterThan(7000));
    expect(tester.takeException(), isNull);
  }, timeout: _caseTimeout);

  testWidgets('非字母排序隐藏索引栏', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pump(tester, _cfg(sort: GlossarySort.lengthDesc.name));
    expect(find.byKey(const ValueKey<String>('letter_rail_A')), findsNothing);
    expect(find.byKey(const ValueKey<String>('letter_rail_T')), findsNothing);
  }, timeout: _caseTimeout);

  testWidgets('搜索后索引按命中结果更新', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pump(tester, _cfg());
    // 只搜 T 组：A 组无命中，索引栏应只剩 T。
    await tester.enterText(find.byType(TextField).first, 'Term number');
    await tester.pump(const Duration(milliseconds: 260)); // 搜索防抖 200ms
    await tester.pump(const Duration(milliseconds: 50)); // 防抖后的重建帧

    expect(find.byKey(const ValueKey<String>('letter_rail_T')), findsOneWidget);
    expect(find.byKey(const ValueKey<String>('letter_rail_A')), findsNothing);
  }, timeout: _caseTimeout);

  testWidgets('较矮窗口下索引栏正常渲染不溢出', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _pump(tester, _cfg(), size: const Size(900, 620));
    expect(tester.takeException(), isNull);
    expect(find.byKey(const ValueKey<String>('letter_rail_T')), findsOneWidget);
  }, timeout: _caseTimeout);
}
