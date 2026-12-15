import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/document_backups.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/l10n/strings.dart';
import 'package:starmd/main.dart';
import 'package:starmd/models/preferences_store.dart';

import 'support/isolated_workspace.dart';
import 'support/legacy_journal.dart';
import 'support/private_backups.dart';

void main() {
  WidgetController.hitTestWarningShouldBeFatal = true;
  final hub = find.byKey(const ValueKey('backup-hub'));
  final restore = find.byKey(const ValueKey('backup-restore'));
  final recovery = find.byKey(const ValueKey('backup-note.md-recovery'));

  for (final readOnly in [true, false]) {
    final failure = readOnly ? 'read-only provider' : 'unreadable disk version';
    testWidgets('save a copy preserves edits and the $failure', (tester) async {
      final app = await _Hub.create(tester, chinese: !readOnly);
      final strings = Strings(!readOnly);
      final copy = find.text(strings.get('saveDocumentCopy'));
      final original = utf8.encode('original');
      const uri = 'content://provider/document/7';
      var attempts = 0;
      if (readOnly) {
        final messenger = tester.binding.defaultBinaryMessenger;
        addTearDown(
          () => messenger.setMockMethodCallHandler(filesChannel, null),
        );
        messenger.setMockMethodCallHandler(filesChannel, (call) async {
          if (call.method == 'pick') return {'name': 'note.md', 'uri': uri};
          expect(call.arguments['uri'], uri);
          if (call.method == 'linkedDocumentMissing') return false;
          if (call.method == 'readLinkedDocument') return original;
          expect(call.method, 'writeLinkedDocument');
          expect(call.arguments['baseline'], original);
          attempts++;
          throw PlatformException(code: 'readonly');
        });
      }
      await app.launch();
      if (readOnly) {
        await app.tap(find.byTooltip('Import document'));
        await app.tap(find.text('Local import'));
      } else {
        await app.tap(find.text('note.md'));
      }
      await app.waitFor(app.editor);
      final source = app.current.controller.source;
      const edited = '保留这次修改\n';
      await tester.runAsync(() async {
        source.text = edited;
      });
      await tester.pump();
      expect(source.session.dirty, isTrue);
      expect(copy, findsNothing);
      const invalid = [255, 254, 255];
      if (readOnly) {
        await app.tap(find.text('Save'));
        await app.waitFor(
          find.textContaining(strings.error(AppErrorCode.linkReadOnly)),
        );
      } else {
        await tester.runAsync(
          () => app.note.writeAsBytes(invalid, flush: true),
        );
        await app.waitFor(find.text(strings.get('externalUnreadable')));
      }
      expect(copy, findsOneWidget);
      await app.tap(copy);
      await app.tap(find.text(strings.get('confirm')));
      final saved = File(p.join(app.local.root.path, 'note (1).md'));
      expect(await tester.runAsync(saved.readAsString), edited);
      expect(
        await tester.runAsync(app.note.readAsBytes),
        readOnly ? utf8.encode('base') : invalid,
      );
      expect(attempts, readOnly ? 1 : 0);
      expect(source.session.dirty, isTrue);
      expect(source.session.text, edited);
      await app.close();
    }, skip: !Platform.isWindows);
  }

  for (final provider in [false, true]) {
    final source = provider ? 'content URI' : 'local file';
    for (final changed in [false, true]) {
      testWidgets(
        'linked $source ${changed ? 'rejects an edit during confirmation' : 'restores the original and refreshes the editor'}',
        (tester) async {
          final app = await _Hub.create(tester);
          final file = File(p.join(app.local.root.parent.path, 'note.md'));
          const uri =
              'content://provider/document/42?token=query-marker#private-fragment';
          final link = LinkedDocument.fromMap({
            'name': 'note.md',
            if (provider) 'uri': uri else 'path': file.path,
          });
          const initial = 'linked version\r\n';
          const backup = 'restored  中文\r\n';
          final bytes = utf8.encode('\uFEFF$backup');
          final external = utf8.encode('external change\n');
          var disk = utf8.encode(initial);
          var writes = 0;
          if (provider) {
            final messenger = tester.binding.defaultBinaryMessenger;
            addTearDown(
              () => messenger.setMockMethodCallHandler(filesChannel, null),
            );
            messenger.setMockMethodCallHandler(filesChannel, (call) async {
              expect(call.arguments['uri'], uri);
              if (call.method == 'linkedDocumentMissing') return false;
              if (call.method == 'readLinkedDocument') return disk;
              expect(call.method, 'writeLinkedDocument');
              expect(call.arguments['baseline'], disk);
              writes++;
              disk = call.arguments['bytes'] as Uint8List;
              return null;
            });
          }
          await tester.runAsync(() async {
            if (!provider) await file.writeAsBytes(disk);
            final managed = WorkspaceManager(app.local).managed;
            await LinkedDocumentIndex(
              managed,
              app.local.queue,
            ).remember('local', link);
            await DocumentBackups(managed).protect(
              app.local.root.path,
              link.key,
              bytes,
              name: link.name,
              previous: true,
            );
          });
          final target = provider ? 'note.md\nprovider/document/42' : file.path;
          void checkTarget() {
            expect(find.text(target), findsWidgets);
            expect(find.textContaining('query-marker'), findsNothing);
            expect(find.textContaining('private-fragment'), findsNothing);
          }

          await app.launch();
          await app.tap(hub);
          final row = find.byKey(ValueKey('backup-${link.key}-previous'));
          await app.waitFor(row);
          checkTarget();
          await app.tap(row);
          await app.waitFor(restore);
          checkTarget();
          expect(find.text(initial), findsOneWidget);
          expect(find.text(backup), findsOneWidget);
          expect(
            tester.widget<ButtonStyleButton>(restore).onPressed,
            isNotNull,
          );
          await app.tap(restore);
          final confirm = find.byKey(const ValueKey('backup-confirm'));
          await app.waitFor(confirm);
          checkTarget();
          expect(writes, 0);
          if (changed) {
            if (provider) {
              disk = external;
            } else {
              await tester.runAsync(
                () => file.writeAsBytes(external, flush: true),
              );
            }
          }
          await app.tap(confirm);
          if (changed) {
            await app.waitFor(
              find.text(
                Strings(false).error(AppErrorCode.fileChangedExternally),
              ),
            );
            expect(app.editor, findsNothing);
          } else {
            await app.waitFor(app.editor);
            final session = app.current.controller.source.session;
            expect(session.path, link.key);
            expect(session.text, backup);
            expect(session.hasBom, isTrue);
            expect(session.dirty, isFalse);
            expect(session.baselineBytes, bytes);
            expect(
              (await app.copies()).map((entry) => entry.text),
              contains(initial),
            );
          }
          expect(writes, provider && !changed ? 1 : 0);
          expect(
            provider ? disk : await tester.runAsync(file.readAsBytes),
            changed ? external : bytes,
          );
          expect(await tester.runAsync(app.note.readAsString), 'base');
          expect(
            (await app.copies()).map((entry) => entry.text),
            contains(backup),
          );
          await app.close();
        },
      );
    }
  }

  testWidgets('backup entry stays available before editing and after saving', (
    tester,
  ) async {
    final app = await _Hub.create(tester);
    await app.launch();
    await app.tap(hub);
    await app.waitFor(find.text(Strings(false).get('backupEmpty')));
    await app.back();
    await app.tap(find.text('note.md'));
    await app.waitFor(app.editor);
    final controller = app.current.controller;
    await tester.runAsync(() async {
      controller.source.text = 'unsaved text';
    });
    await app.back();
    await app.tap(hub);
    final editing = find.byKey(const ValueKey('backup-note.md-editing'));
    await app.waitFor(editing);
    expect(await app.copies(), [
      (path: 'note.md', text: 'unsaved text', kind: 'editing'),
    ]);
    expect(await tester.runAsync(app.note.readAsString), 'base');
    await app.back();
    await app.tap(find.text('note.md'));
    await app.waitFor(app.editor);
    expect(app.current.controller, same(controller));
    await app.tap(find.widgetWithText(FilledButton, 'Save'));
    await app.until(() => !controller.source.session.dirty);
    await app.back();
    await app.tap(hub);
    await app.waitFor(find.byKey(const ValueKey('backup-note.md-previous')));
    expect(editing, findsNothing);
    expect(await app.copies(), [
      (path: 'note.md', text: 'base', kind: 'previous'),
    ]);
    expect(await tester.runAsync(app.note.readAsString), 'unsaved text');
    await app.close();
  });

  testWidgets('the backup list only shows the active project’s namesake', (
    tester,
  ) async {
    final app = await _Hub.create(tester);
    await app.seed(app.local, 'local edit');
    await app.seed(app.other, 'other edit');
    await app.launch();
    await app.tap(hub);
    await app.waitFor(recovery);
    expect(recovery, findsOneWidget);
    await app.tap(recovery);
    await app.waitFor(find.textContaining('local edit', findRichText: true));
    expect(find.textContaining('other edit', findRichText: true), findsNothing);
    await app.back();
    await app.returnToDocuments();
    await app.tap(find.byKey(ValueKey('workspace-root:${app.otherId}')));
    await app.waitFor(find.text('other.md'));
    await app.tap(hub);
    await app.waitFor(recovery);
    expect(recovery, findsOneWidget);
    await app.tap(recovery);
    await app.waitFor(find.textContaining('other edit', findRichText: true));
    expect(find.textContaining('local edit', findRichText: true), findsNothing);
    expect(await tester.runAsync(app.note.readAsString), 'base');
    expect(await tester.runAsync(app.otherNote.readAsString), 'other base');
    await app.close();
  });

  testWidgets(
    'unsaved edits prevent replacing a document from an older backup',
    (tester) async {
      final app = await _Hub.create(tester);
      await app.seed(app.local, 'historical copy');
      await app.launch();
      await app.tap(find.text('note.md'));
      await app.waitFor(app.editor);
      final source = app.current.controller.source;
      await tester.runAsync(() async {
        source.text = 'local in progress';
      });
      await app.back();
      await app.tap(hub);
      await app.tap(recovery);
      await app.waitFor(restore);
      expect(tester.widget<ButtonStyleButton>(restore).onPressed, isNull);
      expect(source.session.dirty, isTrue);
      expect(source.session.text, 'local in progress');
      expect(await tester.runAsync(app.note.readAsString), 'base');
      expect(
        (await app.copies()).map((entry) => entry.text),
        unorderedEquals(['historical copy', 'local in progress']),
      );
      await app.close();
    },
  );

  testWidgets('an unreadable original allows only preview', (tester) async {
    final app = await _Hub.create(tester);
    await app.seed(app.local, 'recover this text');
    const invalid = [0xff, 0xfe, 0xff];
    await tester.runAsync(() => app.note.writeAsBytes(invalid));
    await app.launch();
    await app.tap(hub);
    await app.tap(recovery);
    await app.waitFor(restore);
    expect(
      find.textContaining('recover this text', findRichText: true),
      findsWidgets,
    );
    expect(tester.widget<ButtonStyleButton>(restore).onPressed, isNull);
    expect(await tester.runAsync(app.note.readAsBytes), invalid);
    expect((await app.copies()).single.text, 'recover this text');
    await app.close();
  });

  testWidgets('cancelling confirmation preserves the externally changed file', (
    tester,
  ) async {
    final app = await _Hub.create(tester);
    await app.seed(app.local, 'mine');
    await tester.runAsync(() => app.note.writeAsString('external edit'));
    await app.launch();
    await app.tap(hub);
    await app.tap(recovery);
    await app.waitFor(restore);
    expect(find.textContaining('mine', findRichText: true), findsWidgets);
    await app.tap(restore);
    await app.waitFor(find.byKey(const ValueKey('backup-confirm')));
    await app.tap(find.text('Cancel'));
    expect(await tester.runAsync(app.note.readAsString), 'external edit');
    expect((await app.copies()).single.text, 'mine');
    expect(app.editor, findsNothing);
    await app.close();
  });

  testWidgets(
    'Chinese dark narrow preview keeps a long missing path readable',
    (tester) async {
      final app = await _Hub.create(tester, chinese: true);
      const path =
          '很长的目录名称/子目录有很多层/用于检查文件所在位置的显示/这是一个很长很长的文档名称用于验证备份列表在窄屏下仍然能够阅读和点击.md';
      final draft = DocumentDraft(
        app.local.root.path,
        path,
        utf8.encode('原文'),
        '恢复内容',
        1,
      );
      await tester.runAsync(() => app.journal.put(draft));
      await app.launch();
      await app.tap(hub);
      final row = find.byKey(const ValueKey('backup-$path-recovery'));
      await app.waitFor(row);
      expect(Theme.of(tester.element(row)).brightness, Brightness.dark);
      expect(find.textContaining(path), findsWidgets);
      await app.tap(row);
      await app.waitFor(restore);
      expect(find.textContaining('恢复内容', findRichText: true), findsWidgets);
      expect(tester.widget<ButtonStyleButton>(restore).onPressed, isNull);
      expect(tester.takeException(), isNull);
      await app.close();
    },
  );
}

