/// 模组子页的更新按钮 UI：
/// - 单行只在「有新版」时出现更新按钮，且排在「禁用」前面；
/// - 已汉化的显示「更新·重译」；
/// - 远端无适配版本时只给提示 pill，不给按钮；
/// - 多选工具条同时有「一键更新」（全部）和「批量更新」（勾选）两个入口。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/mod_update_checker.dart';
import 'package:mc_localizer_flutter/launcher/mod_manager.dart';
import 'package:mc_localizer_flutter/launcher/mod_center.dart' show CenterFile;
import 'package:mc_localizer_flutter/launcher_panels.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';

ModEntry _mod(String name) => ModEntry(
      fileName: '$name.jar',
      path: 'D:\\mods\\$name.jar',
      enabled: true,
      sizeBytes: 2048,
      modId: name,
      modName: name,
      modVersion: '1.0.0',
      loaderKind: 'Fabric',
      hasZhCn: false,
    );

CenterFile _file(String version) => CenterFile(
      name: 'demo-$version.jar',
      url: 'https://example.com/demo-$version.jar',
      size: 100,
      sha1: 'sha',
      version: version,
      releaseType: 'release',
      gameVersions: const ['1.20.1'],
      loaders: const ['fabric'],
    );

ModUpdateInfo _info(
  ModEntry m, {
  ModUpdateStatus status = ModUpdateStatus.hasUpdate,
  bool localized = false,
}) =>
    ModUpdateInfo(
      filePath: m.path,
      fileName: m.fileName,
      status: status,
      currentVersion: m.modVersion,
      latest: _file('2.0.0'),
      localized: localized,
    );

Widget _panel({
  required List<ModEntry> mods,
  Map<String, ModUpdateInfo> infos = const {},
  Future<void> Function(List<ModEntry>)? onBatchUpdate,
  Future<void> Function(ModEntry, ModUpdateInfo)? onUpdateMod,
}) {
  return MaterialApp(
    home: Scaffold(
      body: Builder(
        builder: (ctx) => SizedBox(
          height: 600,
          child: ModsPanel(
            c: McColors.of(ctx),
            mods: mods,
            loading: false,
            modsDir: 'D:\\mods',
            onToggle: (_) {},
            onTrash: (_) {},
            onRefresh: () {},
            onOpenDir: () {},
            updateInfos: infos,
            onUpdateMod: onUpdateMod ?? (_, _) async {},
            onBatchUpdate: onBatchUpdate ?? (_) async {},
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('有新版才显示更新按钮，且排在「禁用」左边', (tester) async {
    final m = _mod('jei');
    await tester.pumpWidget(_panel(
      mods: [m],
      infos: {m.path: _info(m)},
    ));

    expect(find.text('更新'), findsOneWidget);
    expect(find.text('禁用'), findsOneWidget);
    // 顺序：更新在禁用之前（x 更小）。
    expect(
      tester.getCenter(find.text('更新')).dx,
      lessThan(tester.getCenter(find.text('禁用')).dx),
    );
    // 移除仍在这两者之后。
    expect(
      tester.getCenter(find.text('移除')).dx,
      greaterThan(tester.getCenter(find.text('禁用')).dx),
    );
  });

  testWidgets('没有更新信息时不渲染更新按钮', (tester) async {
    final m = _mod('jei');
    await tester.pumpWidget(_panel(mods: [m]));

    expect(find.text('更新'), findsNothing);
    expect(find.text('禁用'), findsOneWidget);
  });

  testWidgets('已汉化的 mod 显示「更新·重译」', (tester) async {
    final m = _mod('jei');
    await tester.pumpWidget(_panel(
      mods: [m],
      infos: {
        m.path: _info(m,
            status: ModUpdateStatus.localizedNeedRetranslate, localized: true),
      },
    ));

    expect(find.text('更新·重译'), findsOneWidget);
    expect(find.text('已汉化·需重译'), findsOneWidget);
  });

  testWidgets('无适配版本：只给提示 pill，不给更新按钮', (tester) async {
    final m = _mod('jei');
    await tester.pumpWidget(_panel(
      mods: [m],
      infos: {m.path: _info(m, status: ModUpdateStatus.noCompatible)},
    ));

    expect(find.text('无适配版本'), findsOneWidget);
    expect(find.text('更新'), findsNothing);
    expect(find.text('更新·重译'), findsNothing);
  });

  testWidgets('多选工具条同时提供「一键更新」和「批量更新」', (tester) async {
    final a = _mod('a');
    final b = _mod('b');
    await tester.pumpWidget(_panel(
      mods: [a, b],
      infos: {a.path: _info(a), b.path: _info(b)},
    ));

    await tester.tap(find.text('多选'));
    await tester.pumpAndSettle();

    expect(find.text('一键更新 2'), findsOneWidget);
    expect(find.text('批量更新'), findsOneWidget);
    // 单行按钮在多选时隐藏，避免和底部工具条重复。
    expect(find.text('更新'), findsNothing);
  });

  testWidgets('「一键更新」不需要勾选，把全部有更新的 mod 交给宿主', (tester) async {
    final a = _mod('a');
    final b = _mod('b');
    final idle = _mod('idle'); // 没有更新信息，不该被传进去
    List<ModEntry>? captured;
    await tester.pumpWidget(_panel(
      mods: [a, b, idle],
      infos: {a.path: _info(a), b.path: _info(b)},
      onBatchUpdate: (picked) async => captured = picked,
    ));

    await tester.tap(find.text('多选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('一键更新 2'));
    await tester.pumpAndSettle();

    expect(captured?.map((m) => m.fileName).toList(), ['a.jar', 'b.jar']);
  });

  testWidgets('「批量更新」只传勾选项', (tester) async {
    final a = _mod('a');
    final b = _mod('b');
    List<ModEntry>? captured;
    await tester.pumpWidget(_panel(
      mods: [a, b],
      infos: {a.path: _info(a), b.path: _info(b)},
      onBatchUpdate: (picked) async => captured = picked,
    ));

    await tester.tap(find.text('多选'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('批量更新'));
    await tester.pumpAndSettle();

    expect(captured?.map((m) => m.fileName).toList(), ['a.jar']);
  });
}
