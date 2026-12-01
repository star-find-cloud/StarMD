import 'package:flark_flutter/flark_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'probe_app_test_support.dart';

void main() {
  testWidgets('open Flark, edit its table and switch between live samples', (
    tester,
  ) async {
    tester.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await pumpProbeApp(tester);
    await selectTab(tester, 'Me');
    await tester.tap(find.text('Experiments'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Flark'));
    await tester.pumpAndSettle();
    final editor = find.byType(FlarkEditor);
    final table = tester.widget<FlarkEditor>(editor).controller!;
    await tester.runAsync(() => table.ready);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    final initial = table.markdown;
    final offset = initial.indexOf('待办');
    table.setSelection(offset, offset + 2);
    await tester.pump();
    final ime = TextEditingValue.fromJSON(tester.testTextInput.editingState!);
    expect(ime.selection.textInside(ime.text), '待办');
    tester.testTextInput.updateEditingValue(ime.replaced(ime.selection, '完成'));
    await tester.pump();
    expect(table.markdown, initial.replaceFirst('待办', '完成'));

    await tester.tap(find.text('100 KiB'));
    await tester.pump();
    final large = tester.widget<FlarkEditor>(editor).controller!;
    await tester.runAsync(() => large.ready);
    await tester.pump();
    expect(large.state.mode, FlarkMode.rendered);
    expect(large.markdown.length, 100 * 1024);
    await tester.tap(find.text('GFM'));
    await tester.pump();
    expect(
      tester.widget<FlarkEditor>(editor).controller!.markdown,
      table.markdown,
    );
    await tester.pumpWidget(const SizedBox());
  });
}
