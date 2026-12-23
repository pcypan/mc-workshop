/// 进入联机页时的组件自检与安装引导。
///
/// 面板由 lazyBuildPages 保活，用户点「联机」那一刻才会 initState，所以
/// 「一进来就查组件」等价于「点联机按钮时自动检测」。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/easytier_service.dart'
    show kEasyTierRequiredFiles;
import 'package:mc_localizer_flutter/easytier_panel.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('et_install_prompt');
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  Future<void> pumpPanel(WidgetTester tester) async {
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
  }

  testWidgets('未安装组件时进入联机页自动弹出安装引导', (tester) async {
    await pumpPanel(tester);

    expect(find.text('安装联机组件'), findsOneWidget);
    expect(find.text('立即安装'), findsOneWidget);
    expect(find.text('稍后'), findsOneWidget);
    // 要让用户知道代价：多大、要不要联网。
    expect(find.textContaining('约 34 MB'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点稍后关闭引导，页面内仍保留安装入口', (tester) async {
    await pumpPanel(tester);
    expect(find.text('安装联机组件'), findsOneWidget);

    await tester.tap(find.text('稍后'));
    await tester.pumpAndSettle();

    expect(find.text('安装联机组件'), findsNothing);
    expect(find.textContaining('组件未就绪'), findsOneWidget);
    expect(find.text('安装'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('组件已就绪时静默进入，不弹引导', (tester) async {
    final dir = Directory(
      '${tmp.path}${Platform.pathSeparator}easytier'
      '${Platform.pathSeparator}2.6.4',
    )..createSync(recursive: true);
    // 用 kEasyTierRequiredFiles 而非写死清单：Packet.dll 是 core 硬依赖，
    // 组件是否齐全由它决定，清单以后再变也不会漏。
    for (final name in kEasyTierRequiredFiles) {
      File('${dir.path}${Platform.pathSeparator}$name').writeAsStringSync('');
    }

    await pumpPanel(tester);

    expect(find.text('安装联机组件'), findsNothing);
    expect(find.textContaining('组件未就绪'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
