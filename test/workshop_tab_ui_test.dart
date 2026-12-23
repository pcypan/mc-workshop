/// 汉化工坊页面渲染冒烟测试：检测宽屏/窄屏布局溢出与关键控件存在。
/// 独立文件：widget binding 会拦截 HttpClient。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/workshop_tab.dart';

AppConfig _cfg(String dir) => AppConfig(dataDir: dir);

Widget _wrap(Widget child) => MaterialApp(
      theme: ThemeData(brightness: Brightness.dark),
      home: Scaffold(body: SizedBox.expand(child: child)),
    );

void main() {
  for (final (label, size) in <(String, Size)>[
    ('宽屏', const Size(1280, 800)),
    ('窄屏', const Size(760, 620)),
  ]) {
    testWidgets('汉化工坊渲染无布局异常（$label）', (tester) async {
      final tmp = Directory.systemTemp.createTempSync('workshop_ui');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await tester.pumpWidget(_wrap(WorkshopTab(
        cfg: _cfg(tmp.path),
        onLog: (_) {},
        onWarn: (_) {},
      )));
      await tester.pumpAndSettle();

      expect(find.text('一键汉化'), findsOneWidget);
      expect(find.text('扫描 Mod'), findsOneWidget);
      expect(find.text('开始翻译'), findsOneWidget);
      expect(find.text('导出资源包'), findsOneWidget);
      expect(find.text('应用到实例'), findsOneWidget);
      expect(find.text('翻译后端'), findsOneWidget);
      // 默认免费后端开箱即用，不需要也不展示 API Key 输入框。
      expect(find.text('API Key'), findsNothing);
      expect(find.textContaining('免费在线后端'), findsOneWidget);
      expect(find.text('游戏实例目录（.minecraft / 版本目录）'), findsOneWidget);
      // 扫描目录框支持拖入（本次新增的拖拽覆盖面）
      expect(find.textContaining('可拖入'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
