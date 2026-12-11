import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/main.dart';

import '../test/support/isolated_workspace.dart';

/// A barrier isolates work required for first paint from optional discovery.
class _MeteredStore extends DocumentStore {
  _MeteredStore(super.root, super.queue);

  final resume = Completer<void>();
  int rootReads = 0, childReads = 0, previews = 0;

  @override
  Stream<FileSystemEntity> listEntries(Directory directory) async* {
    if (p.equals(directory.path, root.path)) {
      rootReads++;
    } else {
      await resume.future;
      childReads++;
    }
    yield* super.listEntries(directory);
  }

  @override
  Future<String> preview(String path) {
    previews++;
    return super.preview(path);
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  for (final count in [10000, 100000]) {
    testWidgets('root interaction while discovering $count files', (
      tester,
    ) async {
      final fixture = await IsolatedWorkspace.create();
      final store = _MeteredStore(fixture.store.root, fixture.store.queue);
      try {
        File(p.join(store.root.path, 'root-note.md'))
            .writeAsStringSync('Ready');
        // Identical root width; one wide directory, the rest one level deeper.
        final tree = Directory(p.join(store.root.path, 'tree'))..createSync();
        for (var i = 0; i < count; i++) {
          final group = i ~/ 1000;
          final dir = Directory(p.join(tree.path, 'group-$group'));
          if (i % 1000 == 0) dir.createSync();
          File(p.join(dir.path, 'note-$i.md')).createSync();
        }
        final started = Stopwatch()..start();
        await tester.pumpWidget(StarMdApp(store: store));
        Future<void> until(bool Function() check) async {
          final deadline = Stopwatch()..start();
          while (!check()) {
            if (deadline.elapsed.inSeconds > 120) fail('UI wait timed out');
            await tester.pump(const Duration(milliseconds: 16));
          }
        }

        final note = find.text('root-note.md').hitTestable();
        await until(() => note.evaluate().isNotEmpty);
        final rootMs = started.elapsedMilliseconds;
        expect(store.rootReads, 1);
        expect(store.childReads, 0);
        final cardReads = store.previews;
        await tester.tap(note);
        await until(
          () => find.byType(LiveDocumentEditor).evaluate().isNotEmpty,
        );
        final openMs = started.elapsedMilliseconds - rootMs;
        expect(store.childReads, 0);
        store.resume.complete();
        await tester.binding.handlePopRoute();
        final folder = find.text('tree').hitTestable();
        await until(() => folder.evaluate().isNotEmpty);
        await tester.tap(folder);
        final group = find.text('group-0').hitTestable();
        await until(() => group.evaluate().isNotEmpty);
        final expand = Stopwatch()..start();
        await tester.tap(group);
        await until(
          () => find.text('note-0.md').hitTestable().evaluate().isNotEmpty,
        );
        expect(store.previews, lessThan(100));
        // ignore: avoid_print
        print(
          'BROWSER_SCALE files=$count rootMs=$rootMs rootEnums=1 childEnumsAtRoot=0 cardPreviewsAtRoot=$cardReads openDuringDiscoveryMs=$openMs wideEntries=1000 expandMs=${expand.elapsedMilliseconds} previews=${store.previews}',
        );
      } finally {
        if (!store.resume.isCompleted) store.resume.complete();
        await tester.pumpWidget(const SizedBox.shrink());
        await fixture.dispose();
      }
    }, timeout: const Timeout(Duration(minutes: 20)));
  }
}
