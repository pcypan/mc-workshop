// v1.8 新页面冒烟测试：存档管理 + Mod 健康诊断，宽窄屏均无布局异常。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/mod_health_tab.dart';
import 'package:mc_localizer_flutter/saves_tab.dart';

Widget _wrap(Widget child) => MaterialApp(
  theme: ThemeData(brightness: Brightness.dark),
  home: Scaffold(body: SizedBox.expand(child: child)),
);

void main() {
  for (final (label, size) in <(String, Size)>[
    ('宽屏', const Size(1280, 800)),
    ('窄屏', const Size(760, 620)),
  ]) {
    testWidgets('存档管理页渲染无异常（$label）', (tester) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        _wrap(
          SavesTab(
            minecraftDir: Directory.systemTemp.path,
            onLog: (_) {},
            onWarn: (_) {},
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('工具'), findsOneWidget);
      expect(find.textContaining('选择游戏目录').evaluate().isNotEmpty, isTrue);
      expect(find.text('从 zip 还原'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('Mod 健康诊断页渲染无异常（$label）', (tester) async {
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(
        _wrap(
          ModHealthTab(
            minecraftDir: Directory.systemTemp.path,
            instance: null,
            onLog: (_) {},
            onWarn: (_) {},
            onSearchMod: (_) {},
            autoScan: false,
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Mod 健康诊断'), findsWidgets);
      expect(find.text('重新体检'), findsOneWidget);
      expect(find.text('已扫描 mod'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
