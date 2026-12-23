/// 版本管理条目的悬停 / 按下背景反馈（真实点击链路，而非仅配色函数）：
/// - 悬停：背景出现明显的深绿叠层；
/// - 按下：比悬停更深一档；
/// - 移出：恢复透明（未选中时）。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/launcher_tab.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';

void main() {
  testWidgets('版本管理条目：悬停变深、按下更深、移开后恢复', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('tile_hover');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final sep = Platform.pathSeparator;
    // 造一个可扫描的假游戏目录，避免启动时去全盘扫。
    final mc = Directory('${tmp.path}${sep}mc');
    final verDir = Directory('${mc.path}${sep}versions${sep}1.20.1')
      ..createSync(recursive: true);
    File('${verDir.path}${sep}1.20.1.json').writeAsStringSync('{}');
    File('${tmp.path}${sep}launcher.json').writeAsStringSync(
      jsonEncode({
        'minecraftDir': mc.path,
        'mcRootMigrated': true,
        'gameLibrary': [
          {
            'root': mc.path,
            'id': '1.20.1',
            'displayName': '1.20.1',
            'displayFolder': '',
            'mcVersion': '1.20.1',
            'loader': 'vanilla',
            'modsCount': 0,
            'launchable': true,
          },
        ],
      }),
    );

    await tester.binding.setSurfaceSize(const Size(1280, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: Brightness.dark),
        home: Scaffold(
          body: SizedBox.expand(
            child: LauncherTab(
              cfg: AppConfig(dataDir: tmp.path),
              onLog: (_) {},
              onWarn: (_) {},
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));

    // 在侧栏里找到标题为 1.20.1 的条目容器（带圆角装饰的 Container）。
    final titleFinder = find.text('1.20.1');
    expect(titleFinder, findsWidgets);
    final tileFinder = find.ancestor(
      of: titleFinder.first,
      matching: find.byWidgetPredicate((w) {
        if (w is Container && w.decoration is BoxDecoration) {
          final d = w.decoration! as BoxDecoration;
          return d.borderRadius != null;
        }
        return false;
      }),
    );
    Container tile() => tester.widget<Container>(tileFinder.first);
    Color? bg() => (tile().decoration as BoxDecoration).color;

    expect(bg(), Colors.transparent);

    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    await gesture.moveTo(tester.getCenter(titleFinder.first));
    await tester.pump();

    // 「叠加强度」：混合色里混入的 grassDeep 比例（R 通道：card2 21 → grassDeep 90）。
    final c = McColors.dark;
    double strength(Color? col) {
      if (col == null || col == Colors.transparent) return 0;
      return ((col.r * 255) - c.card2.r * 255) /
          (c.grassDeep.r * 255 - c.card2.r * 255);
    }

    final hovered = bg();
    expect(hovered, isNot(Colors.transparent));
    final hoverStrength = strength(hovered);
    expect(hoverStrength, greaterThan(0.05));

    // 按下：叠加强度比悬停更高一档（视觉上更深）。
    final press = await tester.startGesture(
      tester.getCenter(titleFinder.first),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump(const Duration(milliseconds: 50));
    final pressed = bg();
    expect(strength(pressed), greaterThan(hoverStrength));
    await press.cancel();
    await tester.pump();

    // 移出后恢复透明。
    await gesture.moveTo(const Offset(5, 5));
    await tester.pump();
    expect(bg(), Colors.transparent);
  });
}
