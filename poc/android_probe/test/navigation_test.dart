import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd_editor_probe/editor_probe.dart';
import 'package:starmd_merge_probe/merge_probe.dart';

import 'probe_app_test_support.dart';

void main() {
  testWidgets('open both probes and preserve source across editor modes', (
    tester,
  ) async {
    tester.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await pumpProbeApp(tester);
    const fileName = '使用指南.md';
    await tester.tap(find.text(fileName));
    await tester.pumpAndSettle();
    expect(find.byType(EditorProbePage), findsOneWidget);

    final editable = find.byType(EditableText);
    final before = tester.widget<EditableText>(editable).controller.text;
    expect(before, startsWith('# 使用指南\n'));
    await tester.tap(find.byKey(const ValueKey(ProbeMode.read)));
    await tester.pumpAndSettle();
    expect(editable, findsNothing);
    await tester.tap(find.byKey(const ValueKey(ProbeMode.source)));
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(editable).controller.text, before);
    final edited = '端侧编辑 📝\n\n$before';
    await tester.enterText(editable, edited);
    await tester.tap(find.byKey(const ValueKey(ProbeMode.live)));
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(editable).controller.text, edited);

    Navigator.of(tester.element(find.byType(EditorProbePage))).pop();
    await tester.pumpAndSettle();
    expect(find.textContaining('端侧编辑 📝'), findsOneWidget);
    await tester.tap(find.text('会议纪要.md'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<EditableText>(editable).controller.text,
      startsWith('# 会议纪要\n'),
    );
    Navigator.of(tester.element(find.byType(EditorProbePage))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('List view'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(fileName));
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(editable).controller.text, edited);
    Navigator.of(tester.element(find.byType(EditorProbePage))).pop();
    await tester.pumpAndSettle();
    await selectTab(tester, 'Git');
    await tester.tap(find.text('Merge'));
    await tester.pumpAndSettle();
    expect(find.byType(MergeProbePage), findsOneWidget);
    final accept = find.byKey(const ValueKey('block-1-theirs'));
    await tester.ensureVisible(accept);
    await tester.tap(accept);
    await tester.pumpAndSettle();
    final result = find.descendant(
      of: find.byKey(const ValueKey('result-1')),
      matching: find.byType(EditableText),
    );
    expect(
      tester.widget<EditableText>(result).controller.text,
      contains('More details'),
    );
    await tester.tap(find.byTooltip('Undo'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<EditableText>(result).controller.text,
      contains('First draft'),
    );
  });
}
