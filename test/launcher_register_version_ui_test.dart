/// 原版下载装完 → 登记进版本管理：和整合包安装同一套「装完就在列表里」。
///
/// 以前原版只刷新实例缓存，左侧版本管理来自 launcher.json 的 gameLibrary，
/// 用户装完还得手动「扫描」。这里验证登记后列表里直接有该版本，且不把
/// 游戏中心已有的目录静默换掉。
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
  testWidgets('原版装完登记进版本管理，不顶掉游戏中心已有目录', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('register_version_ui');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final sep = Platform.pathSeparator;

    // 游戏中心已指向一个真实存在的实例目录（放一个版本，避免 bootstrap 另找）。
    final existing = Directory('${tmp.path}${sep}existing$sep.minecraft');
    final existingVer = Directory(
      '${existing.path}${sep}versions${sep}1.20.1',
    );
    existingVer.createSync(recursive: true);
    final existingJson = File('${existingVer.path}${sep}1.20.1.json')
      ..writeAsStringSync('{}');
    expect(existingJson.existsSync(), isTrue);
    File('${tmp.path}${sep}launcher.json').writeAsStringSync(
      // mcRootMigrated = 老用户已完成一次性迁移，bootstrap 不再改目录。
      jsonEncode({'minecraftDir': existing.path, 'mcRootMigrated': true}),
    );

    // 原版刚装出来的版本：落在 <安装目录>/.minecraft/versions 下。
    final install = Directory('${tmp.path}${sep}app')..createSync();
    final mcRoot = Directory('${install.path}$sep.minecraft')
      ..createSync(recursive: true);
    final newVer = Directory('${mcRoot.path}${sep}versions${sep}1.21.1');
    newVer.createSync(recursive: true);
    File('${newVer.path}${sep}1.21.1.json').writeAsStringSync('{}');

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

    final state = tester.state<LauncherTabState>(find.byType(LauncherTab));
    await state.registerInstalledVersion(mcRoot.path, versionId: '1.21.1');
    await tester.pump();

    final saved = LauncherStore.load(tmp.path);
    expect(
      saved.gameLibrary.where(
        (e) => e.id == '1.21.1' && e.root == mcRoot.path,
      ),
      hasLength(1),
    );
    // 已有游戏目录不被静默替换（用户可能还在 PCL 的实例里玩）。
    expect(
      saved.minecraftDir.replaceAll('\\', '/').toLowerCase(),
      existing.path.replaceAll('\\', '/').toLowerCase(),
    );
    // 列表里能直接看到刚装的版本。
    expect(find.textContaining('1.21.1'), findsWidgets);
  });
}
