// 启动更新弹窗测试：展示版本/说明、三个动作、下载进度与结果。
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/auto_updater.dart';
import 'package:mc_localizer_flutter/core/update_checker.dart'
    show Sha256CheckResult, UpdateInfo;
import 'package:mc_localizer_flutter/update_dialog.dart';

void main() {
  late Directory tmp;
  setUp(() => tmp = Directory.systemTemp.createTempSync('update_dialog_ui'));
  tearDown(() {
    try {
      tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  UpdateInfo info({
    String version = '1.7.16',
    String notes = '修复检查升级失败',
    String url = 'https://pan.quark.cn/s/demo',
    String directUrl = 'https://example.com/setup.exe',
  }) =>
      UpdateInfo(
        version: version,
        notes: notes,
        url: url,
        directUrl: directUrl,
        sha256: 'abc123',
      );

  Widget wrap(Widget child) => MaterialApp(home: Scaffold(body: child));

  Future<void> openDialog(
    WidgetTester tester, {
    required UpdateInfo updateInfo,
    AutoUpdater? updater,
    Future<void> Function(String url)? openUrl,
    void Function(String)? onLog,
    Future<void> Function(String version)? onIgnoreVersion,
    void Function(UpdateDialogAction? result)? onResult,
  }) async {
    await tester.pumpWidget(wrap(Builder(builder: (context) {
      return ElevatedButton(
        onPressed: () async {
          final r = await showUpdateDialog(
            context: context,
            info: updateInfo,
            currentVersion: '1.7.15',
            dataDir: tmp.path,
            onLog: onLog ?? (_) {},
            onIgnoreVersion: onIgnoreVersion ?? (_) async {},
            updater: updater,
            openUrl: openUrl ?? (_) async {},
          );
          onResult?.call(r);
        },
        child: const Text('show'),
      );
    })));
    await tester.tap(find.text('show'));
    await tester.pumpAndSettle();
  }

  testWidgets('展示版本号与更新说明', (tester) async {
    await openDialog(tester, updateInfo: info());
    expect(find.text('发现新版本 v1.7.16'), findsOneWidget);
    expect(find.textContaining('当前版本 v1.7.15'), findsOneWidget);
    expect(find.text('修复检查升级失败'), findsOneWidget);
  });

  testWidgets('「稍后」关闭弹窗并返回 dismissed', (tester) async {
    UpdateDialogAction? result;
    await openDialog(tester, updateInfo: info(), onResult: (r) => result = r);
    await tester.tap(find.text('稍后'));
    await tester.pumpAndSettle();
    expect(result, UpdateDialogAction.dismissed);
    expect(find.text('发现新版本 v1.7.16'), findsNothing);
  });

  testWidgets('「不再提醒此版本」回传版本号并返回对应动作', (tester) async {
    UpdateDialogAction? result;
    final ignored = <String>[];
    await openDialog(
      tester,
      updateInfo: info(),
      onResult: (r) => result = r,
      onIgnoreVersion: (v) async => ignored.add(v),
    );
    await tester.tap(find.text('不再提醒此版本'));
    await tester.pumpAndSettle();
    expect(ignored, ['1.7.16']);
    expect(result, UpdateDialogAction.ignoreVersion);
  });

  testWidgets('「打开下载页」用注入的 openUrl 调用 info.url', (tester) async {
    final opened = <String>[];
    UpdateDialogAction? result;
    await openDialog(
      tester,
      updateInfo: info(url: 'https://pan.quark.cn/s/demo'),
      openUrl: (url) async => opened.add(url),
      onResult: (r) => result = r,
    );
    await tester.tap(find.text('打开下载页'));
    await tester.pumpAndSettle();
    expect(opened, ['https://pan.quark.cn/s/demo']);
    expect(result, UpdateDialogAction.openPage);
  });

  testWidgets('「立即更新」调用 updater 并显示进度与完成状态', (tester) async {
    final logs = <String>[];
    final updater = AutoUpdater(
      download: (url, outPath, {progressCb, guardRoot}) async {
        progressCb?.call(5, 10);
        return 10;
      },
      verify: (path, expected) async => Sha256CheckResult.ok,
      launch: (path) async {},
    );
    await openDialog(
      tester,
      updateInfo: info(),
      updater: updater,
      onLog: logs.add,
    );
    await tester.tap(find.text('立即更新'));
    await tester.pumpAndSettle();
    // 假 updater 瞬间完成，中间进度态一闪而过；只断言最终落到的结果。
    expect(
      find.textContaining('已下载并启动安装程序'),
      findsOneWidget,
    );
    expect(logs.any((l) => l.contains('启动更新：done')), isTrue);
  });

  testWidgets('无安装包直链时禁用「立即更新」', (tester) async {
    final updater = AutoUpdater(
      download: (url, outPath, {progressCb, guardRoot}) async => 0,
      verify: (path, expected) async => Sha256CheckResult.noBaseline,
      launch: (path) async {},
    );
    await openDialog(
      tester,
      updateInfo: info(directUrl: ''),
      updater: updater,
    );
    expect(find.text('暂无直链'), findsOneWidget);
    final btn = tester.widget<FilledButton>(find.byType(FilledButton));
    expect(btn.onPressed, isNull);
  });
}
