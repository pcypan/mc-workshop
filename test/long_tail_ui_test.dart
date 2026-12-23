// 「含手册类」入口的 UI 回归：批量页有开关，单文件页在 jar 内含手册时出现开关。
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/batch_tab.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/single_file_tab.dart';

void _writeJar(String path, Map<String, List<int>> entries) {
  final archive = Archive();
  entries.forEach((name, bytes) {
    archive.addFile(ArchiveFile(name, bytes.length, bytes));
  });
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(ZipEncoder().encode(archive));
}

void main() {
  testWidgets('批量页提供「含手册类」开关且默认开启', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BatchTab(
            cfg: AppConfig(dataDir: '.'),
            onLog: (_) {},
            onWarn: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('含手册类'), findsOneWidget);
    final sw = tester.widget<Switch>(find.byType(Switch).first);
    expect(sw.value, isTrue, reason: '与整合包一键汉化口径一致，默认开');
    expect(tester.takeException(), isNull);
  });

  testWidgets('单文件页：jar 内有 Patchouli 手册时出现手册类开关', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('lt_ui');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final jar = '${tmp.path}${Platform.pathSeparator}guide.jar';
    _writeJar(jar, {
      'assets/guide/lang/en_us.json': utf8.encode(jsonEncode({'a': 'A'})),
      'assets/guide/patchouli_books/guide/en_us/book.json':
          utf8.encode(jsonEncode({'name': 'The Guide'})),
    });
    final cfg = AppConfig(dataDir: tmp.path)..lastJarPath = jar;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleFileTab(
            cfg: cfg,
            onLog: (_) {},
            onWarn: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('同时汉化'), findsOneWidget);
    expect(find.textContaining('Patchouli 手册'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('单文件页：已含官方中文的手册应显示「已含官方中文」，不是「已全译」', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('lt_ui_zh');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final jar = '${tmp.path}${Platform.pathSeparator}official.jar';
    _writeJar(jar, {
      'assets/official/lang/en_us.json': utf8.encode(jsonEncode({'a': 'A'})),
      'assets/official/patchouli_books/guide/en_us/book.json':
          utf8.encode(jsonEncode({'name': 'Official Guide'})),
      'assets/official/patchouli_books/guide/zh_cn/book.json':
          utf8.encode(jsonEncode({'name': '官方指南'})),
    });
    final cfg = AppConfig(dataDir: tmp.path)..lastJarPath = jar;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleFileTab(
            cfg: cfg,
            onLog: (_) {},
            onWarn: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // label 已写明「其中 1 个已含官方中文」；待译行不允许再说「已全译」。
    expect(find.textContaining('已含官方中文'), findsWidgets);
    expect(find.textContaining('已全译'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
