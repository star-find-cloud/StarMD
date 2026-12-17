import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/document_find_panel.dart';

void main() {
  testWidgets('find controls fit phone widths at large text', (tester) async {
    final query = TextEditingController(text: 'needle');
    final replacement = TextEditingController(text: 'next');
    final queryFocus = FocusNode();
    final replacementFocus = FocusNode();
    void nothing() {}
    var exits = 0, replacements = 0, submitted = 0, replacedOne = 0;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    for (final (width, scale) in [
      for (final width in [320.0, 360.0, 390.0])
        for (final scale in [1.0, 2.0]) (width, scale),
      (900.0, 1.0),
    ]) {
      for (final brightness in Brightness.values) {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            builder: (context, page) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: page!,
            ),
            home: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: width,
                  child: DocumentFindPanel(
                    query: query,
                    replacement: replacement,
                    queryFocus: queryFocus,
                    replacementFocus: replacementFocus,
                    compact: width < 500,
                    caseSensitive: true,
                    regex: true,
                    replacing: true,
                    resultsOpen: false,
                    working: false,
                    count: 1234,
                    index: 0,
                    notice: 'Skipped zero-width matches.',
                    preview: 'needle → next',
                    canReplace: true,
                    canReplaceAll: true,
                    canUndo: true,
                    onClose: () => exits++,
                    onToggleCase: nothing,
                    onToggleRegex: nothing,
                    onToggleReplace: nothing,
                    onToggleResults: nothing,
                    onPrevious: nothing,
                    onNext: () => submitted++,
                    onReplace: () => replacedOne++,
                    onReplaceAll: () => replacements++,
                    onUndo: nothing,
                  ),
                ),
              ),
            ),
          ),
        );
        final scenario = 'width=$width, scale=$scale, brightness=$brightness';
        expect(tester.takeException(), isNull, reason: scenario);
        for (final control in [
          'exit',
          'query',
          'clear',
          'case',
          'regex',
          'count',
          'previous',
          'next',
          'toggle-replace',
          'replacement',
          'undo',
          'replace',
          'replace-all',
        ]) {
          final finder = find.byKey(ValueKey('document-find-$control'));
          expect(
            finder.hitTestable(),
            findsOneWidget,
            reason: '$control, $scenario',
          );
          final rect = tester.getRect(finder);
          expect(
            rect.left,
            greaterThanOrEqualTo(0),
            reason: '$control, $scenario',
          );
          expect(
            rect.right,
            lessThanOrEqualTo(width),
            reason: '$control, $scenario',
          );
        }
        expect(find.byType(DocumentFindExitIcon), findsOneWidget);
        expect(
          find.byKey(const ValueKey('document-find-preview')),
          findsOneWidget,
        );
        await tester.tap(find.byKey(const ValueKey('document-find-exit')));
        await tester.tap(
          find.byKey(const ValueKey('document-find-replace-all')),
        );
      }
    }
    expect(exits, 14);
    expect(replacements, 14);
    await tester.tap(find.byKey(const ValueKey('document-find-query')));
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    expect(submitted, 1);
    expect(queryFocus.hasFocus, isTrue);
    replacement.clear();
    await tester.pump();
    expect(find.text('Delete all'), findsOneWidget);
    final replaceField = find.byKey(
      const ValueKey('document-find-replacement'),
    );
    await tester.tap(replaceField);
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    expect(replacedOne, 0);
    expect(replacementFocus.hasFocus, isTrue);
    await tester.tap(find.byKey(const ValueKey('document-find-replace')));
    expect(replacedOne, 1); // Explicit deletion still works.

    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    await tester.pumpWidget(const SizedBox.shrink());
    // Rebuild the actual panel with Windows platform behavior, rather than
    // reusing the platform-specific EditableText created above.
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DocumentFindPanel(
            query: query,
            replacement: replacement,
            queryFocus: queryFocus,
            replacementFocus: replacementFocus,
            compact: false,
            caseSensitive: false,
            regex: false,
            replacing: true,
            resultsOpen: false,
            working: false,
            count: 3,
            index: 0,
            notice: null,
            preview: null,
            canReplace: true,
            canReplaceAll: true,
            canUndo: false,
            onClose: nothing,
            onToggleCase: nothing,
            onToggleRegex: nothing,
            onToggleReplace: nothing,
            onToggleResults: nothing,
            onPrevious: nothing,
            onNext: () => submitted++,
            onReplace: () => replacedOne++,
            onReplaceAll: () => replacements++,
            onUndo: nothing,
          ),
        ),
      ),
    );
    await tester.tap(replaceField, kind: PointerDeviceKind.mouse);
    await tester.pump();
    for (final value in ['ni', '你hao']) {
      final composing = TextEditingValue(
        text: value,
        selection: TextSelection.collapsed(offset: value.length),
        composing: TextRange(start: value == 'ni' ? 0 : 1, end: value.length),
      );
      tester.testTextInput.updateEditingValue(composing);
      await tester.pump();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pump();
      expect(replacement.value, composing);
      expect(replacementFocus.hasFocus, isTrue);
      tester.testTextInput.updateEditingValue(
        composing.copyWith(
          text: value == 'ni' ? '你' : '你好',
          selection: TextSelection.collapsed(offset: value == 'ni' ? 1 : 2),
          composing: TextRange.empty,
        ),
      );
      await tester.pump();
    }
    expect(replacedOne, 1); // Desktop platform completion is not another Enter.
    expect(replacement.text, '你好');
    await tester.tap(
      find.byKey(const ValueKey('document-find-replace-all')),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    expect(replacementFocus.hasFocus, isTrue);
    expect(replacements, 15);
    await tester.pumpWidget(const SizedBox.shrink());
    query.dispose();
    replacement.dispose();
    queryFocus.dispose();
    replacementFocus.dispose();
  });

  testWidgets('results show the selected row and dispatch selection', (
    tester,
  ) async {
    int? selected;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: DocumentFindResults(
            count: 2,
            index: 1,
            working: false,
            hasQuery: true,
            rowAt: (i) => DocumentFindResultRow(
              before: 'Before ',
              match: 'hit',
              after: ' after',
              line: i + 1,
            ),
            onSelect: (i) => selected = i,
            onClose: () {},
          ),
        ),
      ),
    );
    final second = find.byKey(const ValueKey('document-find-result:1'));
    expect(tester.widget<ListTile>(second).selected, isTrue);
    await tester.tap(second);
    expect(selected, 1);
  });
  testWidgets('results scroll to the active row without building all results', (
    tester,
  ) async {
    var built = 0;
    Future<void> show(int active) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              height: 230,
              child: DocumentFindResults(
                count: 2000,
                index: active,
                working: false,
                hasQuery: true,
                rowAt: (i) {
                  built++;
                  return DocumentFindResultRow(
                    before: 'Before ',
                    match: 'hit',
                    after: ' after',
                    line: i + 1,
                  );
                },
                onSelect: (_) {},
                onClose: () {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await show(0);
    await show(1799);
    final target = find.byKey(const ValueKey('document-find-result:1799'));
    expect(target.hitTestable(), findsOneWidget);
    expect(tester.widget<ListTile>(target).selected, isTrue);
    expect(built, lessThan(60));
  });
}
