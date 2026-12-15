import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_editor.dart';

import 'support/legacy_journal.dart';

import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/l10n/strings.dart';
import 'package:starmd/main.dart';

import 'support/isolated_workspace.dart';
import 'support/private_backups.dart';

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
        await WorkspaceManager(fixture.store).load();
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
      await click(find.text(Strings(false).get('useDisk')));
      expect(source.session.text, 'newer draft\r\n');
      expect(source.session.dirty, isTrue);
      await click(find.text('Compare with disk'));
      await click(find.text(Strings(false).get('useDisk')));
      await click(find.text('Confirm'));
      final replacement = tester
          .widget<LiveDocumentEditor>(find.byType(LiveDocumentEditor))
          .controller
          .source;
      expect(replacement.session.text, 'external\r\n');
      expect(replacement.session.dirty, isFalse);
      final managed = WorkspaceManager(fixture.store).managed;
      expect(await tester.runAsync(() => privateBackups(managed)), isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final race in [false, true]) {
    testWidgets(
      race
          ? 'a file created during confirmation wins over missing-file recovery'
          : 'confirmed recovery recreates the original in its authorized folder',
      (tester) async {
        final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
        addTearDown(fixture.dispose);
        tester.platformDispatcher.localesTestValue = const [Locale('en')];
        addTearDown(tester.platformDispatcher.clearLocalesTestValue);
        final manager = WorkspaceManager(fixture.store);
        const path = 'stories/missing.md';
        const text = 'preserved 中文  \r\n';
        final restored = [239, 187, 191, ...utf8.encode(text)];
        late final File target;
        await tester.runAsync(() async {
          final folder = await Directory('${fixture.container.path}/external')
              .create();
          final store = await manager.openDirectory(folder.path);
          await store.createDirectory('stories');
          await store.import(path, [
            239,
            187,
            191,
            ...utf8.encode('original\r\n'),
          ]);
          final session = await store.open(path);
          session.edit(text);
          await DraftStore(File('${manager.managed.path}/document-drafts.json'))
              .put(DocumentDraft.capture(store, session));
          session.dispose();
          target = File('${store.root.path}/$path');
          await target.delete();
          await tester.pumpWidget(StarMdApp(store: fixture.store));
        });

        Future<void> waitFor(Finder finder) async {
          for (var i = 0; i < 100; i++) {
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 35)),
            );
            await tester.pump(const Duration(milliseconds: 50));
            if (finder.evaluate().isNotEmpty) {
              await tester.pump(const Duration(milliseconds: 350));
              return;
            }
          }
          fail('Missing expected recovery step: $finder');
        }

        Future<void> click(String key) async {
          final button = find.byKey(ValueKey(key));
          await waitFor(button.hitTestable());
          await tester.runAsync(() => tester.tap(button));
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 350));
        }

        await waitFor(
          find.byWidgetPredicate(
            (widget) =>
                widget is ListTile &&
                widget.key == const ValueKey('backup-hub') &&
                widget.onTap != null,
          ),
        );
        await click('backup-hub');
        await click('backup-$path-recovery');
        final restore = find.byKey(const ValueKey('backup-restore'));
        await waitFor(restore);
        expect(
          find.textContaining('preserved 中文', findRichText: true),
          findsWidgets,
        );
        expect(tester.widget<ButtonStyleButton>(restore).onPressed, isNotNull);
        await click('backup-restore');
        await waitFor(find.byKey(const ValueKey('backup-confirm')));
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text(path),
          ),
          findsOneWidget,
        );
        expect(await tester.runAsync(target.exists), isFalse);
        final external = utf8.encode('another editor\n');
        if (race) {
          await tester.runAsync(
            () => target.writeAsBytes(external, flush: true),
          );
        }
        await click('backup-confirm');
        final editor = find.byType(LiveDocumentEditor);
        if (race) {
          await waitFor(
            find.text(Strings(false).error(AppErrorCode.fileChangedExternally)),
          );
          expect(await tester.runAsync(target.readAsBytes), external);
          expect(editor, findsNothing);
          expect(await tester.runAsync(() => privateBackups(manager.managed)), [
            (path: path, kind: 'recovery', text: text),
          ]);
        } else {
          await waitFor(editor);
          final session = tester
              .widget<LiveDocumentEditor>(editor)
              .controller
              .source
              .session;
          expect(session.path, path);
          expect(session.text, text);
          expect(session.dirty, isFalse);
          expect(session.hasBom, isTrue);
          expect(await tester.runAsync(target.readAsBytes), restored);
        }
        final files = await tester.runAsync(
          () => target.parent
              .list()
              .map((file) => file.uri.pathSegments.last)
              .toList(),
        );
        expect(files, ['missing.md']);
        await waitFor(find.byWidgetPredicate((widget) => widget is Scaffold));
        expect(
          await tester.runAsync(tester.binding.handleRequestAppExit),
          AppExitResponse.exit,
        );
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
  testWidgets(
    'exit waits for backup and is cancelled when the private index is read-only',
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
          '${WorkspaceManager(fixture.store).managed.path}/backups/index.json';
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
      final entries = await tester.runAsync(
        () => privateBackups(WorkspaceManager(fixture.store).managed),
      );
      expect(entries!.single.text, 'latest');
      await tester.pumpWidget(const SizedBox());
    },
    skip: !Platform.isWindows,
  );
}
