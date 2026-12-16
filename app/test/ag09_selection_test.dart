import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_scope.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';

import 'support/isolated_workspace.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AG09 selection anchor re-location', () {
    test('keeps selection valid when edits happen outside the selected passage', () async {
      final workspace = await IsolatedWorkspace.create();
      addTearDown(workspace.dispose);
      const original =
          '# Intro\nFirst paragraph.\n\n## Target\nSelected rules go here.\n\n## Footer\nEnd.';
      await workspace.store.import('doc.md', utf8.encode(original));
      final source = SourceTextController(await workspace.store.open('doc.md'));
      final controller = await LiveDocumentController.create(source);
      addTearDown(() {
        controller.dispose();
        source.dispose();
        source.session.dispose();
      });

      final start = original.indexOf('Selected rules go here.');
      final end = start + 'Selected rules go here.'.length;
      final selection = AiSelection(start, end, 0, original);

      // Edit before the selection shifts its UTF-16 offset by +14.
      final shifted = original.replaceFirst(
        'First paragraph.',
        'First paragraph with extra text.',
      );
      controller.applyReviewedText(shifted, expectedRevision: 0);
      final snapshot = await AiDocumentSnapshot.capture(
        workspace.store,
        controller,
        selection,
      );
      expect(snapshot.content, 'Selected rules go here.');
      expect(snapshot.start, shifted.indexOf('Selected rules go here.'));
      expect(snapshot.end, snapshot.start + 'Selected rules go here.'.length);
    });

    test('rejects selection when selected text is modified or duplicated ambiguously', () async {
      final workspace = await IsolatedWorkspace.create();
      addTearDown(workspace.dispose);
      const original = 'Header\n\nTarget passage.\n\nFooter';
      await workspace.store.import('doc.md', utf8.encode(original));
      final source = SourceTextController(await workspace.store.open('doc.md'));
      final controller = await LiveDocumentController.create(source);
      addTearDown(() {
        controller.dispose();
        source.dispose();
        source.session.dispose();
      });

      final start = original.indexOf('Target passage.');
      final end = start + 'Target passage.'.length;
      final selection = AiSelection(start, end, 0, original);

      // Editing inside the selection invalidates it.
      controller.applyReviewedText(
        original.replaceFirst('Target passage.', 'Target changed.'),
        expectedRevision: 0,
      );
      await expectLater(
        AiDocumentSnapshot.capture(workspace.store, controller, selection),
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            AppErrorCode.aiContextChanged,
          ),
        ),
      );

      // Pasting an identical anchored copy makes re-location ambiguous and fails closed.
      controller.applyReviewedText(
        '$original\n\n$original',
        expectedRevision: controller.source.session.revision,
      );
      await expectLater(
        AiDocumentSnapshot.capture(workspace.store, controller, selection),
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            AppErrorCode.aiContextChanged,
          ),
        ),
      );
    });

    test('zero misalignment: duplicate deletion, adjacent word edit, and delete+paste never rebind or restore', () {
      // 1) Deleting paragraph at offset 0 when a duplicate exists later MUST fail closed.
      const duplicated = 'SAME_PARAGRAPH\nSAME_PARAGRAPH\n';
      final firstCopy = AiSelection(0, 'SAME_PARAGRAPH'.length, 0, duplicated);
      expect(firstCopy.transformForEdit('SAME_PARAGRAPH\n', 1), isNull);
      expect(firstCopy.resolveIn('SAME_PARAGRAPH\n', 1), isNull);

      // 2) Typing onto the boundary of a selected word invalidates it.
      const words = 'foo bar baz';
      final bar = AiSelection(4, 7, 0, words);
      expect(bar.transformForEdit('foo bars baz', 1), isNull);
      expect(bar.transformForEdit('foo rebar baz', 1), isNull);

      // 3) Live ChatSession tracking handles sequential disjoint edits on both sides,
      //    and permanently expires authorization on delete so pasting back NEVER restores it.
      const doc = 'Intro\n\nTarget rule.\n\nFooter';
      final start = doc.indexOf('Target rule.');
      final end = start + 'Target rule.'.length;
      final chat = ChatSession('/tmp/ws')
        ..updateIndex(['doc.md'])
        ..attachSelection('doc.md', AiSelection(start, end, 0, doc));
      addTearDown(chat.dispose);

      // Edit strictly before selection.
      const editBefore = 'Updated Intro\n\nTarget rule.\n\nFooter';
      chat.syncDocumentSelection('doc.md', editBefore, 1);
      final afterBefore = chat.selectionFor('doc.md');
      expect(afterBefore, isNotNull);
      expect(
        editBefore.substring(afterBefore!.start, afterBefore.end),
        'Target rule.',
      );
      expect(chat.invalidReferences, isEmpty);

      // Edit strictly after selection.
      const editBoth = 'Updated Intro\n\nTarget rule.\n\nExpanded Footer';
      chat.syncDocumentSelection('doc.md', editBoth, 2);
      final afterBoth = chat.selectionFor('doc.md');
      expect(afterBoth, isNotNull);
      expect(
        editBoth.substring(afterBoth!.start, afterBoth.end),
        'Target rule.',
      );
      expect(chat.invalidReferences, isEmpty);

      // Delete selection -> expires immediately.
      const deleted = 'Updated Intro\n\n\n\nExpanded Footer';
      chat.syncDocumentSelection('doc.md', deleted, 3);
      expect(chat.selectionFor('doc.md'), isNull);
      expect(chat.invalidReferences, contains('doc.md'));

      // Paste exact same text back -> NEVER restores authorization!
      chat.syncDocumentSelection('doc.md', editBoth, 4);
      expect(chat.selectionFor('doc.md'), isNull);
      expect(chat.invalidReferences, contains('doc.md'));
    });
  });
}
