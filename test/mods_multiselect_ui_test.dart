/// 游戏中心模组子页多选与批量操作 UI 回归：
/// 多选开关 → 勾选 → 底部一键启用/禁用/移除 → 回调拿到正确的选中列表。
/// 独立文件：widget binding 不与联网测试混用。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/mod_manager.dart';
import 'package:mc_localizer_flutter/launcher_panels.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';

ModEntry _mod(String name, {required bool enabled}) => ModEntry(
      fileName: enabled ? '$name.jar' : '$name.jar.disabled',
      path: 'D:\\mods\\${enabled ? '$name.jar' : '$name.jar.disabled'}',
      enabled: enabled,
      sizeBytes: 1024,
      modId: name,
      modName: name,
      modVersion: '1.0',
      loaderKind: 'Fabric',
      hasZhCn: false,
    );

/// 捕获批量回调结果的容器。
class _Capture {
  List<ModEntry>? picked;
  bool? enable;
  int trashCalls = 0;
}

Widget _panel({
  required List<ModEntry> mods,
  required _Capture cap,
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
            onBatchToggle: (picked, enable) {
              cap.picked = picked;
              cap.enable = enable;
            },
            onBatchTrash: (picked) {
              cap.picked = picked;
              cap.trashCalls++;
            },
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('未进入多选时不显示批量按钮，也不显示勾选框', (tester) async {
    await tester.pumpWidget(_panel(
      mods: [_mod('a', enabled: true), _mod('b', enabled: true)],
      cap: _Capture(),
    ));
    expect(find.text('多选'), findsOneWidget);
    expect(find.text('一键启用'), findsNothing);
    expect(find.byType(Checkbox), findsNothing);
    expect(find.text('禁用'), findsNWidgets(2));
  });

  testWidgets('点多选后逐行勾选，一键禁用把选中列表回调给宿主', (tester) async {
    final cap = _Capture();
    await tester.pumpWidget(_panel(
      mods: [_mod('a', enabled: true), _mod('b', enabled: true)],
      cap: cap,
    ));

    await tester.tap(find.text('多选'));
    await tester.pumpAndSettle();
    expect(find.text('一键启用'), findsOneWidget);
    expect(find.text('一键禁用'), findsOneWidget);
    expect(find.text('一键移除'), findsOneWidget);
    expect(find.byType(Checkbox), findsNWidgets(2));
    // 多选时单行的「禁用/启用/移除」按钮隐藏
    expect(find.text('移除'), findsNothing);

    await tester.tap(find.byType(Checkbox).first);
    await tester.pumpAndSettle();
    expect(find.text('已选 1 / 2'), findsOneWidget);

    await tester.tap(find.text('一键禁用'));
    await tester.pumpAndSettle();
    expect(cap.enable, isFalse);
    expect(cap.picked, isNotNull);
    expect(cap.picked!.length, 1);
    expect(cap.picked!.first.modId, 'a');
    // 操作完成后自动退出多选
    expect(find.text('一键禁用'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('全选后一键移除把全部条目回调给宿主', (tester) async {
    final cap = _Capture();
    await tester.pumpWidget(_panel(
      mods: [_mod('a', enabled: true), _mod('b', enabled: false)],
      cap: cap,
    ));
    await tester.tap(find.text('多选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全选'));
    await tester.pumpAndSettle();
    expect(find.text('已选 2 / 2'), findsOneWidget);
    await tester.tap(find.text('一键移除'));
    await tester.pumpAndSettle();
    expect(cap.trashCalls, 1);
    expect(cap.picked, isNotNull);
    expect(cap.picked!.length, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('取消全选后批量按钮不误触发', (tester) async {
    final cap = _Capture();
    await tester.pumpWidget(_panel(
      mods: [_mod('a', enabled: true)],
      cap: cap,
    ));
    await tester.tap(find.text('多选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全选'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消全选'));
    await tester.pumpAndSettle();
    expect(find.text('已选 0 / 1'), findsOneWidget);
    await tester.tap(find.text('一键启用'));
    await tester.pumpAndSettle();
    expect(cap.picked, isNull); // 没有选中项，不应回调
    expect(cap.enable, isNull);
  });
}
