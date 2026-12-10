import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/document_drafts.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/ui/draft_list.dart';

import 'support/isolated_workspace.dart';

void main() {
  WidgetController.hitTestWarningShouldBeFatal = true;
  final hub = find.byKey(const ValueKey('draft-hub'));

  testWidgets(
    'one live draft has one row, returns to its editor and clears on save',
    (tester) async {
      final app = await _Hub.create(tester);
      await app.launch();
      expect(hub, findsNothing);
      await app.tap(find.text('note.md'));
      await app.waitFor(app.editor);
      final controller = app.current.controller;
      await tester.runAsync(() async {
        controller.source.text = 'unsaved text';
      });
      await app.back();
      await app.waitFor(find.text('1 unsaved draft'));
      final draft = (await app.list(app.local)).single;
      expect(draft.text, 'unsaved text');
      expect(app.row(draft), findsNothing);
      await app.showList();
      await app.waitFor(app.row(draft));
      expect(app.row(draft), findsOneWidget);
      expect(find.text('note.md'), findsOneWidget);
      expect(app.status(draft, 'Edited '), findsOneWidget);
      await app.waitFor(app.status(draft, 'Available · Unchanged'));
      await app.back();
      expect(app.row(draft), findsNothing);
      expect(hub, findsOneWidget);
      expect(await tester.runAsync(app.note.readAsString), 'base');
      await app.showList();
      await app.tap(app.row(draft));
      await app.waitFor(app.editor);
      expect(app.current.controller, same(controller));
      expect(app.current.controller.source.text, 'unsaved text');
      await app.save();
      expect(controller.source.session.dirty, isFalse);
      await app.back();
      await app.waitFor(find.text('note.md'));
      expect(hub, findsNothing);
      expect(await app.list(app.local), isEmpty);
      expect(await tester.runAsync(app.note.readAsString), 'unsaved text');
      await app.close();
    },
  );

  testWidgets(
    'two namesakes retain separate drafts across workspace switches',
    (tester) async {
      final app = await _Hub.create(tester);
      final first = await app.seed(app.local, 'local edit');
      final second = await app.seed(app.other, 'other edit');
      await app.launch();
      await app.waitFor(find.text('2 unsaved drafts'));
      await app.tap(find.byKey(ValueKey('workspace-root:${app.otherId}')));
      await app.waitFor(find.text('other.md'));
      await app.showList();
      await app.waitFor(app.row(first));
      await app.waitFor(app.row(second));
      expect(find.text('note.md'), findsNWidgets(2));
      expect(app.status(first, app.local.root.path), findsOneWidget);
      expect(app.status(second, app.other.root.path), findsOneWidget);
      await app.tap(app.row(first));
      await app.waitFor(app.editor);
      expect(app.current.controller.source.text, 'local edit');
      await app.save();
      await app.back();
      await app.waitFor(find.text('1 unsaved draft'));
      await app.showList();
      await app.waitFor(app.row(second));
      expect(app.row(first), findsNothing);
      await app.tap(app.row(second));
      await app.waitFor(app.editor);
      expect(app.current.controller.source.text, 'other edit');
      expect(await tester.runAsync(app.note.readAsString), 'local edit');
      expect(await tester.runAsync(app.otherNote.readAsString), 'other base');
      expect(await app.list(app.local), isEmpty);
      expect((await app.list(app.other)).single.text, 'other edit');
      await app.close();
    },
  );

  testWidgets('a missing original can be inspected and canceled without loss', (
    tester,
  ) async {
    final app = await _Hub.create(tester);
    final draft = await app.seed(app.local, 'only backup');
    await tester.runAsync(app.note.delete);
    await app.launch();
    expect(find.text('note.md'), findsNothing);
    await app.showList();
    await app.waitFor(app.status(draft, 'File missing'));
    await app.tap(app.row(draft));
    await app.waitFor(find.text('only backup'));
    expect(find.text('The file no longer exists on disk.'), findsOneWidget);
    await app.tap(find.text('Cancel'));
    await app.waitFor(hub);
    expect((await app.list(app.local)).single.text, 'only backup');
    expect(await tester.runAsync(app.note.exists), isFalse);
    await app.close();
  });

  testWidgets('unreadable original opens a safe preview with a copy action', (
    tester,
  ) async {
    final app = await _Hub.create(tester);
    final draft = await app.seed(app.local, 'recover this text');
    const invalid = [0xff, 0xfe, 0xff];
    await tester.runAsync(() => app.note.writeAsBytes(invalid));
    await app.launch();
    await app.showList();
    await app.waitFor(app.status(draft, 'File unavailable'));
    await app.tap(app.row(draft));
    await app.waitFor(find.text('recover this text'));
    expect(find.text('Save a new copy'), findsOneWidget);
    expect(app.editor, findsNothing);
    await app.tap(find.text('Save a new copy'));
    await app.tap(find.text('Confirm'));
    final copy = File(p.join(app.local.root.path, 'note (1).md'));
    expect(await tester.runAsync(copy.readAsString), 'recover this text');
    expect(await tester.runAsync(app.note.readAsBytes), invalid);
    expect((await app.list(app.local)).single.text, 'recover this text');
    await app.close();
  });

  testWidgets('an externally changed draft still compares both versions', (
    tester,
  ) async {
    final app = await _Hub.create(tester);
    final draft = await app.seed(app.local, 'mine');
    await tester.runAsync(() => app.note.writeAsString('external edit'));
    await app.launch();
    await app.showList();
    await app.waitFor(app.status(draft, 'Available · Changed externally'));
    await app.tap(app.row(draft));
    await app.waitFor(find.text('mine'));
    expect(find.text('external edit'), findsWidgets);
    await app.tap(find.text('Cancel'));
    await app.waitFor(hub);
    expect(await tester.runAsync(app.note.readAsString), 'external edit');
    expect((await app.list(app.local)).single.text, 'mine');
    await app.close();
  });

  testWidgets('Chinese dark narrow list handles a long missing document path', (
    tester,
  ) async {
    final app = await _Hub.create(tester, chinese: true);
    const name = '这是一个很长很长的文档名称用于验证草稿列表在窄屏下仍然能够阅读和点击.md';
    final draft = DocumentDraft(
      app.local.root.path,
      '很长的目录名称/子目录有很多层/用于检查文件所在位置的显示/$name',
      utf8.encode('原文'),
      '恢复内容',
      1,
    );
    await tester.runAsync(() => app.journal.put(draft));
    await app.launch();
    await app.waitFor(find.text('1 篇未保存的草稿'));
    await app.showList();
    await app.waitFor(app.status(draft, '文件已删除'));
    expect(app.status(draft, '编辑时间未知'), findsOneWidget);
    expect(
      Theme.of(tester.element(app.row(draft))).brightness,
      Brightness.dark,
    );
    expect(find.text(name), findsOneWidget);
    expect(app.row(draft).hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await app.back();
    expect(hub, findsOneWidget);
    expect(app.row(draft), findsNothing);
    await app.close();
  });
}

class _Hub {
  _Hub(
    this.tester,
    this.local,
    this.other,
    this.otherId,
    this.journal,
    this.chinese,
  );
  final WidgetTester tester;
  final DocumentStore local;
  final DocumentStore other;
  final String otherId;
  final DraftStore journal;
  final bool chinese;

  File get note => File(p.join(local.root.path, 'note.md'));
  File get otherNote => File(p.join(other.root.path, 'note.md'));
  Finder get editor => find.byType(LiveDocumentEditor);
  LiveDocumentEditor get current => tester.widget<LiveDocumentEditor>(editor);
  Finder row(DocumentDraft draft) =>
      find.byKey(ValueKey('draft-row:${draft.key}'));
  Finder status(DocumentDraft draft, String text) =>
      find.descendant(of: row(draft), matching: find.textContaining(text));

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
        chinese,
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

  Future<List<DocumentDraft>> list(DocumentStore store) async =>
      (await tester.runAsync(() => journal.list(store)))!;

  Future<void> launch() async {
    await tester.runAsync(() => tester.pumpWidget(StarMdApp(store: local)));
    await waitFor(find.byKey(const ValueKey('workspace-root:local')));
  }

  Future<void> showList() async {
    await tap(find.byKey(const ValueKey('draft-hub')));
    await waitFor(find.text(chinese ? '草稿' : 'Drafts'));
    expect(find.byType(DraftListPage), findsOneWidget);
  }

  Future<void> save() async {
    // The editor can be visible while the returning route still owns input
    // or the workspace action is finishing. A disabled label also hit-tests.
    final button = find.widgetWithText(FilledButton, 'Save').hitTestable();
    await until(
      () =>
          find.byType(DraftListPage, skipOffstage: false).evaluate().isEmpty &&
          button.evaluate().length == 1 &&
          tester.widget<FilledButton>(button).onPressed != null,
    );
    await tap(button);
    await until(() {
      expect(find.text('Retry save'), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      return !current.controller.source.session.dirty &&
          find.byType(LinearProgressIndicator).evaluate().isEmpty;
    });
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
          find.byType(AlertDialog).evaluate().isNotEmpty ||
          find.text(chinese ? '草稿' : 'Drafts').evaluate().isNotEmpty,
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
    fail('Draft navigation did not reach the expected state');
  }

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  }
}
