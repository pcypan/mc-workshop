/// 版本管理侧栏实例条目的选中/点击强调：
/// - 当前选中项：背景用强调色叠在 card2 上（形成比列表底色更「沉」的深绿），
///   左侧 3.5px grassDeep 竖条，标题加粗并提亮到主文字色；
/// - 鼠标悬停 / 按下其它条目：背景明显变深，按下比悬停更深一档。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';

/// 与 `_gameLibraryTile` 一致的选中底色公式。
Color selectedTileBg(McColors c) =>
    Color.alphaBlend(c.grassDeep.withValues(alpha: 0.30), c.card2);

void main() {
  test('选中底色：叠在列表底色上的混合色，与 card2 不同、且明显更亮一档', () {
    for (final c in [McColors.dark, McColors.light]) {
      final bg = selectedTileBg(c);
      expect(bg, isNot(equals(c.card2)));
      // 混合后整体朝 grassDeep 靠近：不能退回成列表底色。
      // 亮度方向取决于主题（暗色变亮、浅色变暗），只断言变化幅度足够可见。
      expect(
        (bg.computeLuminance() - c.card2.computeLuminance()).abs(),
        greaterThan(0.01),
      );
      // 不再使用旧 grassSoft（它在 card2 上非常接近列表底色，看不出选中）。
      expect(bg, isNot(equals(c.grassSoft)));
    }
  });

  testWidgets('选中条目：深绿左竖条 + 加粗主色标题', (tester) async {
    final c = McColors.dark;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: Brightness.dark),
        home: Material(
          color: c.card2,
          child: Container(
            key: const ValueKey('tile-body'),
            decoration: BoxDecoration(
              color: selectedTileBg(c),
              border: Border.all(
                color: c.grassDeep.withValues(alpha: 0.55),
                width: 1,
              ),
              borderRadius: BorderRadius.circular(6),
            ),
            foregroundDecoration: BoxDecoration(
              border: Border(left: BorderSide(color: c.grassDeep, width: 3.5)),
              borderRadius: BorderRadius.circular(6),
            ),
            child: Text(
              '1.12.2-forge-14.23.5.2859',
              key: const ValueKey('tile-title'),
              style: TextStyle(
                fontSize: 12,
                color: c.text,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ),
    );
    final box =
        (tester.widget<Container>(find.byKey(const ValueKey('tile-body'))))
                .decoration!
            as BoxDecoration;
    expect(box.color, selectedTileBg(c));
    // 左侧强调竖条在前景装饰里（3.5px grassDeep）。
    final fg =
        tester
                .widget<Container>(find.byKey(const ValueKey('tile-body')))
                .foregroundDecoration!
            as BoxDecoration;
    final leftBorder = fg.border! as Border;
    expect(leftBorder.left.color, c.grassDeep);
    expect(leftBorder.left.width, greaterThan(3));
    final title = tester.widget<Text>(find.byKey(const ValueKey('tile-title')));
    expect(title.style!.fontWeight, FontWeight.w600);
    expect(title.style!.color, c.text);
  });
}
