// 存档管理：每条存档的「打开目录」按钮位于备份/移除之前，且打开对应世界目录。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/backup/saves_manager.dart';
import 'package:mc_localizer_flutter/saves_tab.dart';

Widget _wrap(Widget child) => MaterialApp(
  theme: ThemeData(brightness: Brightness.dark),
  home: Scaffold(body: SizedBox.expand(child: child)),
);

void main() {
  late Directory tmp;
  late String mcDir;
  final opened = <String>[];

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('saves_open_dir_test');
    mcDir = '${tmp.path}${Platform.pathSeparator}.minecraft';
    opened.clear();
    final saves = Directory('$mcDir${Platform.pathSeparator}saves')
      ..createSync(recursive: true);
    for (final name in ['Alpha', 'Beta']) {
      final w = Directory('${saves.path}${Platform.pathSeparator}$name')
        ..createSync();
      File('${w.path}${Platform.pathSeparator}level.dat')
          .writeAsBytesSync([1, 2, 3]);
    }
  });

  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  testWidgets('页头下方展示备份文件使用方法的全部步骤', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _wrap(SavesTab(minecraftDir: mcDir, onLog: (_) {}, onWarn: (_) {})),
    );
    await tester.pumpAndSettle();

    expect(find.text('迁移与还原规则'), findsOneWidget);
    for (final step in saveBackupRules) {
      expect(find.text(step), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('每条存档都有打开目录按钮，且排在备份、移除之前', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _wrap(
        SavesTab(
          minecraftDir: mcDir,
          onLog: (_) {},
          onWarn: (_) {},
          openDirectory: opened.add,
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('打开目录'), findsNWidgets(2));
    expect(find.text('备份'), findsNWidgets(2));
    expect(find.text('移除'), findsNWidgets(2));

    // 三个按钮在同一行，按水平位置验证顺序：打开目录 < 备份 < 移除。
    final openX = tester.getTopLeft(find.text('打开目录').first).dx;
    final backupX = tester.getTopLeft(find.text('备份').first).dx;
    final removeX = tester.getTopLeft(find.text('移除').first).dx;
    expect(openX, lessThan(backupX));
    expect(backupX, lessThan(removeX));
    expect(tester.takeException(), isNull);
  });

  testWidgets('点击打开目录传入该存档的世界目录', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _wrap(
        SavesTab(
          minecraftDir: mcDir,
          onLog: (_) {},
          onWarn: (_) {},
          openDirectory: opened.add,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final expectedFirst = listSaves(mcDir).first.path;
    await tester.tap(find.text('打开目录').first);
    await tester.pump();

    expect(opened, hasLength(1));
    expect(opened.single, expectedFirst);
    expect(Directory(opened.single).existsSync(), isTrue);
    expect(tester.takeException(), isNull);
  });
}
