/// 下载管理页 UI：空态、会话卡片、暂停 / 取消按钮。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/download_manager_panel.dart';
import 'package:mc_localizer_flutter/launcher/download_manager.dart';
import 'package:mc_localizer_flutter/launcher/download_registry.dart';

void main() {
  testWidgets('无任务时显示引导文案', (tester) async {
    final registry = DownloadRegistry.testing();
    await tester.pumpWidget(MaterialApp(
      home: DownloadManagerPanel(registry: registry),
    ));
    await tester.pump();

    expect(find.text('下载任务'), findsOneWidget);
    expect(find.textContaining('还没有下载任务'), findsOneWidget);
    expect(find.text('进行中'), findsOneWidget);
  });

  testWidgets('会话显示进度与暂停按钮，点击暂停切换状态', (tester) async {
    final registry = DownloadRegistry.testing();
    final manager = DownloadManager(registry: registry);
    final a = DownloadItem(id: 'a', label: 'client.jar', expectedBytes: 100);
    final s = registry.start('补全 1.20.1', items: [a]);
    // 真实下载会由 DownloadManager 为条目建暂停门；测试里同样补上。
    manager.gateFor(s, a);
    registry.progress(s, a, 40, 100);

    await tester.pumpWidget(MaterialApp(
      home: DownloadManagerPanel(registry: registry, manager: manager),
    ));
    await tester.pump();

    expect(find.text('补全 1.20.1'), findsOneWidget);
    expect(find.text('client.jar'), findsOneWidget);
    expect(find.text('40%'), findsWidgets);

    final pause = find.byTooltip('暂停');
    expect(pause, findsOneWidget);
    await tester.tap(pause);
    await tester.pump();
    expect(a.status, DownloadItemStatus.paused);
    expect(find.text('已暂停'), findsOneWidget);
  });
}
