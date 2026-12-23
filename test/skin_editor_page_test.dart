/// 皮肤编辑器 widget 回归：来源切换、编辑器骨架、无运行时异常。
/// 换色算法本身是纯函数，由 manual_paint_ops_test.dart 的 recolorFamily 组覆盖；
/// 这里只验证 UI 能正常构建、来源切换可用（不造 PNG——widget binding 下
/// ui.ImageDescriptor.raw 的 codec 解码会挂起）。
/// 独立文件：widget binding 不与真实网络测试混放。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/ui/skin_editor_page.dart';

void main() {
  testWidgets('皮肤编辑器：来源切换与编辑器骨架', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('skin_editor_ui');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    await tester.binding.setSurfaceSize(const Size(1100, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    final warns = <String>[];
    await tester.pumpWidget(
      MaterialApp(
        home: SkinEditorPage(
          dataDir: tmp.path,
          onWarn: warns.add,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 来源切换按钮 + 编辑器骨架都在。
    expect(find.byKey(const Key('skin_edit_source_library')), findsOneWidget);
    expect(find.byKey(const Key('skin_edit_source_folder')), findsOneWidget);
    expect(find.byKey(const Key('skin_edit_use')), findsOneWidget);
    expect(find.byKey(const Key('skin_edit_apply')), findsOneWidget);
    expect(find.byKey(const Key('skin_edit_limit_region')), findsOneWidget);

    // 未载入皮肤时，未取源色 → 换色按钮禁用；「用这张」也禁用。
    final apply = tester.widget<FilledButton>(
      find.byKey(const Key('skin_edit_apply')),
    );
    expect(apply.onPressed, isNull);
    final use = tester.widget<FilledButton>(
      find.byKey(const Key('skin_edit_use')),
    );
    expect(use.onPressed, isNull);

    // 切到文件夹来源：出现选文件按钮；再切回皮肤库：空库有引导文案。
    await tester.tap(find.byKey(const Key('skin_edit_source_folder')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('skin_edit_pick_folder')), findsOneWidget);

    await tester.tap(find.byKey(const Key('skin_edit_source_library')));
    await tester.pumpAndSettle();
    expect(find.textContaining('皮肤库还是空的'), findsOneWidget);

    // 外层部位按钮带「第二层壳」提示，避免把 3D 双层误认成镜像重复绘制。
    final hatTip = find.ancestor(
      of: find.byKey(const Key('skin_edit_region_外层·帽子')),
      matching: find.byType(Tooltip),
    );
    expect(hatTip, findsOneWidget);
    expect(
      tester.widget<Tooltip>(hatTip).message,
      contains('第二层壳'),
    );

    expect(warns, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
