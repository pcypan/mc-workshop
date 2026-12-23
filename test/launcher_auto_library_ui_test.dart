/// 进游戏中心后，当前 `.minecraft` 下的版本自动出现在左侧「版本管理」。
///
/// 列表读的是持久化的 gameLibrary，以前只刷新内存里的实例，导致
/// 「右边有当前实例、左边还是 0/0」。这里顺带锁住 PCL 隔离口径：
/// 加载器版本标「隔离」并只数自己的 mods，原版标「共享 N 个模组」。
library;

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/launcher/launcher_store.dart';
import 'package:mc_localizer_flutter/launcher_tab.dart';

Widget _wrap(Widget child) => MaterialApp(
  theme: ThemeData(brightness: Brightness.dark),
  home: Scaffold(body: SizedBox.expand(child: child)),
);

void main() {
  testWidgets('当前目录的版本自动进版本管理，隔离/共享按 PCL 标注', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('auto_library_ui');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final sep = Platform.pathSeparator;
    final root = '${tmp.path}$sep.minecraft';

    // 原版 1.21.1
    final vanilla = Directory('$root${sep}versions${sep}1.21.1')
      ..createSync(recursive: true);
    File('${vanilla.path}${sep}1.21.1.json').writeAsStringSync(
      jsonEncode({'id': '1.21.1', 'type': 'release', 'libraries': []}),
    );
    // NeoForge 版本：自带 2 个 mods → 隔离
    final neo = Directory(
      '$root${sep}versions${sep}1.21.1-NeoForge_21.1.172',
    )..createSync(recursive: true);
    File('${neo.path}${sep}1.21.1-NeoForge_21.1.172.json').writeAsStringSync(
      jsonEncode({
        'id': '1.21.1-NeoForge_21.1.172',
        'inheritsFrom': '1.21.1',
        'libraries': [
          {'name': 'net.neoforged:neoforge:21.1.172'},
        ],
      }),
    );
    final neoMods = Directory('${neo.path}${sep}mods')..createSync();
    File('${neoMods.path}${sep}a.jar').writeAsBytesSync([0]);
    File('${neoMods.path}${sep}b.jar').writeAsBytesSync([0]);
    // 根目录共享 mods：只应被原版统计
    final shared = Directory('$root${sep}mods')..createSync();
    for (var i = 0; i < 3; i++) {
      File('${shared.path}${sep}shared$i.jar').writeAsBytesSync([0]);
    }

    File('${tmp.path}${sep}launcher.json').writeAsStringSync(
      jsonEncode({'minecraftDir': root, 'mcRootMigrated': true}),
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
    // bootstrap 里的实例盘点是后台 isolate，需要真实异步时间。
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(() => Future<void>.delayed(
        const Duration(milliseconds: 50),
      ));
      await tester.pump();
      final saved = LauncherStore.load(tmp.path);
      if (saved.gameLibrary.length >= 2) break;
    }

    final saved = LauncherStore.load(tmp.path);
    final neoEntry = saved.gameLibrary.firstWhere(
      (e) => e.id == '1.21.1-NeoForge_21.1.172',
    );
    expect(neoEntry.isolated, isTrue);
    expect(neoEntry.modsCount, 2);
    final vanillaEntry = saved.gameLibrary.firstWhere(
      (e) => e.id == '1.21.1',
    );
    expect(vanillaEntry.isolated, isFalse);
    expect(vanillaEntry.modsCount, 3);

    expect(find.text('1.21.1-NeoForge_21.1.172'), findsWidgets);
    expect(find.text('共享 3 个模组'), findsOneWidget);
    expect(find.text('2 个模组'), findsOneWidget);
  });
}
