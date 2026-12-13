import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_scope.dart';
import 'package:starmd/ai/pending_proposal_store.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/ui/ai_review_dialogs.dart';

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
  });

  group('AG09 pending proposal persistence across restart', () {
    test('restores unchanged files for review/apply and skips modified files without storing full source', () async {
      final workspace = await IsolatedWorkspace.create();
      addTearDown(workspace.dispose);
      final storeDir = Directory(
        '${workspace.container.path}/pending-proposals',
      );
      const mapText = '# Map\nUNTOUCHED_MAP_BODY\nold map rule\n';
      const enemyText = '# Enemy\nUNTOUCHED_ENEMY_BODY\nold enemy rule\n';
      await workspace.store.import('map.md', utf8.encode(mapText));
      await workspace.store.import('enemy.md', utf8.encode(enemyText));

      Future<LiveDocumentController> openDoc(String path) async {
        final s = SourceTextController(await workspace.store.open(path));
        final c = await LiveDocumentController.create(s);
        addTearDown(() {
          c.dispose();
          s.dispose();
          s.session.dispose();
        });
        return c;
      }

      // Process 1: create two pending proposals and persist them.
      final mapCtrl1 = await openDoc('map.md');
      final enemyCtrl1 = await openDoc('enemy.md');
      final mapSnap1 = await AiDocumentSnapshot.capture(
        workspace.store,
        mapCtrl1,
        null,
      );
      final enemySnap1 = await AiDocumentSnapshot.capture(
        workspace.store,
        enemyCtrl1,
        null,
      );
      final proposals = AiEditProposal.validateEdits(
        const [
          {
            'path': 'map.md',
            'old_text': 'old map rule',
            'new_text': 'new map rule',
          },
          {
            'path': 'enemy.md',
            'old_text': 'old enemy rule',
            'new_text': 'new enemy rule',
          },
        ],
        [mapSnap1, enemySnap1],
      );

      final store1 = PendingProposalStore(storeDir);
      await store1.save(
        workspaceRoot: workspace.store.root.absolute.path,
        sessionId: 'chat-0123456789abcdef0123456789abcdef',
        turnIndex: 0,
        proposals: proposals,
      );

      // Verify on-disk payload has no full source copies.
      final key = PendingProposalStore.keyFor(
        workspaceRoot: workspace.store.root.absolute.path,
        sessionId: 'chat-0123456789abcdef0123456789abcdef',
        turnIndex: 0,
      );
      final diskRaw = await File('${storeDir.path}/$key.json').readAsString();
      expect(diskRaw, isNot(contains('UNTOUCHED_MAP_BODY')));
      expect(diskRaw, isNot(contains('UNTOUCHED_ENEMY_BODY')));

      // Modify enemy.md externally before restart; leave map.md unchanged.
      await (await workspace.store.resolve('enemy.md'))
          .writeAsString('# Enemy\nexternally modified\n', flush: true);

      // Process 2: fresh store & controllers.
      final store2 = PendingProposalStore(storeDir);
      final controllers2 = <String, LiveDocumentController>{};
      Future<LiveDocumentController> doc2(String path) async =>
          controllers2[path] ??= await openDoc(path);

      // Unauthorized restore returns empty.
      expect(
        await store2.restore(
          store: workspace.store,
          document: doc2,
          authorized: () => false,
          sessionId: 'chat-0123456789abcdef0123456789abcdef',
          turnIndex: 0,
        ),
        isEmpty,
      );

      // Authorized restore recovers only untouched map.md, skipping edited enemy.md.
      final restored = await store2.restore(
        store: workspace.store,
        document: doc2,
        authorized: () => true,
        sessionId: 'chat-0123456789abcdef0123456789abcdef',
        turnIndex: 0,
      );
      expect(restored, hasLength(1));
      expect(restored.single.snapshot.path, 'map.md');
      restored.single.applyValidatedDraft(controllers2['map.md']!);
      expect(
        controllers2['map.md']!.source.session.text,
        contains('new map rule'),
      );

      // Tampered checksum safely returns empty.
      await File('${storeDir.path}/$key.json')
          .writeAsString('{"version":1,"sha256":"bad","data":{}}');
      expect(
        await store2.restore(
          store: workspace.store,
          document: doc2,
          authorized: () => true,
          sessionId: 'chat-0123456789abcdef0123456789abcdef',
          turnIndex: 0,
        ),
        isEmpty,
      );
    });
  });

  testWidgets(
    'AG09 AiBatchPatchReviewDialog applies only checked proposals and rejects checked proposals',
    (tester) async {
      final workspace = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(workspace.dispose);
      late SourceTextController sA, sB;
      late LiveDocumentController cA, cB;
      late List<AiEditProposal> proposals;
      await tester.runAsync(() async {
        await workspace.store.import('a.md', utf8.encode('alpha old'));
        await workspace.store.import('b.md', utf8.encode('beta old'));
        sA = SourceTextController(await workspace.store.open('a.md'));
        cA = await LiveDocumentController.create(sA);
        sB = SourceTextController(await workspace.store.open('b.md'));
        cB = await LiveDocumentController.create(sB);
        final snapA = await AiDocumentSnapshot.capture(
          workspace.store,
          cA,
          null,
        );
        final snapB = await AiDocumentSnapshot.capture(
          workspace.store,
          cB,
          null,
        );
        proposals = AiEditProposal.validateEdits(
          const [
            {'path': 'a.md', 'old_text': 'alpha old', 'new_text': 'alpha new'},
            {'path': 'b.md', 'old_text': 'beta old', 'new_text': 'beta new'},
          ],
          [snapA, snapB],
        );
      });
      addTearDown(() {
        cA.dispose();
        sA.dispose();
        sA.session.dispose();
        cB.dispose();
        sB.dispose();
        sB.session.dispose();
      });

      final applied = <String>[];
      final rejected = <String>[];

      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => showDialog<bool>(
                  context: context,
                  builder: (_) => AiBatchPatchReviewDialog(
                    proposals: proposals,
                    apply: (p) async {
                      p.applyValidatedDraft(p.snapshot.controller);
                      applied.add(p.snapshot.path);
                    },
                    reject: (p) {
                      p.reject();
                      rejected.add(p.snapshot.path);
                    },
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );

      // Open dialog, uncheck a.md, apply selected -> only b.md applies.
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('a.md'));
      await tester.pump();
      await tester.tap(find.text('Apply selected'));
      await tester.pumpAndSettle();

      expect(applied, ['b.md']);
      expect(proposals[0].pending, isTrue);
      expect(proposals[1].applied, isTrue);
      expect(cA.source.session.text, 'alpha old');
      expect(cB.source.session.text, 'beta new');
      expect(rejected, isEmpty);

      // Re-open dialog with remaining pending proposal and reject it.
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Reject selected'));
      await tester.pumpAndSettle();
      expect(rejected, ['a.md']);
      expect(proposals[0].rejected, isTrue);
    },
  );
}
