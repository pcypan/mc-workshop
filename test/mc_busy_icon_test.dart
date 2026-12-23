import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mc_localizer_flutter/ui/theme.dart';
import 'package:mc_localizer_flutter/ui/widgets.dart';

void main() {
  testWidgets('McBusyIcon 空闲态显示原图标，忙碌态显示转圈', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildMcTheme(Brightness.light),
      home: const Scaffold(
        body: McBusyIcon(busy: false, icon: Icons.auto_awesome),
      ),
    ));
    expect(find.byIcon(Icons.auto_awesome), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);

    await tester.pumpWidget(MaterialApp(
      theme: buildMcTheme(Brightness.light),
      home: const Scaffold(
        body: McBusyIcon(busy: true, icon: Icons.auto_awesome),
      ),
    ));
    expect(find.byIcon(Icons.auto_awesome), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });

  testWidgets('McBusyIcon 忙碌态在紧凑布局中不溢出', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: buildMcTheme(Brightness.light),
      home: const Scaffold(
        body: Center(
          child: SizedBox(
            width: 24,
            height: 24,
            child: McBusyIcon(busy: true, icon: Icons.play_arrow, size: 18),
          ),
        ),
      ),
    ));
    expect(tester.takeException(), isNull);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
  });
}
