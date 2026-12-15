import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/l10n/strings.dart';
import 'package:starmd/main.dart';
import 'package:starmd/models/preferences_store.dart';

import 'file_management_ui_test.dart' show captureDirectoryEvidence;
import 'support/isolated_workspace.dart';

const _path = 'note.md';
const _other = '旧册/note.md';
const _original = '# 清晨的渡口\r\n旧船票  \r\n';
const _edited = '# 夜晚的渡口\r\n新船票\r\n';
const _legacy = '旧册里未保存的航线 🛶\r\n';
const _baseline = '旧册原文\r\n';
final _hub = _key('backup-hub');
final _previous = _key('backup-$_path-previous');
final _migrated = _key('backup-$_other-recovery');
final _restore = _key('backup-restore');
final _confirm = _key('backup-confirm');
final _editor = find.byType(LiveDocumentEditor);

Finder _key(String name) => find.byKey(ValueKey(name));
List<int> _bytes(String text) => [239, 187, 191, ...utf8.encode(text)];

void main() => backupRecoveryFlowTests();

void backupRecoveryFlowTests({String? phase}) {
  for (final dark in [false, true]) {
    final variant = dark ? 'dark-narrow' : 'light-desktop';
    testWidgets('private backup recovery after restart ($variant)', (
      tester,
    ) async {
      final app = _App(tester, variant);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = Size(dark ? 360 : 1040, 800);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      expect(phase, anyOf(isNull, 'write', 'read'));
      final marker = phase == null
          ? null
          : File(
              p.join(
                Platform.environment['STARMDS_EVIDENCE']!,
                'backup-$variant.json',
              ),
            );
      late IsolatedWorkspace fixture;
      if (phase != 'read') {
        fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
        if (phase == null) addTearDown(fixture.dispose);
        await tester.runAsync(() async {
          final store = fixture.store;
          final manager = WorkspaceManager(store);
          await manager.load();
          final preferences = PreferencesStore(
            File(p.join(manager.managed.path, 'preferences.json')),
          );
          await preferences.load();
          await preferences.save(Preferences(language: 'zh', dark: dark));
          await store.import(_path, _bytes(_original));
          await store.createDirectory('旧册');
          await store.import(_other, _bytes(_baseline));
        });
        await app.launch(fixture.store, dark);
        await app.open(_original);
        final source = tester
            .widget<LiveDocumentEditor>(_editor)
            .controller
            .source;
        await tester.runAsync(() async {
          source.text = _edited.replaceAll('\r\n', '\n');
        });
        await tester.pump();
        expect(app.session.dirty, isTrue);
        expect(find.textContaining('草稿'), findsNothing);
        await app.tap(find.widgetWithText(FilledButton, '保存'));
        await app.until(() => !app.session.dirty, 'manual save');
        expect(
          await tester.runAsync(tester.binding.handleRequestAppExit),
          AppExitResponse.exit,
        );
        await app.close();
        await tester.runAsync(() async {
          final store = fixture.store;
          expect(await _file(store, _path).readAsBytes(), _bytes(_edited));
          expect(await _copies(store), [_bytes(_original)]);
          // Freeze the v1 format independently of the current storage API.
          await File(
            p.join(
              WorkspaceManager(store).managed.path,
              'document-drafts.json',
            ),
          ).writeAsString(
            jsonEncode({
              'version': 1,
              'documents': [
                {
                  'root': store.root.absolute.path,
                  'path': _other,
                  'baseline': base64Encode(_bytes(_baseline)),
                  'text': _legacy,
                  'revision': 1,
                  'editedAt': '2025-04-16T09:20:00Z',
                },
              ],
            }),
            flush: true,
          );
          await marker?.writeAsString(
            jsonEncode({'root': store.root.absolute.path, 'pid': pid}),
            flush: true,
          );
        });
        if (phase == 'write') return;
      }

      final root = phase == 'read'
          ? await tester.runAsync(() async {
              final data = jsonDecode(await marker!.readAsString()) as Map;
              expect(data['pid'], isNot(pid));
              return data['root'] as String;
            })
          : fixture.store.root.path;
      fixture = (await tester.runAsync(() => IsolatedWorkspace.resume(root!)))!;
      if (phase == 'read') addTearDown(fixture.dispose);
      final store = fixture.store;
      final file = _file(store, _path);
      final other = _file(store, _other);
      await app.launch(store, dark);
      await app.capture('hub');
      await app.open(_edited);
      await app.back();
      await app.tap(_hub);
      await app.ready(_previous);
      await app.ready(_migrated);
      expect(find.textContaining(_other), findsWidgets);
      expect(
        find.descendant(of: _migrated, matching: find.textContaining('2025')),
        findsWidgets,
      );
      await app.capture('list');
      await tester.runAsync(() async {
        expect(await file.readAsBytes(), _bytes(_edited));
        expect(await other.readAsBytes(), _bytes(_baseline));
        expect(
          await _copies(store),
          unorderedEquals([_bytes(_original), _bytes(_legacy)]),
        );
      });

      await app.preview(_previous, '旧船票');
      await app.capture('preview');
      await app.tap(_restore);
      await app.ready(_confirm);
      await app.capture('confirm');
      expect(await tester.runAsync(file.readAsBytes), _bytes(_edited));
      await app.tap(_confirm);
      await app.ready(_editor);
      expect(app.session.path, _path);
      expect(app.session.text, _original);
      expect(app.session.dirty, isFalse);
      expect(_key('document-dirty'), findsNothing);
      expect(await tester.runAsync(file.readAsBytes), _bytes(_original));
      expect(await tester.runAsync(other.readAsBytes), _bytes(_baseline));
      await app.capture('restored');

      // A different writer can change the target while confirmation is open.
      await app.back();
      await app.tap(_hub);
      await app.preview(_migrated, '旧册里未保存的航线');
      await app.tap(_restore);
      await app.ready(_confirm);
      final external = utf8.encode('外部编辑器的新航线\n');
      await tester.runAsync(() => other.writeAsBytes(external, flush: true));
      await app.tap(_confirm);
      final message = Strings(true).error(AppErrorCode.fileChangedExternally);
      await app.until(() => find.text(message).evaluate().isNotEmpty, message);
      expect(_confirm, findsNothing);
      expect(await tester.runAsync(other.readAsBytes), external);
      expect(await tester.runAsync(file.readAsBytes), _bytes(_original));
      expect(
        await tester.runAsync(() => _copies(store)),
        contains(equals(_bytes(_legacy))),
      );
      await app.capture('conflict');
      // A deleted original can be recreated, but a concurrent creator wins.
      await tester.runAsync(other.delete);
      await app.tap(_hub);
      await app.preview(_migrated, '旧册里未保存的航线');
      await app.tap(_restore);
      await app.ready(_confirm);
      await app.capture('missing');
      await tester.runAsync(() => other.writeAsBytes(external, flush: true));
      await app.tap(_confirm);
      await app.ready(_hub);
      expect(await tester.runAsync(other.readAsBytes), external);
      await tester.runAsync(other.delete);
      await app.tap(_hub);
      await app.preview(_migrated, '旧册里未保存的航线');
      await app.tap(_restore);
      await app.tap(_confirm);
      await app.ready(_editor);
      expect(app.session.path, _other);
      expect(app.session.dirty, isFalse);
      expect(await tester.runAsync(other.readAsBytes), _bytes(_legacy));
      await app.capture('recreated');
      await app.close();
    });
  }
}

