/// 内嵌下载进度卡：完成后不再在游戏中心常驻，失败仍可见。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/download_registry.dart';
import 'package:mc_localizer_flutter/ui/download_session_cards.dart';

Widget _cards(DownloadRegistry registry, {bool showFinished = false}) =>
    MaterialApp(
      home: Scaffold(
        body: DownloadSessionCards(
          registry: registry,
          labelContains: '整合包安装',
          showFinished: showFinished,
        ),
      ),
    );

DownloadItem _newDoneSession(DownloadRegistry registry) {
  final item = DownloadItem(
    id: 'stage:完成',
    label: '完成',
    expectedBytes: 1,
  );
  final session = registry.start('整合包安装 · test.zip', items: [item]);
  registry.progress(session, item, 0, 1);
  registry.markDone(session, item);
  return item;
}

void main() {
  testWidgets('已完成的会话默认不显示，显式 showFinished 才显示', (tester) async {
    final registry = DownloadRegistry.testing();
    _newDoneSession(registry);

    await tester.pumpWidget(_cards(registry));
    await tester.pumpAndSettle();
    expect(find.textContaining('整合包安装 · test.zip'), findsNothing);
    expect(find.text('下载进度'), findsNothing);

    await tester.pumpWidget(_cards(registry, showFinished: true));
    await tester.pumpAndSettle();
    expect(find.textContaining('整合包安装 · test.zip'), findsOneWidget);
    expect(find.text('已完成'), findsOneWidget);
  });

  testWidgets('进行中的会话仍显示', (tester) async {
    final registry = DownloadRegistry.testing();
    final item = DownloadItem(id: 'stage:游戏本体', label: '游戏本体');
    final session = registry.start('整合包安装 · test.zip', items: [item]);
    registry.progress(session, item, 0, 1);

    await tester.pumpWidget(_cards(registry));
    await tester.pumpAndSettle();
    expect(find.textContaining('整合包安装 · test.zip'), findsOneWidget);
    expect(find.text('安装中'), findsOneWidget);
  });

  testWidgets('失败的会话仍显示，避免漏看缺文件', (tester) async {
    final registry = DownloadRegistry.testing();
    final item = DownloadItem(
      id: 'stage:整合包文件',
      label: '整合包文件',
      expectedBytes: 1,
    );
    final session = registry.start('整合包安装 · test.zip', items: [item]);
    registry.progress(session, item, 0, 1);
    registry.markFailed(session, item, '下载失败');

    await tester.pumpWidget(_cards(registry));
    await tester.pumpAndSettle();
    expect(find.textContaining('整合包安装 · test.zip'), findsOneWidget);
    expect(find.text('部分失败'), findsOneWidget);
  });
}
