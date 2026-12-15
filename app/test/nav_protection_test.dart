import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/legacy_journal.dart';

import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';

import 'support/isolated_workspace.dart';
import 'support/private_backups.dart';

void main() {
  testWidgets(
    'archived backups do not block renaming, reusing a path or deleting a file',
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
      await action('a.md', 'renamed.md');
      expect(
        await tester.runAsync(store.list),
        unorderedEquals(['renamed.md', 'b.md']),
      );
      await action('b.md', 'missing.md');
      expect(
        await tester.runAsync(store.list),
        unorderedEquals(['renamed.md', 'missing.md']),
      );
      await action('missing.md', null);
      expect(await tester.runAsync(store.list), ['renamed.md']);
      final entries = (await tester.runAsync(
        () => privateBackups(journal.file.parent),
      ))!;
      expect(
        entries,
        unorderedEquals([
          (path: 'a.md', text: 'draft a.md', kind: 'recovery'),
          (path: 'missing.md', text: 'draft missing.md', kind: 'recovery'),
        ]),
      );
      expect(await tester.runAsync(journal.file.exists), isFalse);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
