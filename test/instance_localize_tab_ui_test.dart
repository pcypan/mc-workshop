/// 实例汉化页面：实例列表选择、扫描可选项、全选与布局冒烟测试。
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/instance_localize_tab.dart';
import 'package:mc_localizer_flutter/launcher/game_scanner.dart';
import 'package:mc_localizer_flutter/launcher/launcher_store.dart';

void _writeLangJar(String path, Map<String, String> lang) {
  final archive = Archive();
  final bytes = utf8.encode(jsonEncode(lang));
  archive.addFile(
    ArchiveFile('assets/demo/lang/en_us.json', bytes.length, bytes),
  );
  File(path)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(ZipEncoder().encode(archive));
}

GameScanEntry _entry(String root, String id) => GameScanEntry(
  key: gameKey(root, id),
  root: root,
  id: id,
  displayName: id,
  mcVersion: '1.20.4',
  loader: 'Forge',
  modsCount: 1,
  launchable: true,
  isolated: true,
);

Widget _wrap(Widget child) => MaterialApp(
  theme: ThemeData(brightness: Brightness.dark),
  home: Scaffold(body: SizedBox.expand(child: child)),
);

Future<void> _pumpUntil(
  WidgetTester tester,
  Finder finder, {
  int tries = 150,
}) async {
  for (var i = 0; i < tries; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 20));
    if (finder.evaluate().isNotEmpty) return;
  }
  final texts = find
      .byType(Text)
      .evaluate()
      .map((e) => (e.widget as Text).data)
      .whereType<String>()
      .toList();
  fail('等待界面元素超时：$finder；当前文本=$texts');
}

