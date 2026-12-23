/// 未翻译键报告对话框：条目展示、空态、整份复制、关闭。
///
/// 「导出」走 FilePicker 原生弹窗，不在 widget 测试里点；这里覆盖
/// 复制清单的文本格式（用户反馈问题时常直接贴这份清单）。
library;


import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/localizer.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';
import 'package:mc_localizer_flutter/untranslated_report_dialog.dart';

void main() {
  late List<String> clipboard;

  Future<void> openDialog(
    WidgetTester tester, {
    required List<UntranslatedEntry> entries,
    String jarName = 'TestMod.jar',
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildMcTheme(Brightness.dark),
        home: Scaffold(
          body: Builder(
            builder: (ctx) => TextButton(
              onPressed: () => showUntranslatedReportDialog(
                ctx,
                title: '测试模组',
                entries: entries,
                jarName: jarName,
              ),
              child: const Text('打开'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
  }

  setUp(() {
    clipboard = <String>[];
  });

  testWidgets('逐条展示键名与「当前 / 原文」，空译文标注 (空)', (tester) async {
    await openDialog(
      tester,
      entries: [
        UntranslatedEntry(
          key: 'item.apple.name',
          source: 'Apple',
          translation: 'Apple',
          isEmpty: false,
        ),
        UntranslatedEntry(
          key: 'gui.done',
          source: 'Done',
          translation: '',
          isEmpty: true,
        ),
      ],
    );

    expect(find.text('未翻译键报告'), findsOneWidget);
    expect(find.textContaining('共 2 个键仍是英文/为空'), findsOneWidget);
    expect(find.text('item.apple.name'), findsOneWidget);
    expect(find.text('gui.done'), findsOneWidget);
    expect(find.textContaining('当前：Apple'), findsOneWidget);
    expect(find.textContaining('当前：(空)'), findsOneWidget);
    expect(find.textContaining('原文：Done'), findsOneWidget);
  });

  testWidgets('复制清单写入剪贴板，格式含表头与逐条键值', (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          clipboard.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );

    await openDialog(
      tester,
      entries: [
        UntranslatedEntry(
          key: 'item.apple.name',
          source: 'Apple',
          translation: 'Apple',
          isEmpty: false,
        ),
        UntranslatedEntry(
          key: 'gui.done',
          source: 'Done',
          translation: '',
          isEmpty: true,
        ),
      ],
    );

    await tester.tap(find.text('复制清单'));
    await tester.pumpAndSettle();

    expect(clipboard, hasLength(1));
    final text = clipboard.single;
    expect(text, contains('# 未翻译键报告 - TestMod.jar'));
    expect(text, contains('item.apple.name = Apple  (原文: Apple)'));
    expect(text, contains('gui.done = (空)  (原文: Done)'));
    expect(find.text('已复制清单到剪贴板'), findsOneWidget);
  });

  testWidgets('全部已翻译时显示空态，且不提供复制/导出', (tester) async {
    await openDialog(tester, entries: const <UntranslatedEntry>[]);

    expect(find.text('全部键已翻译 ✓'), findsOneWidget);
    expect(find.textContaining('共 0 个键'), findsOneWidget);
    expect(find.text('复制清单'), findsNothing);
    expect(find.text('导出'), findsNothing);
    expect(find.text('关闭'), findsOneWidget);
  });

  testWidgets('关闭按钮收起对话框', (tester) async {
    await openDialog(
      tester,
      entries: [
        UntranslatedEntry(
          key: 'gui.done',
          source: 'Done',
          translation: '',
          isEmpty: true,
        ),
      ],
    );
    expect(find.text('未翻译键报告'), findsOneWidget);

    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();

    expect(find.text('未翻译键报告'), findsNothing);
  });
}
