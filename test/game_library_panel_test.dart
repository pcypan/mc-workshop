/// 版本管理面板：空态、分组折叠、选择/移除/收藏/打开/删除回调、扫描中禁用。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/game_library_panel.dart';
import 'package:mc_localizer_flutter/launcher/game_scanner.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';

Widget _wrap(Widget child) => MaterialApp(
      theme: ThemeData(useMaterial3: true),
      home: Scaffold(
        body: Center(child: SizedBox(height: 600, width: 800, child: child)),
      ),
    );

GameScanEntry _entry(
  String id, {
  String? key,
  String loader = 'vanilla',
  bool launchable = true,
  bool isStar = false,
}) =>
    GameScanEntry(
      key: key ?? 'd:/mc/.minecraft|$id',
      root: 'D:/mc/.minecraft',
      id: id,
      displayName: '原版 $id',
      mcVersion: id,
      loader: loader,
      modsCount: 5,
      launchable: launchable,
      isStar: isStar,
    );

GameLibraryPanel _panel({
  required List<GameScanEntry> entries,
  String selectedKey = '',
  bool scanning = false,
  String scanMessage = '',
  void Function(GameScanEntry)? onSelect,
  void Function(GameScanEntry)? onRemove,
  void Function(GameScanEntry)? onToggleStar,
  void Function(GameScanEntry)? onOpenFolder,
  void Function(GameScanEntry)? onDelete,
}) =>
    GameLibraryPanel(
      c: McColors.light,
      entries: entries,
      selectedKey: selectedKey,
      scanning: scanning,
      scanMessage: scanMessage,
      currentRoot: 'D:/mc/.minecraft',
      onScanFolder: () {},
      onScanDrive: () {},
      onClearAll: () {},
      onSelect: onSelect ?? (_) {},
      onRemove: onRemove ?? (_) {},
      onToggleStar: onToggleStar ?? (_) {},
      onOpenFolder: onOpenFolder ?? (_) {},
      onDelete: onDelete ?? (_) {},
    );

void main() {
  testWidgets('空态显示扫描入口，不报布局异常', (tester) async {
    await tester.pumpWidget(_wrap(_panel(entries: const [])));
    await tester.pump();
    expect(find.textContaining('还没有扫描到游戏'), findsOneWidget);
    expect(find.text('扫描文件夹'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('有条目时按 loader 分组，当前行标记「当前」', (tester) async {
    final selected = _entry('1.20.1');
    final other = _entry('1.19.2');
    await tester.pumpWidget(
      _wrap(_panel(entries: [selected, other], selectedKey: selected.key)),
    );
    await tester.pump();
    expect(find.text('原版 1.20.1'), findsOneWidget);
    expect(find.text('原版 1.19.2'), findsOneWidget);
    expect(find.text('当前'), findsOneWidget);
    expect(find.textContaining('5 个模组'), findsNWidgets(2));
    expect(find.byKey(const Key('game_library_list')), findsOneWidget);
    // 原版分组存在（默认展开）。
    expect(find.byKey(const Key('group_原版')), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('点「移除」回调携带正确条目，不删磁盘', (tester) async {
    final e = _entry('1.20.1');
    GameScanEntry? removed;
    await tester.pumpWidget(
      _wrap(_panel(entries: [e], selectedKey: e.key, onRemove: (x) => removed = x)),
    );
    await tester.pump();
    await tester.tap(find.text('移除'));
    await tester.pump();
    expect(removed, isNotNull);
    expect(removed!.id, '1.20.1');
  });

  testWidgets('点「选择」回调携带正确条目', (tester) async {
    final e = _entry('1.19.2');
    GameScanEntry? picked;
    await tester.pumpWidget(
      _wrap(_panel(entries: [e], selectedKey: '', onSelect: (x) => picked = x)),
    );
    await tester.pump();
    await tester.tap(find.text('选择'));
    await tester.pump();
    expect(picked, isNotNull);
    expect(picked!.id, '1.19.2');
  });

  testWidgets('收藏条目进入「收藏夹」分组', (tester) async {
    final starred = _entry('1.20.1', isStar: true);
    await tester.pumpWidget(_wrap(_panel(entries: [starred])));
    await tester.pump();
    expect(find.byKey(const Key('group_收藏夹')), findsOneWidget);
    expect(find.text('原版 1.20.1'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('收藏星标/打开文件夹/删除按钮回调正确', (tester) async {
    final e = _entry('1.20.1');
    GameScanEntry? starred, opened, deleted;
    await tester.pumpWidget(
      _wrap(_panel(
        entries: [e],
        onToggleStar: (x) => starred = x,
        onOpenFolder: (x) => opened = x,
        onDelete: (x) => deleted = x,
      )),
    );
    await tester.pump();
    await tester.tap(find.byIcon(Icons.star_border_rounded));
    await tester.pump();
    expect(starred?.id, '1.20.1');

    await tester.tap(find.byIcon(Icons.folder_open_outlined).last);
    await tester.pump();
    expect(opened?.id, '1.20.1');

    await tester.tap(find.text('删除'));
    await tester.pump();
    expect(deleted?.id, '1.20.1');
  });

  testWidgets('扫描中显示进度文案', (tester) async {
    await tester.pumpWidget(
      _wrap(_panel(entries: const [], scanning: true, scanMessage: '正在扫描 D:\\')),
    );
    await tester.pump();
    expect(find.textContaining('正在扫描'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄窗口下 5 个操作按钮不溢出', (tester) async {
    // 最小窗口 960 减去侧栏/内边距后的内容宽度约 720。
    await tester.binding.setSurfaceSize(const Size(720, 600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(useMaterial3: true),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              height: 600,
              width: 720,
              child: _panel(entries: [_entry('1.20.1')], selectedKey: ''),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    // 5 个操作都在：选择 / 打开 / 移除 / 删除 + 星标。
    expect(find.byIcon(Icons.star_border_rounded), findsOneWidget);
    expect(find.text('选择'), findsOneWidget);
    expect(find.text('移除'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
