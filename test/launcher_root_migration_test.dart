/// 老配置迁移到 `<安装目录>/.minecraft` 时，不能把原有游戏目录的版本甩掉。
///
/// 左侧「版本管理」读的是持久化的 gameLibrary；老用户只在设置里填了游戏
/// 路径、从没扫描过，那段迁移如果直接换根，原有几十个版本会凭空消失。
/// 这里锁住「先收纳旧根，再切新根」的顺序。
library;

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/launcher/game_scanner.dart';
import 'package:mc_localizer_flutter/launcher/instance.dart'
    show isStandardMinecraftRoot;
import 'package:mc_localizer_flutter/launcher/launcher_store.dart';
import 'package:mc_localizer_flutter/launcher_tab.dart';

Widget _wrap(Widget child) => MaterialApp(
  theme: ThemeData(brightness: Brightness.dark),
  home: Scaffold(body: SizedBox.expand(child: child)),
);

void main() {
  testWidgets('迁移游戏根时，旧目录的版本仍留在版本管理里', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('root_migration');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final sep = Platform.pathSeparator;
    // 老用户的游戏目录：放在别处（PCL 的实例目录那种）。
    final oldRoot = '${tmp.path}${sep}pcl$sep.minecraft';
    final ver = Directory('$oldRoot${sep}versions${sep}1.20.1')
      ..createSync(recursive: true);
    File('${ver.path}${sep}1.20.1.json').writeAsStringSync(
      jsonEncode({'id': '1.20.1', 'type': 'release', 'libraries': []}),
    );
    final forge = Directory('$oldRoot${sep}versions${sep}1.20.1-forge_47.2.0')
      ..createSync(recursive: true);
    File('${forge.path}${sep}1.20.1-forge_47.2.0.json').writeAsStringSync(
      jsonEncode({
        'id': '1.20.1-forge_47.2.0',
        'inheritsFrom': '1.20.1',
        'libraries': [
          {'name': 'net.minecraftforge:forge:1.20.1-47.2.0'},
        ],
      }),
    );

    // 老配置：有游戏目录、没有迁移标记、gameLibrary 为空。
    File('${tmp.path}${sep}launcher.json').writeAsStringSync(
      jsonEncode({'minecraftDir': oldRoot}),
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
    for (var i = 0; i < 40; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
      if (LauncherStore.load(tmp.path).gameLibrary.isNotEmpty) break;
    }

    final saved = LauncherStore.load(tmp.path);
    expect(saved.mcRootMigrated, isTrue);

    // 旧目录的两个版本都被收进列表，且 root 仍指向旧目录（点一下能切回去）。
    final roots = saved.gameLibrary.map((e) => e.root.toLowerCase()).toSet();
    expect(roots, contains(oldRoot.toLowerCase()));
    final ids = saved.gameLibrary.map((e) => e.id).toSet();
    expect(ids, containsAll(<String>['1.20.1', '1.20.1-forge_47.2.0']));

    // 新根是安装目录下的 .minecraft；取不到安装路径时不强求切换。
    final defaultRoot = AppConfig.defaultMinecraftRoot();
    if (defaultRoot.isNotEmpty && Directory(defaultRoot).parent.existsSync()) {
      expect(
        saved.minecraftDir.replaceAll('\\', '/').toLowerCase(),
        defaultRoot.replaceAll('\\', '/').toLowerCase(),
      );
    }

    // 列表里能看到旧版本（不被迁移吞掉）。
    expect(find.textContaining('1.20.1'), findsWidgets);
  });

  testWidgets('广播：安装目录本身也算标准游戏根，与隔离判定同口径', (tester) async {
    // isMinecraftRoot 以前只看目录名，安装目录（比如 D:\\MC 汉化启动器）
    // 会被当成自包含整合包根：界面标「共享」、启动却按隔离走。
    final install = Directory.systemTemp.createTempSync('install_root');
    addTearDown(() {
      try {
        install.deleteSync(recursive: true);
      } catch (_) {}
    });
    expect(
      isMinecraftRoot('${install.path}${Platform.pathSeparator}.minecraft'),
      isTrue,
    );
    // 传 installDir 时安装目录本身也算标准根。
    expect(isMinecraftRoot(install.path), isFalse); // 默认取真实安装目录，不命中临时目录
    expect(
      isStandardMinecraftRoot(install.path, installDir: install.path),
      isTrue,
    );
    // 自包含整合包包根仍不是标准根。
    final pack = Directory('${install.path}${Platform.pathSeparator}installed'
        '${Platform.pathSeparator}某个包')
      ..createSync(recursive: true);
    expect(
      isStandardMinecraftRoot(pack.path, installDir: install.path),
      isFalse,
    );
  });
}
