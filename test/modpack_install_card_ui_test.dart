/// 资源下载 → 整合包页顶部的安装卡片：带入产物、清除回到未选择状态。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/launcher/launcher_store.dart';
import 'package:mc_localizer_flutter/modpack_install_card.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';

Widget _card(String dataDir, {String? pending}) => MaterialApp(
  home: Scaffold(
    body: SingleChildScrollView(
      child: ModpackInstallCard(
        c: McColors.light,
        store: LauncherStore.load(dataDir),
        dataDir: dataDir,
        cfg: AppConfig(dataDir: dataDir),
        onLog: (_) {},
        onWarn: (_) {},
        onInstalled: () {},
        pendingModpackPath: pending,
      ),
    ),
  ),
);

void main() {
  testWidgets('未选择文件时没有清除按钮', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('install_clear_empty');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(_card(tmp.path));
    await tester.pumpAndSettle();

    expect(find.text('整合包安装'), findsOneWidget);
    expect(find.text('选择整合包文件…'), findsOneWidget);
    expect(find.text('清除'), findsNothing);
    expect(find.text('安装整合包'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('带入待安装产物后可清除，回到未选择状态', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('install_clear');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final pack = '${tmp.path}${Platform.pathSeparator}汉化产物.zip';
    await tester.pumpWidget(_card(tmp.path, pending: pack));
    await tester.pumpAndSettle();

    expect(find.textContaining('待安装：$pack'), findsOneWidget);
    expect(find.text('清除'), findsOneWidget);
    expect(find.text('安装整合包'), findsOneWidget);

    await tester.tap(find.text('清除'));
    await tester.pumpAndSettle();

    expect(find.text('清除'), findsNothing);
    expect(find.text('安装整合包'), findsNothing);
    expect(find.textContaining('待安装：$pack'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
