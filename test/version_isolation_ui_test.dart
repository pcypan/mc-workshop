/// 版本管理列表的隔离口径展示：同名版本补根目录、隔离标「隔离」、
/// 共享根 mods 标「共享」，避免多个版本显示同一个数字被误读成隔离失效。
library;

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/launcher_tab.dart';

Widget _wrap(Widget child) => MaterialApp(
  theme: ThemeData(brightness: Brightness.dark),
  home: Scaffold(body: SizedBox.expand(child: child)),
);

void main() {
  testWidgets('同名版本补根目录，隔离 / 共享分别标注', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('isolation_ui');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final sep = Platform.pathSeparator;
    String p(String a, [String? b]) => b == null ? a : '$a$sep$b';

    // 根 A：标准 .minecraft，版本目录没有 mods → 共享根 mods（2 个）。
    final rootA = Directory(p(p(tmp.path, 'rootA'), '.minecraft'));
    final verA = Directory(p(p(rootA.path, 'versions'), '1.20.1'))
      ..createSync(recursive: true);
    File(p(verA.path, '1.20.1.json')).writeAsStringSync('{}');
    final modsA = Directory(p(rootA.path, 'mods'))..createSync();
    File(p(modsA.path, 'a.jar')).writeAsBytesSync([0]);
    File(p(modsA.path, 'b.jar')).writeAsBytesSync([0]);

    // 根 B：同名版本，但版本目录自带 mods → 隔离（3 个）。
    final rootB = Directory(p(p(tmp.path, 'rootB'), '.minecraft'));
    final verB = Directory(p(p(rootB.path, 'versions'), '1.20.1'))
      ..createSync(recursive: true);
    File(p(verB.path, '1.20.1.json')).writeAsStringSync('{}');
    final modsB = Directory(p(verB.path, 'mods'))..createSync();
    for (final n in ['x', 'y', 'z']) {
      File(p(modsB.path, '$n.jar')).writeAsBytesSync([0]);
    }

    final entries = [
      {
        'key': '${rootA.path}|1.20.1'.replaceAll('\\', '/').toLowerCase(),
        'root': rootA.path,
        'id': '1.20.1',
        'displayName': '1.20.1',
        'displayFolder': '',
        'mcVersion': '1.20.1',
        'loader': 'vanilla',
        'modsCount': 2,
        'launchable': true,
        'isolated': false,
      },
      {
        'key': '${rootB.path}|1.20.1'.replaceAll('\\', '/').toLowerCase(),
        'root': rootB.path,
        'id': '1.20.1',
        'displayName': '1.20.1',
        'displayFolder': '',
        'mcVersion': '1.20.1',
        'loader': 'vanilla',
        'modsCount': 3,
        'launchable': true,
        'isolated': true,
      },
    ];
    File(p(tmp.path, 'launcher.json')).writeAsStringSync(
      jsonEncode({'minecraftDir': rootA.path, 'gameLibrary': entries}),
    );

    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _wrap(
        LauncherTab(
          cfg: AppConfig(dataDir: tmp.path),
          onLog: (_) {},
          onWarn: (_) {},
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    // 同名两条各自补根目录，能区分开。
    expect(find.textContaining('1.20.1 · rootA'), findsOneWidget);
    expect(find.textContaining('1.20.1 · rootB'), findsOneWidget);
    // 共享根 mods 明确标注；隔离的加「隔离」标签。
    expect(find.text('共享 2 个模组'), findsOneWidget);
    expect(find.text('3 个模组'), findsOneWidget);
    expect(find.text('隔离'), findsOneWidget);
  });
}