void main() {
  for (final (label, size) in <(String, Size)>[
    ('宽屏', const Size(1280, 900)),
    ('窄屏', const Size(760, 620)),
  ]) {
    testWidgets('实例汉化页渲染并扫描可选项（$label）', (tester) async {
      final tmp = Directory.systemTemp.createTempSync('instance_tab_ui');
      addTearDown(() {
        try {
          tmp.deleteSync(recursive: true);
        } catch (_) {}
      });
      final sep = Platform.pathSeparator;
      final dataDir = Directory('${tmp.path}${sep}data')..createSync();
      final gameRoot = Directory('${tmp.path}${sep}game')..createSync();
      final versionDir = Directory(
        '${gameRoot.path}${sep}versions${sep}TestPack',
      )..createSync(recursive: true);
      _writeLangJar('${versionDir.path}${sep}mods${sep}demo.jar', {
        'item.demo.stone': 'Stone',
      });
      final ftbDir = Directory(
        '${versionDir.path}${sep}config${sep}ftbquests${sep}quests',
      )..createSync(recursive: true);
      File('${ftbDir.path}${sep}chapters.snbt')
          .writeAsStringSync('{ title: "Chapter One" }');

      final entry = _entry(gameRoot.path, 'TestPack');
      LauncherStore.load(dataDir.path)
        ..minecraftDir = gameRoot.path
        ..selectedVersion = 'TestPack'
        ..selectedRoot = gameRoot.path
        ..gameLibrary = [entry]
        ..save();

      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await tester.pumpWidget(
        _wrap(
          InstanceLocalizeTab(
            cfg: AppConfig(dataDir: dataDir.path),
            onLog: (_) {},
            onWarn: (_) {},
          ),
        ),
      );
      await _pumpUntil(
        tester,
        find.byKey(const Key('instance_start_localize')),
      );

      expect(find.text('选择实例'), findsOneWidget);
      expect(find.text('TestPack'), findsWidgets);
      expect(find.byKey(const Key('instance_option_mods')), findsOneWidget);
      expect(
        find.byKey(const Key('instance_option_ftb_quests')),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('instance_option_patchouli')),
        findsOneWidget,
      );
      expect(find.byKey(const Key('instance_select_all')), findsOneWidget);
      // 选实例只能走启动器列表，不出现文件夹路径输入或目录选择入口。
      expect(find.byType(TextField), findsNothing);
      expect(find.textContaining('选择其他文件夹'), findsNothing);

      // 默认全选；取消全选后开始按钮禁用，再点一次恢复。
      await tester.tap(find.byKey(const Key('instance_select_all')));
      await tester.pump();
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const Key('instance_start_localize')),
            )
            .onPressed,
        isNull,
      );
      await tester.tap(find.byKey(const Key('instance_select_all')));
      await tester.pump();
      expect(
        tester
            .widget<FilledButton>(
              find.byKey(const Key('instance_start_localize')),
            )
            .onPressed,
        isNotNull,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('选择实例弹窗只列出启动器实例，选中后自动扫描', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('instance_pick_ui');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final sep = Platform.pathSeparator;
    final dataDir = Directory('${tmp.path}${sep}data')..createSync();
    final gameRoot = Directory('${tmp.path}${sep}game')..createSync();
    final versionDir = Directory('${gameRoot.path}${sep}versions${sep}PickMe')
      ..createSync(recursive: true);
    _writeLangJar('${versionDir.path}${sep}mods${sep}demo.jar', {
      'item.demo.stone': 'Stone',
    });
    final entry = _entry(gameRoot.path, 'PickMe');
    LauncherStore.load(dataDir.path)
      ..minecraftDir = gameRoot.path
      ..gameLibrary = [entry]
      ..save();

    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _wrap(
        InstanceLocalizeTab(
          cfg: AppConfig(dataDir: dataDir.path),
          onLog: (_) {},
          onWarn: (_) {},
        ),
      ),
    );
    await _pumpUntil(tester, find.byKey(const Key('instance_choose')));

    await tester.tap(find.byKey(const Key('instance_choose')));
    await tester.pumpAndSettle();
    expect(find.text('选择实例'), findsWidgets);
    expect(find.text('选择其他文件夹…'), findsNothing);
    expect(find.byKey(const Key('instance_pick_0')), findsOneWidget);

    await tester.tap(find.byKey(const Key('instance_pick_0')));
    await tester.pump();
    await _pumpUntil(tester, find.byKey(const Key('instance_start_localize')));
    expect(find.text('PickMe'), findsWidgets);
    expect(find.byKey(const Key('instance_change')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('选择实例弹窗隐藏同包原版底包，不重复列出实例', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('instance_pick_dedupe');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final sep = Platform.pathSeparator;
    final dataDir = Directory('${tmp.path}${sep}data')..createSync();
    final packRoot = Directory('${tmp.path}${sep}DemoPack')..createSync();
    final forge = GameScanEntry(
      key: gameKey(packRoot.path, '1.20.1-forge-47.4.0'),
      root: packRoot.path,
      id: '1.20.1-forge-47.4.0',
      displayName: '1.20.1-forge-47.4.0',
      displayFolder: 'DemoPack',
      mcVersion: '1.20.1',
      loader: 'Forge',
      modsCount: 5,
      launchable: true,
    );
    final vanilla = GameScanEntry(
      key: gameKey(packRoot.path, '1.20.1'),
      root: packRoot.path,
      id: '1.20.1',
      displayName: '1.20.1',
      displayFolder: 'DemoPack',
      mcVersion: '1.20.1',
      loader: 'vanilla',
      modsCount: 5,
      launchable: true,
    );
    LauncherStore.load(dataDir.path)
      ..minecraftDir = packRoot.path
      ..selectedVersion = forge.id
      ..selectedRoot = packRoot.path
      ..gameLibrary = [vanilla, forge]
      ..save();

    await tester.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _wrap(
        InstanceLocalizeTab(
          cfg: AppConfig(dataDir: dataDir.path),
          onLog: (_) {},
          onWarn: (_) {},
        ),
      ),
    );
    await _pumpUntil(tester, find.byKey(const Key('instance_change')));
    await tester.tap(find.byKey(const Key('instance_change')));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('instance_pick_0')), findsOneWidget);
    expect(find.byKey(const Key('instance_pick_1')), findsNothing);
    expect(find.textContaining('Forge · 1.20.1'), findsWidgets);
    expect(find.textContaining('原版 · 1.20.1'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
