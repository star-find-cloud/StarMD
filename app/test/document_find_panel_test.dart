import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/document_find_panel.dart';

void main() {
  testWidgets('find controls fit phone widths at large text', (tester) async {
    final query = TextEditingController(text: 'needle');
    final replacement = TextEditingController(text: 'next');
    final queryFocus = FocusNode();
    final replacementFocus = FocusNode();
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    void nothing() {}
    var exits = 0, replacements = 0, submitted = 0, replacedOne = 0;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    for (final (width, scale) in [
      for (final width in [320.0, 360.0, 390.0])
        for (final scale in [1.0, 2.0]) (width, scale),
      (900.0, 1.0),
      (900.0, 2.0),
    ]) {
      for (final brightness in Brightness.values) {
        tester.view.physicalSize = Size(width, 800);
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            builder: (context, page) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: page!,
            ),
            themeAnimationDuration: Duration.zero,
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
                    count: 3,
                    index: 1,
                    notice: 'Skipped zero-width matches.',
                    preview: '6 km → 6 公里',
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
        await tester.pumpAndSettle();
        final scenario = 'width=$width, scale=$scale, brightness=$brightness';
        expect(tester.takeException(), isNull, reason: scenario);
        final panel = find.byKey(const ValueKey('document-find-panel'));
        final panelContext = tester.element(panel);
        expect(tester.getSize(panel).width, width, reason: scenario);
        expect(Theme.of(panelContext).brightness, brightness, reason: scenario);
        expect(
          MediaQuery.textScalerOf(panelContext).scale(12),
          12 * scale,
          reason: scenario,
        );
        // Keep the approved single-line layout at normal text sizes. Check
        // actual glyph bounds in the reflowed layout, not just button clicks.
        if (scale > 1) {
          for (final (text, control) in [
            ('2 / 3', 'count'),
            ('Aa', 'case'),
            ('6 km → 6 公里', 'preview'),
          ]) {
            final owner = find.byKey(ValueKey('document-find-$control'));
            final label = find.text(text);
            expect(owner, findsOneWidget, reason: scenario);
            expect(label, findsOneWidget, reason: scenario);
            final paragraph = tester.renderObject<RenderParagraph>(label);
            expect(
              paragraph.didExceedMaxLines,
              isFalse,
              reason: '$text, $scenario',
            );
            final bounds = tester.getRect(owner).inflate(0.5);
            final boxes = paragraph.getBoxesForSelection(
              TextSelection(baseOffset: 0, extentOffset: text.length),
            );
            expect(boxes, isNotEmpty, reason: '$text, $scenario');
            for (final box in boxes) {
              final rect = box.toRect();
              final topLeft = paragraph.localToGlobal(rect.topLeft);
              final bottomRight = paragraph.localToGlobal(rect.bottomRight);
              expect(
                topLeft.dx,
                greaterThanOrEqualTo(bounds.left),
                reason: '$text, $scenario',
              );
              expect(
                bottomRight.dx,
                lessThanOrEqualTo(bounds.right),
                reason: '$text, $scenario',
              );
              expect(
                topLeft.dy,
                greaterThanOrEqualTo(bounds.top),
                reason: '$text, $scenario',
              );
              expect(
                bottomRight.dy,
                lessThanOrEqualTo(bounds.bottom),
                reason: '$text, $scenario',
              );
            }
          }
        }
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
    expect(exits, 16);
    expect(replacements, 16);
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
    expect(replacements, 17);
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
