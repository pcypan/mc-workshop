/// 版本管理侧栏的「选中强调色」：
/// 自包含整合包条目的 root 是包根（`<.minecraft>/versions/<包名>`），
/// 点选后 minecraftDir 会被还原成外层 `.minecraft`。旧代码用
/// `gameKey(minecraftDir, selectedVersion)` 判断选中，和条目 key（按包根算）
/// 永远不相等——强调色只在悬停/按下时可见，鼠标一移开就没了。
/// 这里用真实点击链路锁住：点另一个整合包后移开鼠标，强调色留在新条目上。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/app_config.dart';
import 'package:mc_localizer_flutter/launcher/launcher_store.dart';
import 'package:mc_localizer_flutter/launcher_tab.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';

void main() {
  testWidgets('点击另一个自包含整合包后移开鼠标，选中强调色保留在新条目上', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('tile_selected');
    addTearDown(() {
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });
    final sep = Platform.pathSeparator;
    final mc = Directory('${tmp.path}${sep}mc');

    String makePack(String pack, String id) {
      final packRoot = '${mc.path}${sep}versions${sep}$pack';
      final vDir = Directory('$packRoot${sep}versions${sep}$id')
        ..createSync(recursive: true);
      File('${vDir.path}${sep}$id.json').writeAsStringSync(
        jsonEncode({'id': id, 'inheritsFrom': '1.20.1', 'libraries': []}),
      );
      return packRoot;
    }

    final packA = makePack('PackA', '1.20.1-forge');
    final packB = makePack('PackB', '1.21.1-neoforge');
    File('${tmp.path}${sep}launcher.json').writeAsStringSync(
      jsonEncode({
        'minecraftDir': mc.path,
        'mcRootMigrated': true,
        'selectedVersion': '1.20.1-forge',
        // 老配置没有 selectedRoot：验证回填后仍能认出包根条目。
        'gameLibrary': [
          {
            'root': packA,
            'id': '1.20.1-forge',
            'displayName': '1.20.1-forge',
            'displayFolder': 'PackA',
            'mcVersion': '1.20.1',
            'loader': 'forge',
            'modsCount': 0,
            'launchable': true,
          },
          {
            'root': packB,
            'id': '1.21.1-neoforge',
            'displayName': '1.21.1-neoforge',
            'displayFolder': 'PackB',
            'mcVersion': '1.21.1',
            'loader': 'neoforge',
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

    // 等后台 isolate 扫描完成并写回选中根。
    for (var i = 0; i < 60; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump();
      if (LauncherStore.load(tmp.path).selectedRoot.isNotEmpty) break;
    }
    expect(LauncherStore.load(tmp.path).selectedRoot, packA);
    expect(find.text('PackA'), findsWidgets);
    expect(find.text('PackB'), findsWidgets);

    Color? tileBg(String title) {
      final titleFinder = find.text(title);
      final finder = find.ancestor(
        of: titleFinder.first,
        matching: find.byWidgetPredicate((w) {
          if (w is Container && w.decoration is BoxDecoration) {
            final d = w.decoration! as BoxDecoration;
            return d.borderRadius != null;
          }
          return false;
        }),
      );
      final tile = tester.widget<Container>(finder.first);
      return (tile.decoration as BoxDecoration).color;
    }

    final c = McColors.dark;
    final selectedBg = Color.alphaBlend(
      c.grassDeep.withValues(alpha: 0.30),
      c.card2,
    );

    // 初始选中 PackA：它的强调底色必须保留（不是只有悬停时才出现）。
    expect(tileBg('PackA'), selectedBg);
    expect(tileBg('PackB'), Colors.transparent);

    // 鼠标移入 PackB → 点击 → 再移出：强调色要跟到 PackB 并保持住。
    final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await gesture.addPointer(location: Offset.zero);
    addTearDown(gesture.removePointer);
    final center = tester.getCenter(find.text('PackB').first);
    await gesture.moveTo(center);
    await tester.pump();
    await gesture.down(center);
    await tester.pump(const Duration(milliseconds: 30));
    await gesture.up();
    // 点击会 _refreshAll（后台 isolate 扫描）。
    for (var i = 0; i < 30; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
    }
    await gesture.moveTo(const Offset(5, 5));
    await tester.pump();

    expect(tileBg('PackA'), Colors.transparent);
    expect(tileBg('PackB'), selectedBg);
    final saved = LauncherStore.load(tmp.path);
    expect(saved.selectedVersion, '1.21.1-neoforge');
    expect(saved.selectedRoot, packB);
  });
}