import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/desktop/widgets/setting_rows.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _show(WidgetTester tester, Widget child) =>
    tester.pumpWidget(MaterialApp(
      theme: MyTheme.lightTheme,
      home: Scaffold(body: Center(child: child)),
    ));

void main() {
  testWidgets('a dropdown shows and reports what is picked', (tester) async {
    final picked = <String>[];
    var current = 'b';
    late StateSetter rebuild;
    await _show(tester, StatefulBuilder(builder: (context, setState) {
      rebuild = setState;
      return PopupSelect(
        keys: const ['a', 'b', 'c'],
        labels: const ['First', 'Second', 'Third'],
        current: current,
        onChanged: picked.add,
      );
    }));
    await tester.tap(find.text('Second'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.check_rounded), findsOneWidget);
    await tester.tap(find.text('Third'));
    await tester.pumpAndSettle();
    expect(picked, ['c']);
    expect(find.text('Third'), findsOneWidget);
    expect(find.text('First'), findsNothing);

    // The setting was not taken over: it shows the one in use again.
    rebuild(() {});
    await tester.pump();
    expect(find.text('Second'), findsOneWidget);
  });

  testWidgets('a long list opens at the present choice', (tester) async {
    final keys = [for (var i = 0; i < 60; i++) 'Language $i'];
    await _show(
        tester,
        PopupSelect(
            keys: keys, labels: keys, current: keys[50], onChanged: (_) {}));
    await tester.tap(find.text('Language 50'));
    await tester.pumpAndSettle();
    expect(find.text('Language 50').hitTestable(), findsWidgets);
    expect(find.text('Language 49').hitTestable(), findsOneWidget);
    expect(find.text('Language 0').hitTestable(), findsNothing);
  });

  testWidgets('a group draws no line for a hidden setting', (tester) async {
    await _show(
        tester,
        const SettingGroup(children: [
          Offstage(child: SettingRow(label: 'hidden first')),
          SettingRow(label: 'one'),
          Offstage(child: SettingRow(label: 'hidden')),
          SettingRow(label: 'two'),
        ]));
    final column = tester.renderObject<RenderDividedColumn>(
        find.byType(DividedColumn));
    expect(column.dividers, hasLength(1));
  });
}
