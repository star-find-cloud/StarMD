import 'dart:convert';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/files/document_drafts.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/ui/document_review_dialog.dart';

import 'support/isolated_workspace.dart';

void main() {
  WidgetController.hitTestWarningShouldBeFatal = true;

  testWidgets('dirty A survives B, a same-name workspace and restart', (
    tester,
  ) async {
    final flow = await _Flow.create(tester);
    await flow.start();
    await flow.tap(find.text('a.md').first);
    await flow.edit();
    await flow.back();
    await flow.tap(find.text('b.md').first);
    expect(flow.source.text, 'other file');
    await flow.back();
    await flow.tap(flow.external);
    await flow.tap(find.text('a.md').first);
    expect(flow.source.text, 'other workspace');
    expect(flow.source.session.dirty, isFalse);
    expect(
      await tester.runAsync(tester.binding.handleRequestAppExit),
      AppExitResponse.exit,
    );
    await flow.close();

    await flow.start();
    await flow.tap(find.byKey(const ValueKey('workspace-root:local')));
    await flow.tap(find.text('a.md').last);
    expect(find.byType(DocumentReviewDialog), findsNothing);
    expect(find.text('Unsaved changes restored'), findsOneWidget);
    expect(flow.source.text, 'local draft 中文');
    expect(flow.source.session.dirty, isTrue);
    expect(await tester.runAsync(flow.a.readAsString), 'base');
    expect((await flow.pending()).single.text, 'local draft 中文');
    await flow.close();
  });

  testWidgets('pending draft allows Explorer startup into another directory', (
    tester,
  ) async {
    final flow = await _Flow.create(tester);
    await flow.seed();
    await flow.start(initial: flow.other.path);
    expect(flow.source.text, 'other workspace');
    expect(flow.source.session.dirty, isFalse);
    expect((await flow.pending()).single.text, 'local draft 中文');
    await flow.close();
  }, skip: !Platform.isWindows);

  testWidgets('picker opens a namesake without taking the dirty draft', (
    tester,
  ) async {
    final flow = await _Flow.create(tester);
    await flow.start();
    await flow.tap(find.text('a.md').first);
    await flow.edit();
    await flow.back();
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(filesChannel, (call) async {
      expect(call.method, 'pick');
      return {'name': 'a.md', 'path': p.normalize(flow.other.path)};
    });
    addTearDown(() => messenger.setMockMethodCallHandler(filesChannel, null));
    await flow.tap(find.byTooltip('Import document'));
    await flow.tap(find.text('Local import'));
    expect(flow.source.text, 'other workspace');
    expect(flow.source.session.dirty, isFalse);
    expect((await flow.pending()).single.text, 'local draft 中文');
    expect(await tester.runAsync(flow.a.readAsString), 'base');
    await flow.close();
  }, skip: !Platform.isWindows);

  testWidgets('disk equal to draft removes only the redundant recovery entry', (
    tester,
  ) async {
    final flow = await _Flow.create(tester);
    await flow.seed();
    await tester.runAsync(() async {
      await flow.a.writeAsString('local draft 中文');
      final b = await flow.fixture.store.open('b.md');
      b.edit('keep B');
      await flow.journal.put(DocumentDraft.capture(flow.fixture.store, b));
      b.dispose();
    });
    await flow.start();
    await flow.tap(find.text('a.md').last);
    expect(flow.source.text, 'local draft 中文');
    expect(flow.source.session.dirty, isFalse);
    expect((await flow.pending()).single.text, 'keep B');
    await flow.close();
  });

  testWidgets(
    'changed disk and pending draft can be compared and left untouched',
    (tester) async {
      final flow = await _Flow.create(tester);
      await flow.seed();
      await tester.runAsync(() => flow.a.writeAsString('new disk'));
      await flow.start();
      await flow.tap(find.text('a.md').last);
      expect(find.text('local draft 中文'), findsOneWidget);
      expect(find.text('new disk'), findsWidgets);
      await flow.tap(find.text('Cancel'));
      await flow.tap(find.text('b.md').first);
      expect(flow.source.text, 'other file');
      expect((await flow.pending()).single.text, 'local draft 中文');
      expect(await tester.runAsync(flow.a.readAsString), 'new disk');
      await flow.close();
    },
  );

  testWidgets('discarding a missing file draft requires confirmation', (
    tester,
  ) async {
    final flow = await _Flow.create(tester);
    await flow.seed();
    await tester.runAsync(() async {
      await flow.a.delete();
      final b = await flow.fixture.store.open('b.md');
      b.edit('keep B');
      await flow.journal.put(DocumentDraft.capture(flow.fixture.store, b));
      b.dispose();
    });
    await flow.start();
    await flow.tap(find.byKey(const ValueKey('draft-hub')));
    await flow.waitForChecks();
    await flow.tap(find.text('a.md'));
    expect(find.text('local draft 中文'), findsOneWidget);
    await flow.tap(find.text('Discard draft'));
    await flow.tap(find.text('Cancel'));
    expect(await flow.pending(), hasLength(2));
    await flow.tap(find.byKey(const ValueKey('draft-hub')));
    await flow.waitForChecks();
    await flow.tap(find.text('a.md'));
    await flow.tap(find.text('Discard draft'));
    await flow.tap(find.text('Confirm'));
    expect(find.text('a.md'), findsNothing);
    expect((await flow.pending()).single.text, 'keep B');
    expect(await tester.runAsync(flow.a.exists), isFalse);
    await flow.close();
  });

  testWidgets('dark theme keeps missing nested drafts accessible', (
    tester,
  ) async {
    final flow = await _Flow.create(tester);
    await tester.runAsync(() async {
      await File(p.join(flow.journal.file.parent.path, 'preferences.json'))
          .writeAsString(jsonEncode(Preferences(dark: true).toJson()));
      await flow.journal.put(
        DocumentDraft(
          flow.fixture.store.root.path,
          'lost/note.md',
          utf8.encode('base'),
          'draft only',
          1,
        ),
      );
    });
    await flow.start();
    await flow.tap(find.byKey(const ValueKey('draft-hub')));
    await flow.tap(find.text('note.md'));
    expect(
      Theme.of(tester.element(find.byType(Home))).brightness,
      Brightness.dark,
    );
    expect(find.text('draft only'), findsOneWidget);
    await flow.tap(find.text('Restore draft'));
    expect(flow.source.session.dirty, isTrue);
    expect(flow.source.session.text, 'draft only');
    expect(find.text('Save a new copy').hitTestable(), findsOneWidget);
    expect((await flow.pending()).single.text, 'draft only');
    await flow.close();
  });

  testWidgets('failed backup cancels workspace switch without losing input', (
    tester,
  ) async {
    final flow = await _Flow.create(tester);
    await flow.start();
    await flow.tap(find.text('a.md').first);
    await tester.runAsync(() => flow.journal.file.writeAsString('{broken'));
    await flow.edit();
    await flow.back();
    await flow.tap(flow.external);
    expect(find.text('b.md'), findsWidgets);
    await flow.tap(find.text('a.md').first);
    expect(flow.source.text, 'local draft 中文');
    expect(await tester.runAsync(flow.journal.file.readAsString), '{broken');
    expect(await tester.runAsync(flow.a.readAsString), 'base');
    expect(
      await tester.runAsync(tester.binding.handleRequestAppExit),
      AppExitResponse.cancel,
    );
    await flow.close();
  });

  testWidgets(
    'reading and navigating never create a journal or rewrite Markdown',
    (tester) async {
      final flow = await _Flow.create(tester);
      final before = await tester.runAsync(flow.a.lastModified);
      await flow.start();
      await flow.tap(find.text('a.md').first);
      await flow.back();
      await flow.tap(flow.external);
      await flow.tap(find.text('a.md').first);
      expect(flow.source.text, 'other workspace');
      expect(
        await tester.runAsync(tester.binding.handleRequestAppExit),
        AppExitResponse.exit,
      );
      expect(await tester.runAsync(flow.journal.file.exists), isFalse);
      expect(await tester.runAsync(flow.a.lastModified), before);
      await flow.close();
    },
  );
}

