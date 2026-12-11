import 'dart:async';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/gestures.dart' show kSecondaryMouseButton;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/document_drafts.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/l10n/strings.dart';
import 'package:starmd/main.dart';

import '../test/support/isolated_workspace.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('directory menus and recycle bin on Windows', (tester) async {
    final fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    final root = fixture.store.root;
    for (final name in ['Remove me', 'Restore me', 'Erase me']) {
      await fixture.store.createDirectory(name);
      await fixture.store.import('$name/file.md', [65]);
    }
    await tester.pumpWidget(StarMdApp(store: fixture.store));
    await tester.pumpAndSettle();
    final strings = Strings(
      Localizations.localeOf(tester.element(find.byType(Home))).languageCode ==
          'zh',
    );
    Future<void> tapKey(String key) async {
      await tester.tap(find.text(strings.get(key)).last);
      if (const {'delete', 'purgeDirectory', 'emptyTrash'}.contains(key)) {
        // The progress indicator stays active until the user answers the dialog.
        for (
          var frame = 0;
          frame < 40 && find.text(strings.get('confirm')).evaluate().isEmpty;
          frame++
        ) {
          await tester.pump(const Duration(milliseconds: 50));
        }
        await tester.pump(const Duration(milliseconds: 300));
      } else {
        await tester.pumpAndSettle();
      }
    }

    Future<void> recycle(String name) async {
      await tester.longPress(find.text(name));
      await tester.pumpAndSettle();
      await tapKey('delete');
      expect(find.textContaining('30'), findsOneWidget);
      await tapKey('confirm');
      expect(find.text(name), findsNothing);
    }

    Future<void> openBin() async {
      await tapKey('me');
      await tapKey('trash');
    }

    Future<void> toTree() async {
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await tester.tap(find.text('MD'));
      await tester.pumpAndSettle();
    }

    await tester.tap(
      find.text('Remove me'),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    await tapKey('removeDirectory');
    expect(find.text('Remove me'), findsNothing);
    expect(await Directory(p.join(root.path, 'Remove me')).exists(), isTrue);
    await recycle('Restore me');
    await recycle('Erase me');
    await openBin();
    Future<void> itemMenu(String name) async {
      await tester.tap(
        find.byKey(ValueKey('trash-actions:${p.join(root.path, name)}')),
      );
      await tester.pumpAndSettle();
    }

    await itemMenu('Restore me');
    await tapKey('restoreDirectory');
    expect(
      await File(p.join(root.path, 'Restore me', 'file.md')).readAsBytes(),
      [65],
    );
    await itemMenu('Erase me');
    await tapKey('purgeDirectory');
    await tapKey('confirm');
    expect(find.text(strings.get('trashEmpty')), findsOneWidget);
    await toTree();
    await recycle('Restore me');
    await openBin();
    await tapKey('emptyTrash');
    await tapKey('confirm');
    expect(find.text(strings.get('trashEmpty')), findsOneWidget);
    expect(await Directory(p.join(root.path, 'Restore me')).exists(), isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'background recycle keeps unrelated documents and project selection live',
    (tester) async {
      final fixture = await IsolatedWorkspace.create();
      final external = await IsolatedWorkspace.create();
      addTearDown(fixture.dispose);
      addTearDown(external.dispose);
      final store = _PausedDirectoryStore(fixture.store);
      await store.createDirectory('Victim');
      await store.import('Victim/note.md', [65]);
      await store.import('other.md', [66]);
      await external.store.import('replacement.md', [67]);
      final manager = WorkspaceManager(store);
      await manager.openDirectory(external.store.root.path);
      final otherId = manager.activeId;
      await manager.select('local');
      final drafts = DraftStore(
        File(p.join(manager.managed.path, 'document-drafts.json')),
      );
      await tester.pumpWidget(StarMdApp(store: store));
      final strings = Strings(
        Localizations.localeOf(tester.element(find.byType(Home)))
                .languageCode ==
            'zh',
      );
      Future<void> until(bool Function() ready) async {
        for (var i = 0; i < 500 && !ready(); i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }
        expect(ready(), isTrue);
      }

      Future<void> press(Finder finder) async {
        await until(() => finder.evaluate().isNotEmpty);
        await tester.ensureVisible(finder.first);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.tap(finder.first);
        await tester.pump(const Duration(milliseconds: 300));
      }

      Future<void> recycle(Finder target, {String? pause}) async {
        await until(() => target.evaluate().isNotEmpty);
        await tester.ensureVisible(target.first);
        await tester.longPress(target.first);
        await press(find.text(strings.get('delete')));
        if (pause != null) store.pause(pause);
        await press(find.text(strings.get('confirm')));
        if (pause != null) await until(() => store.entered);
      }

      final victim = find.text('Victim');
      await until(() => victim.evaluate().isNotEmpty);
      final draft = DocumentDraft(
        store.root.absolute.path,
        'Victim/note.md',
        [65],
        'draft',
        1,
      );
      await drafts.put(draft);
      await recycle(victim);
      await until(
        () => find
            .text(strings.error(AppErrorCode.unsavedDocuments))
            .evaluate()
            .isNotEmpty,
      );
      expect(
        await Directory(p.join(store.root.path, 'Victim')).exists(),
        isTrue,
      );
      await drafts.discard(draft);
      // Fail the real manifest/rename transaction, then retry from the same row.
      store.failRename = true;
      await recycle(victim);
      await until(
        () => find
            .text(strings.error(AppErrorCode.storageFailed))
            .evaluate()
            .isNotEmpty,
      );
      expect(
        await File(p.join(store.root.path, 'Victim', 'note.md')).readAsString(),
        'A',
      );
      final recovered = WorkspaceManager(store);
      await recovered.load();
      expect(recovered.trash, isEmpty);
      await recycle(victim, pause: 'Victim');
      await press(find.text('other.md'));
      final editor = find.byType(LiveDocumentEditor);
      await until(() => editor.evaluate().isNotEmpty);
      final session = tester
          .widget<LiveDocumentEditor>(editor)
          .controller
          .source
          .session;
      expect(session.text, 'B');
      store.resume();
      await until(
        () => !Directory(p.join(store.root.path, 'Victim')).existsSync(),
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<LiveDocumentEditor>(editor).controller.source.session,
        same(session),
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      // A child in the bin prevents deleting its parent. Restore it through the UI.
      await press(find.text(strings.get('me')));
      await press(find.text(strings.get('trash')));
      await press(
        find.byKey(
          ValueKey('trash-actions:${p.join(store.root.path, 'Victim')}'),
        ),
      );
      await press(find.text(strings.get('restoreDirectory')));
      await until(
        () => Directory(p.join(store.root.path, 'Victim')).existsSync(),
      );
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await press(find.text('MD'));
      final local = find.byKey(const ValueKey('workspace-root:local'));
      await recycle(local, pause: '');
      await press(find.byKey(ValueKey('workspace-root:$otherId')));
      await press(find.text('replacement.md'));
      await until(() => editor.evaluate().isNotEmpty);
      final replacement = tester
          .widget<LiveDocumentEditor>(editor)
          .controller
          .source
          .session;
      expect(replacement.text, 'C');
      store.resume();
      await until(() => !store.root.existsSync());
      await tester.pumpAndSettle();
      expect(
        tester.widget<LiveDocumentEditor>(editor).controller.source.session,
        same(replacement),
      );
      await recovered.load();
      expect(recovered.activeId, otherId);

      // Restore and delete the inactive root directly from the other project.
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await press(find.text(strings.get('me')));
      await press(find.text(strings.get('trash')));
      await press(
        find.byKey(ValueKey('trash-actions:${store.root.absolute.path}')),
      );
      await press(find.text(strings.get('restoreDirectory')));
      await until(store.root.existsSync);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      await press(find.text('MD'));
      await recycle(local);
      await until(() => !store.root.existsSync());
      await recovered.load();
      expect(recovered.activeId, otherId);
      await recycle(find.byKey(ValueKey('workspace-root:$otherId')));
      await until(() => !external.store.root.existsSync());
      await recovered.load();
      expect(recovered.activeId, startsWith('repo-inbox-'));
      expect(find.text('replacement.md'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
}

class _PausedDirectoryStore extends DocumentStore {
  _PausedDirectoryStore(DocumentStore original)
    : super(original.root, original.queue);
  String? _target;
  Completer<void>? _gate;
  bool entered = false;
  bool failRename = false;

  void pause(String target) {
    entered = false;
    _target = target;
    _gate = Completer<void>();
  }

  void resume() => _gate!.complete();

  @override
  Future<Directory> resolveDirectory(String relative) async {
    if (relative == _target) {
      _target = null;
      entered = true;
      await _gate!.future;
    }
    final directory = await super.resolveDirectory(relative);
    return failRename && relative == 'Victim'
        ? _FailedRename(directory, () => failRename = false)
        : directory;
  }
}

class _FailedRename extends Fake implements Directory {
  _FailedRename(this.target, this.onRename);
  final Directory target;
  final VoidCallback onRename;

  @override
  Directory get absolute => target.absolute;

  @override
  Future<bool> exists() => target.exists();

  @override
  Future<Directory> rename(String newPath) async {
    onRename();
    throw const FileSystemException('simulated rename failure');
  }
}
