// 质检校对对话框 UI 测试：渲染、编辑写回、空状态。
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/core/quality.dart';
import 'package:mc_localizer_flutter/core/lang_parser.dart';
import 'package:mc_localizer_flutter/core/localizer.dart';
import 'package:mc_localizer_flutter/core/workshop_localizer.dart';
import 'package:mc_localizer_flutter/qc_review_dialog.dart';

WorkshopEntry _entryWithQc(String name, Map<String, String> en, Map<String, String> zh) {
  final e = WorkshopEntry('C:\\mods\\$name', status: WorkshopEntryStatus.done);
  e.totalKeys = en.length;
  e.translations.addAll(zh);
  e.qc = checkQuality(en, zh);
  return e;
}

Widget _host(List<WorkshopEntry> entries, void Function(Map<String, Map<String, String>>) onConfirm) {
  return MaterialApp(
    home: Scaffold(
      body: QcReviewDialog(entries: entries, onConfirm: onConfirm),
    ),
  );
}

void main() {
  testWidgets('无质检结果时显示空状态', (tester) async {
    await tester.pumpWidget(_host([], (_) {}));
    await tester.pumpAndSettle();
    expect(find.text('没有需要校对的质检问题'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('汇总问题并支持逐条修改后回调', (tester) async {
    final entry = _entryWithQc(
      'demo.jar',
      {'item.demo.stone': 'Stone'},
      {'item.demo.stone': 'Stone'}, // 译文=原文 → untranslated warn
    );
    Map<String, Map<String, String>>? captured;
    await tester.pumpWidget(_host([entry], (c) => captured = c));
    await tester.pumpAndSettle();

    expect(find.text('质检校对'), findsOneWidget);
    expect(find.textContaining('译文（可直接修改）'), findsWidgets);
    expect(find.textContaining('疑似未翻译'), findsWidgets);

    await tester.enterText(find.byType(TextField).first, '石头');
    await tester.pumpAndSettle();

    // 「保存修改」按钮
    await tester.tap(find.widgetWithText(FilledButton, '保存修改'));
    await tester.pumpAndSettle();

    expect(captured, isNotNull);
    expect(captured![entry.path]!['item.demo.stone'], '石头');
  });

  testWidgets('info 级别默认折叠在「待处理」筛选外', (tester) async {
    // no_cjk 是 info 级：译文是纯拉丁专有名词（无中文且与原文不同）
    final entry = _entryWithQc(
      'info.jar',
      {'item.hero': 'Hero'},
      {'item.hero': 'HeroX'},
    );
    final hasInfo = entry.qc!.issues.any((i) => i.severity == 'info');
    expect(hasInfo, isTrue);

    await tester.pumpWidget(_host([entry], (_) {}));
    await tester.pumpAndSettle();
    // 默认 actionable 过滤掉 info → 显示「当前筛选下没有条目」空状态
    expect(find.textContaining('当前筛选下没有条目'), findsOneWidget);

    // 切到「全部」应能看到该问题
    await tester.tap(find.text('全部'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsWidgets);
  });

  testWidgets('同一 JAR 的多个语言命名空间按条目键分开写回', (tester) async {
    WorkshopEntry make(String namespace, String sourceEntry) {
      final path = 'C:\\mods\\xaero.jar';
      final prep = LocalizationPrep(
        jarPath: path,
        sourceEntry: sourceEntry,
        meta: LangMeta(type: 'json'),
        baseFlat: const {'item.demo.stone': 'Stone'},
        baseTranslations: const {},
        prefilled: const {},
        remaining: const {},
      );
      final e = WorkshopEntry(path, prep: prep, status: WorkshopEntryStatus.done)
        ..namespace = namespace;
      e.totalKeys = 1;
      e.translations.addAll(const {'item.demo.stone': 'Stone'});
      e.qc = checkQuality(prep.baseFlat, e.translations);
      return e;
    }

    final a = make('xaerominimap', 'assets/xaerominimap/lang/en_us.json');
    final b = make('xaerobetterpvp', 'assets/xaerobetterpvp/lang/en_us.json');
    expect(a.key, isNot(b.key));

    Map<String, Map<String, String>>? captured;
    await tester.pumpWidget(_host([a, b], (c) => captured = c));
    await tester.pumpAndSettle();
    expect(find.textContaining('xaero.jar · xaerominimap'), findsWidgets);

    // 只改第一条（xaerominimap），另一命名空间不能被串写。
    await tester.enterText(find.byType(TextField).first, '石头');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '保存修改'));
    await tester.pumpAndSettle();

    expect(captured, isNotNull);
    expect(captured!.keys, contains(a.key));
    expect(captured![a.key]!['item.demo.stone'], '石头');
    expect(captured![b.key], isNull);
  });
}