class _Hub {
  _Hub(this.tester, this.local, this.other, this.otherId, this.journal);
  final WidgetTester tester;
  final DocumentStore local;
  final DocumentStore other;
  final String otherId;
  final DraftStore journal;

  File get note => File(p.join(local.root.path, 'note.md'));
  File get otherNote => File(p.join(other.root.path, 'note.md'));
  Finder get editor => find.byType(LiveDocumentEditor);
  LiveDocumentEditor get current => tester.widget<LiveDocumentEditor>(editor);
  static Future<_Hub> create(
    WidgetTester tester, {
    bool chinese = false,
  }) async {
    final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
    addTearDown(fixture.dispose);
    final language = chinese ? 'zh' : 'en';
    tester.platformDispatcher.localesTestValue = [Locale(language)];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await tester.binding.setSurfaceSize(
      chinese ? const Size(360, 780) : const Size(1100, 950),
    );
    addTearDown(() => tester.binding.setSurfaceSize(null));
    return (await tester.runAsync(() async {
      final manager = WorkspaceManager(fixture.store);
      final folder = await Directory(p.join(fixture.container.path, 'external'))
          .create();
      final other = await manager.openDirectory(folder.path, activate: false);
      final preferences = PreferencesStore(
        File(p.join(manager.managed.path, 'preferences.json')),
      );
      await preferences.load();
      await preferences.save(Preferences(language: language, dark: chinese));
      final app = _Hub(
        tester,
        fixture.store,
        other,
        manager.entryForRoot(folder.path)!.id,
        DraftStore(File(p.join(manager.managed.path, 'document-drafts.json'))),
      );
      await app.note.writeAsString('base');
      await app.otherNote.writeAsString('other base');
      await File(p.join(other.root.path, 'other.md'))
          .writeAsString('other file');
      return app;
    }))!;
  }

