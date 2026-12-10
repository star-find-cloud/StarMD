import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/document_drafts.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';

import 'support/isolated_workspace.dart';

void main() {
  WidgetController.hitTestWarningShouldBeFatal = true;
  testWidgets(
    'external version comparison cancels safely and replaces only on explicit choice',
    (tester) async {
      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      tester.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      Future<void> io(Future<void> Function() action) async {
        await tester.runAsync(() async {
          await action();
          await Future<void>.delayed(const Duration(milliseconds: 450));
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
      }

      Future<void> click(Finder finder) => io(() => tester.tap(finder));
      await io(() async {
        await fixture.store.import('a.md', utf8.encode('original\r\n'));
        await tester.pumpWidget(StarMdApp(store: fixture.store));
      });
      await click(find.text('a.md').first);
      final source = tester
          .widget<LiveDocumentEditor>(find.byType(LiveDocumentEditor))
          .controller
          .source;
      await io(() async {
        source.text = 'draft\n';
        await File('${fixture.store.root.path}/a.md')
            .writeAsString('external\r\n');
      });
      await click(find.text('Save'));
      expect(find.text('draft\r\n'), findsOneWidget);
      expect(find.text('external\r\n'), findsOneWidget);
      await click(find.text('Cancel'));
      expect(source.session.text, 'draft\r\n');
      expect(source.session.dirty, isTrue);
      expect(
        await tester.runAsync(
          () => File('${fixture.store.root.path}/a.md').readAsString(),
        ),
        'external\r\n',
      );
      await click(find.text('Compare with disk'));
      await io(() async {
        source.text = 'newer draft\n';
      });
      await click(find.text('Discard draft and use disk'));
      expect(source.session.text, 'newer draft\r\n');
      expect(source.session.dirty, isTrue);
      await click(find.text('Compare with disk'));
      await click(find.text('Discard draft and use disk'));
      await click(find.text('Confirm'));
      final replacement = tester
          .widget<LiveDocumentEditor>(find.byType(LiveDocumentEditor))
          .controller
          .source;
      expect(replacement.session.text, 'external\r\n');
      expect(replacement.session.dirty, isFalse);
      final journal = (await tester.runAsync(
        () async => DraftStore(
          File(
            '${WorkspaceManager(fixture.store).managed.path}/document-drafts.json',
          ),
        ),
      ))!;
      expect(await tester.runAsync(() => journal.list(fixture.store)), isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'missing-file recovery stays visible and can be saved as a new copy',
    (tester) async {
      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      tester.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      Future<void> io(Future<void> Function() action) async {
        await tester.runAsync(() async {
          await action();
          await Future<void>.delayed(const Duration(milliseconds: 450));
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
      }

      Future<void> click(Finder finder) => io(() => tester.tap(finder));
      final journal = (await tester.runAsync(
        () async => DraftStore(
          File(
            '${WorkspaceManager(fixture.store).managed.path}/document-drafts.json',
          ),
        ),
      ))!;
      await io(() async {
        await fixture.store.import('missing.md', utf8.encode('original'));
        final session = await fixture.store.open('missing.md');
        session.edit('preserved 中文');
        await journal.put(DocumentDraft.capture(fixture.store, session));
        session.dispose();
        await File('${fixture.store.root.path}/missing.md').delete();
        await tester.pumpWidget(StarMdApp(store: fixture.store));
      });
      await click(find.byKey(const ValueKey('draft-hub')));
      await click(find.text('missing.md'));
      expect(find.text('The file no longer exists on disk.'), findsOneWidget);
      await click(find.text('Restore draft'));
      await click(find.text('Save a new copy'));
      await tester.enterText(find.byType(TextField), 'recovered.md');
      await click(find.text('Confirm'));
      expect(
        await tester.runAsync(
          () => File('${fixture.store.root.path}/recovered.md').readAsString(),
        ),
        'preserved 中文',
      );
      expect(
        (await tester.runAsync(() => journal.list(fixture.store)))!.single.path,
        'missing.md',
      );
      expect(
        await tester.runAsync(
          () => File('${fixture.store.root.path}/missing.md').exists(),
        ),
        isFalse,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );
  testWidgets(
    'exit waits for backup and is cancelled when the journal is read-only',
    (tester) async {
      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      tester.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      Future<void> io(Future<void> Function() action) async {
        await tester.runAsync(() async {
          await action();
          await Future<void>.delayed(const Duration(milliseconds: 450));
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
      }

      await io(() async {
        await WorkspaceManager(fixture.store).load();
        await fixture.store.import('exit.md', utf8.encode('original'));
        await tester.pumpWidget(StarMdApp(store: fixture.store));
      });
      await io(() => tester.tap(find.text('exit.md').first));
      final source = tester
          .widget<LiveDocumentEditor>(find.byType(LiveDocumentEditor))
          .controller
          .source;
      await io(() async {
        source.text = 'first';
      });
      final path =
          '${WorkspaceManager(fixture.store).managed.path}/document-drafts.json';
      await io(() async {
        expect((await Process.run('attrib', ['+R', path])).exitCode, 0);
      });
      try {
        await io(() async {
          source.text = 'latest';
        });
        expect(
          await tester.runAsync(tester.binding.handleRequestAppExit),
          AppExitResponse.cancel,
        );
        expect(source.session.dirty, isTrue);
        expect(
          await tester.runAsync(
            () => File('${fixture.store.root.path}/exit.md').readAsString(),
          ),
          'original',
        );
      } finally {
        await tester.runAsync(() async {
          expect((await Process.run('attrib', ['-R', path])).exitCode, 0);
        });
      }
      expect(
        await tester.runAsync(tester.binding.handleRequestAppExit),
        AppExitResponse.exit,
      );
      await tester.pumpWidget(const SizedBox());
    },
    skip: !Platform.isWindows,
  );
}
