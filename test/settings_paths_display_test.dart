/// 设置页「下载与默认路径」输入框：即使配置为空，也显示解析后的默认路径，
/// 而不是一片空白（首次安装后看到的应是四个实际目录）。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/settings_tab.dart';

void main() {
  testWidgets('空配置时四个路径输入框显示默认路径而非空白', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('settings_paths');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final cfg = AppConfig(dataDir: tmp.path);
    await tester.pumpWidget(MaterialApp(
      theme: ThemeData(brightness: Brightness.dark),
      home: Scaffold(
        body: SizedBox.expand(
          child: SettingsTab(
            cfg: cfg,
            onLog: (_) {},
            initialSection: SettingsSection.downloads,
          ),
        ),
      ),
    ));
    await tester.pump();
    // 设置页是懒加载长列表，先滚到「下载与默认路径」区块。
    for (var i = 0; i < 24; i++) {
      if (find.text('游戏与下载').evaluate().isNotEmpty) break;
      await tester.drag(
        find.byType(ListView).first,
        const Offset(0, -400),
      );
      await tester.pump();
    }
    expect(find.text('游戏与下载'), findsOneWidget);

    // 边滚动边收集已构建的 TextField 文本（懒加载列表会回收视口外控件）。
    final texts = <String>{};
    void collect() {
      for (final w in find.byType(TextField).evaluate()) {
        final t = (w.widget as TextField).controller?.text ?? '';
        if (t.isNotEmpty) texts.add(t);
      }
    }

    collect();
    for (var i = 0; i < 8; i++) {
      await tester.drag(find.byType(ListView).first, const Offset(0, -180));
      await tester.pump();
      collect();
    }
    expect(
      texts.where((t) => t.contains('.minecraft')).isNotEmpty,
      isTrue,
      reason: '游戏中心应显示游戏根目录，实际：${texts.toList()}',
    );
    expect(
      texts.where((t) => t.contains('downloads')).isNotEmpty,
      isTrue,
      reason: '资源获取应显示 downloads 默认路径，实际：$texts',
    );
    expect(
      texts.where((t) => t.contains('modpacks')).isNotEmpty,
      isTrue,
      reason: '整合包下载应显示 modpacks 默认路径，实际：$texts',
    );
    expect(
      texts
          .where((t) => t.contains('.minecraft') && t.contains('versions'))
          .isNotEmpty,
      isTrue,
      reason: '整合包安装应显示 .minecraft/versions 默认路径，实际：$texts',
    );
  });
}

