import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:re_editor/re_editor.dart';
import 'package:starmd_merge_probe/merge_probe.dart';

void main() {
  test(
    're_editor line-ending setting normalizes mixed line endings in a view',
    () {
      const text = '\ufeff# 说明\r\nx\n尾';
      final controller = CodeLineEditingController.fromText(text);
      addTearDown(controller.dispose);
      expect(controller.text, '\ufeff# 说明\nx\n尾');
      final session = MergeSession.fromTexts(
        base: text,
        ours: text,
        theirs: text,
      );
      expect(session.finish(), text);
    },
  );
  testWidgets(
    'wide row anchors align after edits; narrow layout shares the result and history',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1100, 850);
      addTearDown(tester.view.reset);
      final gap = List.generate(18, (i) => 'same $i\n').join();
      final session = MergeSession.fromTexts(
        base: 'heading\nbase\n' + gap + 'last',
        ours: 'heading\nours\n' + gap + 'end-ours',
        theirs: 'heading\na\nb\nc\n' + gap + 'end-theirs',
      );
      final indices = [
        for (int i = 0; i < session.blocks.length; i++)
          if (session.blocks[i].conflict) i,
      ];
      expect(indices, hasLength(2));
      final first = indices.first, last = indices.last;
      Finder cell(String name, int i) => find.byKey(ValueKey('$name-$i'));
      double y(String name, int i) => tester.getTopLeft(cell(name, i)).dy;
      Finder field(int i) => find.descendant(
        of: cell('result', i),
        matching: find.byType(TextField),
      );
      await tester.pumpWidget(
        MaterialApp(home: MergeProbePage(session: session)),
      );
      expect(y('ours', last), y('theirs', last));
      expect(y('result', last), y('theirs', last));
      await tester.enterText(field(first), 'manual\nmulti\nline\nedit\n');
      await tester.pump();
      expect(y('result', last), y('theirs', last));
      await tester.tap(find.byKey(ValueKey('block-$first-manual')));
      await tester.pump();
      expect(session.unresolved, 1);
      final initialY = y('ours', last);
      await tester.tap(find.byTooltip('Next conflict'));
      await tester.pumpAndSettle();
      expect(y('ours', last), lessThan(initialY));
      expect(y('result', last), y('theirs', last));
      tester.view.physicalSize = const Size(390, 760);
      await tester.pumpAndSettle();
      expect(cell('result', first), findsNothing);
      expect(cell('result', last), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('block-$last-theirs')));
      await tester.pump();
      final expected =
          'heading\nmanual\nmulti\nline\nedit\n' + gap + 'end-theirs';
      expect(session.finish(), expected);
      await tester.tap(find.byTooltip('Undo'));
      await tester.pump();
      expect(session.unresolved, 1);
      await tester.tap(find.byTooltip('Redo'));
      await tester.pump();
      expect(session.finish(), expected);
      await tester.tap(find.byTooltip('View full result'));
      await tester.pumpAndSettle();
      final editor = tester.widget<CodeEditor>(find.byType(CodeEditor));
      expect(editor.readOnly, true);
      expect(editor.controller!.text, expected);
      expect(session.finish(), expected);
    },
  );
}
