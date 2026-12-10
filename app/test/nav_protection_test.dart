import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/files/document_drafts.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';

import 'support/isolated_workspace.dart';

void main() {
  testWidgets(
    'pending drafts protect both ends of a rename and only their own deletion',
    (tester) async {
      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      tester.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      await tester.binding.setSurfaceSize(const Size(1100, 950));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = fixture.store;
      late final DraftStore journal;
      await tester.runAsync(() async {
        journal = DraftStore(
          File('${WorkspaceManager(store).managed.path}/document-drafts.json'),
        );
        for (final name in ['a.md', 'b.md', 'missing.md']) {
          final file = await File('${store.root.path}/$name')
              .writeAsString('disk');
          if (name == 'b.md') continue;
          final session = await store.open(name);
          session.edit('draft $name');
          await journal.put(DocumentDraft.capture(store, session));
          session.dispose();
          if (name == 'missing.md') await file.delete();
        }
        await tester.pumpWidget(StarMdApp(store: store));
      });
      Future<void> settle() async {
        for (var i = 0; i < 100; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
          if (find.byType(LinearProgressIndicator).evaluate().isEmpty) return;
        }
        fail('File operation did not settle');
      }

      Future<void> action(String path, String? rename) async {
        await tester.runAsync(
          () => tester.tap(find.byKey(ValueKey('file-menu:$path'))),
        );
        await tester.pumpAndSettle();
        await tester.runAsync(() async {
          await tester.tap(
            find.text(rename == null ? 'Delete file' : 'Rename'),
          );
        });
        for (
          var i = 0;
          i < 100 && find.text('Confirm').evaluate().isEmpty;
          i++
        ) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump();
        }
        await tester.pump(const Duration(milliseconds: 350));
        if (rename != null) {
          await tester.enterText(find.byType(TextField), rename);
        }
        await tester.runAsync(() => tester.tap(find.text('Confirm')));
        await settle();
      }

      await settle();
      for (final (path, rename) in [
        ('a.md', 'renamed.md'),
        ('b.md', 'missing.md'),
        ('a.md', null),
      ]) {
        await action(path, rename);
        expect(
          find.textContaining('resolve the outstanding drafts'),
          findsOneWidget,
        );
        ScaffoldMessenger.of(
          tester.element(find.byKey(ValueKey('file-menu:$path'))),
        ).hideCurrentSnackBar();
        await tester.pumpAndSettle();
        expect(await tester.runAsync(store.list), ['a.md', 'b.md']);
      }
      await action('b.md', null);
      expect(await tester.runAsync(store.list), ['a.md']);
      expect(
        (await tester.runAsync(() => journal.list(store)))!.map((d) => d.text),
        ['draft a.md', 'draft missing.md'],
      );
      await tester.pumpWidget(const SizedBox());
    },
  );
}