class _Flow {
  _Flow(this.tester, this.fixture, this.external, this.other, this.journal);
  final WidgetTester tester;
  final IsolatedWorkspace fixture;
  final Finder external;
  final File other;
  final DraftStore journal;

  File get a => File('${fixture.store.root.path}/a.md');
  SourceTextController get source => tester
      .widget<LiveDocumentEditor>(find.byType(LiveDocumentEditor))
      .controller
      .source;

  static Future<_Flow> create(WidgetTester tester) async {
    final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
    addTearDown(fixture.dispose);
    tester.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await tester.binding.setSurfaceSize(const Size(1100, 950));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    return (await tester.runAsync(() async {
      final manager = WorkspaceManager(fixture.store);
      final dir = await Directory('${fixture.container.path}/other').create();
      final other = await File('${dir.path}/a.md')
          .writeAsString('other workspace');
      await manager.openDirectory(dir.path, activate: false);
      final id = manager.entryForRoot(dir.path)!.id;
      await File('${fixture.store.root.path}/a.md').writeAsString('base');
      await File('${fixture.store.root.path}/b.md').writeAsString('other file');
      return _Flow(
        tester,
        fixture,
        find.byKey(ValueKey('workspace-root:$id')),
        other,
        DraftStore(File('${manager.managed.path}/document-drafts.json')),
      );
    }))!;
  }

  Future<void> seed() async {
    await tester.runAsync(() async {
      final session = await fixture.store.open('a.md');
      session.edit('local draft 中文');
      await journal.put(DocumentDraft.capture(fixture.store, session));
      session.dispose();
    });
  }

  Future<List<DocumentDraft>> pending() async =>
      (await tester.runAsync(() => journal.list(fixture.store)))!;

  Future<void> start({String? initial}) => io(
    () => tester.pumpWidget(
      StarMdApp(store: fixture.store, initialDocumentPath: initial),
    ),
  );
  Future<void> waitForChecks() async {
    for (var attempt = 0; attempt < 60; attempt++) {
      if (find.text('Checking file…').evaluate().isEmpty) return;
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
    fail('Draft file checks did not settle');
  }

  Future<void> tap(Finder item) => io(() => tester.tap(item));
  Future<void> back() => tap(find.byTooltip('Back'));
  Future<void> edit() => io(() async {
    source.text = 'local draft 中文';
  });

  Future<void> io(Future<void> Function() action) async {
    await tester.runAsync(action);
    for (var attempt = 0; attempt < 100; attempt++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 350));
      if (find.byType(AlertDialog).evaluate().isNotEmpty ||
          find.byType(LinearProgressIndicator).evaluate().isEmpty) {
        return;
      }
    }
    fail('Document action did not settle');
  }

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  }
}
