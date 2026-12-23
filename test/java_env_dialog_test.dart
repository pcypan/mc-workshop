/// Java 环境清单对话框：渲染版本/架构/来源、选用设默认、恢复自动选择、空态。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/launcher/java_env_dialog.dart';
import 'package:mc_localizer_flutter/launcher/java_runtime.dart';

Widget _wrap(Widget child) => MaterialApp(
      theme: ThemeData(useMaterial3: true),
      home: Scaffold(body: Center(child: child)),
    );

JavaInfo _java({
  required String version,
  required int major,
  String arch = 'x86_64',
  String vendor = 'Microsoft',
  String source = '常见安装目录',
  String? path,
}) =>
    JavaInfo(
      path: path ?? 'C:/Program Files/Java/$version/bin/java.exe',
      version: version,
      major: major,
      arch: arch,
      vendor: vendor,
      home: 'C:/Program Files/Java/$version',
      source: source,
    );

void main() {
  testWidgets('列出所有 Java 及版本/架构/来源', (tester) async {
    final javas = [
      _java(version: '21.0.5', major: 21),
      _java(version: '1.8.0_451', major: 8, arch: 'x86', source: '注册表'),
    ];
    await tester.pumpWidget(
      _wrap(
        JavaEnvDialog(
          javas: javas,
          currentPath: '',
          requiredMajor: 21,
          onPick: (_) {},
          onOpenFolder: (_) {},
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Java 环境'), findsOneWidget);
    expect(find.text('Java 21.0.5'), findsOneWidget);
    expect(find.text('Java 1.8.0_451'), findsOneWidget);
    expect(find.textContaining('已扫描到 2 个 Java'), findsOneWidget);
    // 低于所需版本、32 位都有红色标记提示。
    expect(find.textContaining('低于所需 Java 21'), findsOneWidget);
    expect(find.text('32 位'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('当前选中的 Java 高亮为「当前」，其它可「选用」', (tester) async {
    final current = _java(version: '21.0.5', major: 21, path: 'D:/jdk21/bin/java.exe');
    final other = _java(version: '17.0.9', major: 17, path: 'D:/jdk17/bin/java.exe');
    String? picked;
    await tester.pumpWidget(
      _wrap(
        JavaEnvDialog(
          javas: [current, other],
          currentPath: current.path,
          requiredMajor: 17,
          onPick: (p) => picked = p,
          onOpenFolder: (_) {},
        ),
      ),
    );
    await tester.pump();

    expect(find.text('当前'), findsOneWidget);
    // 只有达标的非当前项出现「选用」；21 是当前，17 达标但未选中。
    expect(find.text('选用'), findsOneWidget);
    await tester.tap(find.text('选用'));
    await tester.pump();
    expect(picked, other.path);
  });

  testWidgets('恢复自动选择回调传空串', (tester) async {
    final j = _java(version: '21.0.5', major: 21, path: 'D:/jdk21/bin/java.exe');
    String? picked = 'not-called';
    await tester.pumpWidget(
      _wrap(
        JavaEnvDialog(
          javas: [j],
          currentPath: j.path,
          requiredMajor: 21,
          onPick: (p) => picked = p,
          onOpenFolder: (_) {},
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.text('恢复自动选择'));
    await tester.pump();
    expect(picked, '');
  });

  testWidgets('空态提示未扫描到 Java', (tester) async {
    await tester.pumpWidget(
      _wrap(
        JavaEnvDialog(
          javas: const [],
          currentPath: '',
          requiredMajor: 21,
          onPick: (_) {},
          onOpenFolder: (_) {},
        ),
      ),
    );
    await tester.pump();

    expect(find.text('没有扫描到 Java 运行环境'), findsOneWidget);
    expect(find.textContaining('已扫描到 0 个 Java'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('打开安装目录回调传 home 路径', (tester) async {
    final j = _java(version: '21.0.5', major: 21, path: 'D:/jdk21/bin/java.exe');
    String? opened;
    await tester.pumpWidget(
      _wrap(
        JavaEnvDialog(
          javas: [j],
          currentPath: j.path,
          requiredMajor: 21,
          onPick: (_) {},
          onOpenFolder: (p) => opened = p,
        ),
      ),
    );
    await tester.pump();

    await tester.tap(find.byTooltip('打开安装目录'));
    await tester.pump();
    expect(opened, j.home);
  });
}