File _file(DocumentStore store, String path) =>
    File(p.join(store.root.path, path));

Future<List<List<int>>> _copies(DocumentStore store) async {
  final directory = Directory(
    p.join(WorkspaceManager(store).managed.path, 'backups'),
  );
  final copies = <List<int>>[];
  await for (final file in directory.list(
    recursive: true,
    followLinks: false,
  )) {
    if (file is File && p.basename(file.path) == 'note.bak.md') {
      copies.add(await file.readAsBytes());
    }
  }
  await for (final file in store.root.list(
    recursive: true,
    followLinks: false,
  )) {
    expect(file.path, isNot(endsWith('.bak.md')));
  }
  return copies;
}

class _App {
  _App(this.tester, this.variant);
  final WidgetTester tester;
  final String variant;
  final boundary = GlobalKey();
  DocumentSession get session =>
      tester.widget<LiveDocumentEditor>(_editor).controller.source.session;

  Future<void> launch(DocumentStore store, bool dark) async {
    await tester.runAsync(
      () => tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: StarMdApp(store: store),
        ),
      ),
    );
    await ready(_key('document:$_path'));
    await ready(_hub);
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.textContaining('备份与恢复'), findsWidgets);
    expect(
      Theme.of(tester.element(_hub)).brightness,
      dark ? Brightness.dark : Brightness.light,
    );
  }

  Future<void> open(String text) async {
    await tap(_key('document:$_path'));
    await ready(_editor);
    expect(session.path, _path);
    expect(session.text, text);
    expect(session.dirty, isFalse);
  }

  Future<void> preview(Finder row, String snippet) async {
    await tap(row);
    await ready(_restore);
    expect(find.textContaining(snippet, findRichText: true), findsWidgets);
  }

  Future<void> capture(String step) async {
    await tester.pump(const Duration(milliseconds: 350));
    await captureDirectoryEvidence(tester, boundary, 'backup-$variant-$step');
  }

  Future<void> back() async {
    await tester.runAsync(tester.binding.handlePopRoute);
    await ready(_hub);
  }

  Future<void> tap(Finder finder) async {
    await ready(finder);
    await tester.runAsync(() => tester.tap(finder));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
  }

  Future<void> ready(Finder finder) => until(
    () =>
        finder.hitTestable().evaluate().isNotEmpty &&
        (find.byType(LinearProgressIndicator).evaluate().isEmpty ||
            find.byType(AlertDialog).evaluate().isNotEmpty),
    finder.toString(),
  );

  Future<void> until(bool Function() ready, String state) async {
    for (var i = 0; i < 120; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 35)),
      );
      await tester.pump(const Duration(milliseconds: 50));
      if (ready()) return;
    }
    fail(
      'Timed out waiting for $state. Visible text: ${tester.widgetList<Text>(find.byType(Text)).map((w) => w.data).toList()}',
    );
  }

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  }
}
