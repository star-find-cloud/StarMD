import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';
import 'package:starmd/models/preferences_store.dart';

import 'support/isolated_workspace.dart';

const _notePath = 'z-readable.md';
const _previewPath = 'a-preview-unavailable.md';
const _folderPath = 'denied';
const _source = '# Readable\r\n\r\nContent with trailing spaces  ';
const _notice = 'Some folders or document previews could not be read.';

void main() {
  test(
    'only an incomplete descendant may be skipped in a partial scan',
    () async {
      final store = await _createStore();
      store.denyFolder = true;
      final storageFailure = throwsA(
        isA<AppError>().having(
          (error) => error.code,
          'code',
          AppErrorCode.storageFailed,
        ),
      );

      await expectLater(store.scan(), storageFailure);
      await expectLater(store.list(), storageFailure);
      final partial = await store.scan(allowPartial: true);
      expect(partial.incomplete, isTrue);
      expect(partial.files, [_previewPath, _notePath]);
      expect(partial.emptyDirectories, isEmpty);

      store.denyFolder = false;
      final complete = await store.scan(allowPartial: true);
      expect(complete.incomplete, isFalse);
      expect(complete.files, [
        _previewPath,
        '$_folderPath/nested.md',
        _notePath,
      ]);
      expect(complete.directories, [_folderPath]);

      store.denyRoot = true;
      await expectLater(store.scan(), storageFailure);
      await expectLater(store.scan(allowPartial: true), storageFailure);
    },
  );

  for (final dark in [false, true]) {
    testWidgets('readable documents open with a partial listing, dark=$dark', (
      tester,
    ) async {
      tester.platformDispatcher.localesTestValue = [const Locale('en')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      await tester.binding.setSurfaceSize(const Size(1100, 950));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final store = (await tester.runAsync(() async {
        final store = await _createStore();
        final preferences = PreferencesStore(
          File(
            p.join(WorkspaceManager(store).managed.path, 'preferences.json'),
          ),
        );
        await preferences.load();
        await preferences.save(Preferences(language: 'en', dark: dark));
        store.denyFolder = true;
        store.denyPreview = true;
        return store;
      }))!;

      await tester.runAsync(() => tester.pumpWidget(StarMdApp(store: store)));
      final notice = find.text(_notice);
      final note = find.text(_notePath).hitTestable();
      final refresh = find.widgetWithText(TextButton, 'Refresh').hitTestable();
      await _waitFor(
        tester,
        () => notice.evaluate().isNotEmpty && note.evaluate().isNotEmpty,
      );
      await tester.pumpAndSettle();
      expect(
        Theme.of(tester.element(notice)).brightness,
        dark ? Brightness.dark : Brightness.light,
      );
      expect(find.text(_previewPath), findsOneWidget);
      expect(find.text(_folderPath), findsNothing);
      expect(find.text('Preview body'), findsNothing);

      await tester.runAsync(() => tester.tap(note));
      final editor = find.byType(LiveDocumentEditor);
      await _waitFor(tester, () => editor.evaluate().isNotEmpty);
      final session = tester
          .widget<LiveDocumentEditor>(editor)
          .controller
          .source
          .session;
      expect(session.text, _source);
      expect(session.dirty, isFalse);

      await tester.pump(const Duration(milliseconds: 400));
      await tester.runAsync(tester.binding.handlePopRoute);
      await _waitFor(
        tester,
        () =>
            refresh.evaluate().isNotEmpty &&
            tester.widget<TextButton>(refresh).onPressed != null,
      );
      store.denyFolder = false;
      await tester.runAsync(() => tester.tap(refresh));
      await _waitFor(
        tester,
        () =>
            find.text(_folderPath).evaluate().isNotEmpty &&
            notice.evaluate().isNotEmpty,
      );
      expect(notice, findsOneWidget);
      expect(find.text('Preview body'), findsNothing);

      await _waitFor(
        tester,
        () => tester.widget<TextButton>(refresh).onPressed != null,
      );
      store.denyPreview = false;
      await tester.runAsync(() => tester.tap(refresh));
      await _waitFor(
        tester,
        () =>
            notice.evaluate().isEmpty &&
            find.text('Preview body').evaluate().isNotEmpty,
      );
      expect(find.text('Preview body'), findsOneWidget);
      expect(refresh, findsNothing);
      expect(
        await tester.runAsync(
          () => File(p.join(store.root.path, _notePath)).readAsBytes(),
        ),
        utf8.encode('\uFEFF$_source'),
      );
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    });
  }
}

Future<_RestrictedStore> _createStore() async {
  final fixture = await IsolatedWorkspace.create();
  addTearDown(fixture.dispose);
  final root = fixture.store.root;
  final folder = await Directory(p.join(root.path, _folderPath)).create();
  await File(p.join(folder.path, 'nested.md')).writeAsString('Nested body');
  await File(p.join(root.path, _notePath)).writeAsString('\uFEFF$_source');
  await File(p.join(root.path, _previewPath)).writeAsString('Preview body');
  return _RestrictedStore(root, fixture.store.queue);
}

Future<void> _waitFor(WidgetTester tester, bool Function() ready) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 35)),
    );
    await tester.pump(const Duration(milliseconds: 50));
    if (ready()) return;
  }
  fail('The workspace did not reach the expected state');
}

class _RestrictedStore extends DocumentStore {
  _RestrictedStore(super.root, super.queue);

  bool denyRoot = false;
  bool denyFolder = false;
  bool denyPreview = false;

  @override
  Stream<FileSystemEntity> listEntries(Directory directory) {
    if ((denyRoot && p.equals(directory.path, root.path)) ||
        (denyFolder &&
            p.equals(directory.path, p.join(root.path, _folderPath)))) {
      return Stream.error(FileSystemException('Access denied', directory.path));
    }
    return super.listEntries(directory);
  }

  @override
  Future<String> preview(String path) async {
    if (denyPreview && path == _previewPath) {
      throw FileSystemException('Access denied', path);
    }
    return super.preview(path);
  }
}
