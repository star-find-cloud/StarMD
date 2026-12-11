import 'dart:async';
import 'dart:io';

// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/main.dart';

import 'support/isolated_workspace.dart';

void main() {
  testWidgets(
    'wide listings preview visible cards while discovery is pending',
    (tester) async {
      tester.platformDispatcher.localesTestValue = [const Locale('en')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      await tester.binding.setSurfaceSize(const Size(1100, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = (await tester.runAsync(() async {
        final fixture = await IsolatedWorkspace.create();
        addTearDown(fixture.dispose);
        final root = fixture.store.root;
        final nested = await Directory(p.join(root.path, 'ancestor', 'deep'))
            .create(recursive: true);
        await File(p.join(nested.path, 'needle.md')).writeAsString('Needle');
        for (var i = 0; i < 150; i++) {
          final name = i.toString().padLeft(3, '0');
          await File(p.join(root.path, '$name.md')).writeAsString(name);
        }
        final store = _CountingStore(root, fixture.store.queue);
        addTearDown(() {
          if (!store.releaseDiscovery.isCompleted) {
            store.releaseDiscovery.complete();
          }
          if (!store.releasePreview.isCompleted) {
            store.releasePreview.complete();
          }
        });
        return store;
      }))!;

      await tester.runAsync(() => tester.pumpWidget(StarMdApp(store: store)));
      await _waitFor(
        tester,
        () =>
            find.text('000.md').hitTestable().evaluate().isNotEmpty &&
            store.previewPaths.contains('000.md'),
      );
      expect(find.text('Finding Markdown documents…'), findsOneWidget);
      expect(
        find.text('Import or create a Markdown document to begin.'),
        findsNothing,
      );
      expect(
        find.text('Some folders or document previews could not be read.'),
        findsNothing,
      );
      expect(find.text('ancestor'), findsNothing);
      expect(find.text('149.md'), findsNothing);
      expect(store.previewPaths.length, lessThan(30));
      expect(store.previewPaths, isNot(contains('149.md')));

      await tester.runAsync(
        () => tester.tap(find.text('000.md').hitTestable()),
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byType(LiveDocumentEditor), findsNothing);
      await tester.runAsync(() async => store.releasePreview.complete());
      await _waitFor(
        tester,
        () => find.byType(LiveDocumentEditor).evaluate().isNotEmpty,
      );
      await tester.pump(const Duration(milliseconds: 400));
      await tester.runAsync(tester.binding.handlePopRoute);
      await _waitFor(
        tester,
        () => find.text('000.md').hitTestable().evaluate().isNotEmpty,
      );

      await tester.runAsync(() async => store.releaseDiscovery.complete());
      await _waitFor(tester, () => find.text('ancestor').evaluate().isNotEmpty);
      expect(find.text('needle.md'), findsNothing);
      await tester.tap(find.byTooltip('Search filenames'));
      await tester.pump();
      await tester.enterText(find.byType(TextField), 'deep/needle');
      await _waitFor(
        tester,
        () => find.text('needle.md').evaluate().isNotEmpty,
      );
      expect(find.text('ancestor'), findsOneWidget);
      expect(find.text('deep'), findsOneWidget);
      expect(find.text('000.md'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    },
  );
}

Future<void> _waitFor(WidgetTester tester, bool Function() ready) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump(const Duration(milliseconds: 40));
    if (ready()) return;
  }
  fail('The workspace did not reach the expected state');
}

class _CountingStore extends DocumentStore {
  _CountingStore(super.root, super.queue);

  final releaseDiscovery = Completer<void>();
  final releasePreview = Completer<void>();
  final previewPaths = <String>{};

  @override
  Stream<FileSystemEntity> listEntries(Directory directory) async* {
    if (!p.equals(directory.path, root.path)) await releaseDiscovery.future;
    yield* super.listEntries(directory);
  }

  @override
  Future<String> preview(String path) async {
    previewPaths.add(path);
    if (path == '000.md') await releasePreview.future;
    return path;
  }
}
