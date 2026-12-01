import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd_editor_probe/editor_probe.dart';

import 'probe_app_test_support.dart';

void main() {
  testWidgets('language menu switches the home and merge labels', (
    tester,
  ) async {
    tester.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await pumpProbeApp(tester);
    await selectTab(tester, 'Me');
    await tester.tap(find.text('Language'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('简体中文'));
    await tester.pumpAndSettle();
    expect(find.text('语言'), findsOneWidget);
    expect(find.text('简体中文'), findsOneWidget);
    await selectTab(tester, 'MD');
    expect(find.text('文档'), findsOneWidget);
    await selectTab(tester, 'Git');
    await tester.tap(find.text('冲突合并'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('撤销'), findsOneWidget);
    expect(find.text('确认本块'), findsWidgets);
  });

  testWidgets('system language change keeps editor text', (tester) async {
    tester.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await pumpProbeApp(tester);
    await tester.tap(find.text('使用指南.md'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey(ProbeMode.source)));
    await tester.pumpAndSettle();
    const edited = '文档 📝\r\nunchanged  ';
    await tester.enterText(find.byType(EditableText), edited);
    tester.platformDispatcher.localesTestValue = const [Locale('zh')];
    await tester.pumpAndSettle();
    expect(find.text('源码'), findsOneWidget);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      edited,
    );
  });

  testWidgets('system language change keeps merge resolution and history', (
    tester,
  ) async {
    tester.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await pumpProbeApp(tester);
    await selectTab(tester, 'Git');
    await tester.tap(find.text('Merge'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('block-1-theirs')));
    await tester.pump();
    final field = find.descendant(
      of: find.byKey(const ValueKey('result-1')),
      matching: find.byType(EditableText),
    );
    final before = tester.widget<EditableText>(field).controller.text;
    tester.platformDispatcher.localesTestValue = const [Locale('zh')];
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(field).controller.text, before);
    await tester.tap(find.byTooltip('撤销'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<EditableText>(field).controller.text,
      contains('First draft'),
    );
  });
}