  Future<DocumentDraft> seed(DocumentStore store, String text) async =>
      (await tester.runAsync(() async {
        final session = await store.open('note.md');
        session.edit(text);
        final draft = DocumentDraft.capture(store, session);
        session.dispose();
        await journal.put(draft);
        return draft;
      }))!;

  Future<List<({String path, String text, String kind})>> copies() async =>
      (await tester.runAsync(() => privateBackups(journal.file.parent)))!;

  Future<void> launch() async {
    await tester.runAsync(() => tester.pumpWidget(StarMdApp(store: local)));
    await waitFor(find.byKey(const ValueKey('workspace-root:local')));
    await waitFor(
      find.byWidgetPredicate(
        (widget) =>
            widget is ListTile &&
            widget.key == const ValueKey('backup-hub') &&
            widget.onTap != null,
      ),
    );
    await settle();
  }

  Future<void> returnToDocuments() async {
    final hub = find.byKey(const ValueKey('backup-hub'));
    if (hub.evaluate().isEmpty) await back();
    await waitFor(hub);
  }

  Future<void> back() async {
    await tester.runAsync(tester.binding.handlePopRoute);
    await settle();
  }

  Future<void> tap(Finder finder) async {
    await waitFor(finder.hitTestable());
    await tester.runAsync(() => tester.tap(finder));
    await settle();
  }

  Future<void> settle() async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await until(
      () =>
          find.byType(LinearProgressIndicator).evaluate().isEmpty ||
          find.byType(AlertDialog).evaluate().isNotEmpty,
    );
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> waitFor(Finder finder) =>
      until(() => finder.evaluate().isNotEmpty);
  Future<void> until(bool Function() ready) async {
    for (var i = 0; i < 100; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 35)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      if (ready()) return;
    }
    fail(
      'Backup navigation did not reach the expected state: ${tester.widgetList<Text>(find.byType(Text)).map((w) => w.data).toList()}',
    );
  }

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  }
}
