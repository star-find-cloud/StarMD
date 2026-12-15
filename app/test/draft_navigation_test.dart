import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/editor/source_text_controller.dart';

import 'support/legacy_journal.dart';

import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';
import 'package:starmd/ui/document_review_dialog.dart';

import 'support/isolated_workspace.dart';
import 'support/private_backups.dart';

void main() {
  WidgetController.hitTestWarningShouldBeFatal = true;

  testWidgets(
    'switching workspaces retains edits privately and reopens the disk version',
    (tester) async {
      final flow = await _Flow.create(tester);
      await flow.start();
      await flow.tap(find.text('a.md').first);
      await flow.edit();
      await flow.back();
      await flow.tap(find.text('b.md').first);
      expect(flow.source.text, 'other file');
      await flow.back();
      await flow.tap(find.text('a.md').first);
      expect(flow.source.text, 'local edit 中文');
      expect(flow.source.session.dirty, isTrue);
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
      expect(find.text('Unsaved changes restored'), findsNothing);
      expect(flow.source.text, 'base');
      expect(flow.source.session.dirty, isFalse);
      expect(await tester.runAsync(flow.a.readAsString), 'base');
      expect(
        await flow.copies(),
        contains((path: 'a.md', kind: 'recovery', text: 'local edit 中文')),
      );
      await flow.close();
    },
  );

  testWidgets('private backup allows Explorer startup into another directory', (
    tester,
  ) async {
    final flow = await _Flow.create(tester);
    await flow.seed();
    await flow.start(initial: flow.other.path);
    expect(flow.source.text, 'other workspace');
    expect(flow.source.session.dirty, isFalse);
    expect(
      await flow.copies(),
      contains((path: 'a.md', kind: 'recovery', text: 'local edit 中文')),
    );
    await flow.close();
  }, skip: !Platform.isWindows);

  testWidgets('picker opens a namesake without taking unsaved edits', (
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
    expect(
      await flow.copies(),
      contains((path: 'a.md', kind: 'recovery', text: 'local edit 中文')),
    );
    expect(await tester.runAsync(flow.a.readAsString), 'base');
    await flow.close();
  }, skip: !Platform.isWindows);

  testWidgets('opening unchanged text leaves both migrated backups available', (
    tester,
  ) async {
    final flow = await _Flow.create(tester);
    await flow.seed();
    await tester.runAsync(() async {
      await flow.a.writeAsString('local edit 中文');
      final b = await flow.fixture.store.open('b.md');
      b.edit('keep B');
      await flow.journal.put(DocumentDraft.capture(flow.fixture.store, b));
      b.dispose();
    });
    await flow.start();
    await flow.tap(find.text('a.md').last);
    expect(flow.source.text, 'local edit 中文');
    expect(flow.source.session.dirty, isFalse);
    expect(
      (await flow.copies()).map((entry) => entry.text),
      unorderedEquals(['local edit 中文', 'keep B']),
    );
    await flow.close();
  });

  testWidgets(
    'opening externally changed text never installs a migrated backup',
    (tester) async {
      final flow = await _Flow.create(tester);
      await flow.seed();
      await tester.runAsync(() => flow.a.writeAsString('new disk'));
      await flow.start();
      await flow.tap(find.text('a.md').last);
      expect(flow.source.text, 'new disk');
      expect(flow.source.session.dirty, isFalse);
      expect(find.byType(DocumentReviewDialog), findsNothing);
      await flow.back();
      await flow.tap(find.text('b.md').first);
      expect(flow.source.text, 'other file');
      expect(
        await flow.copies(),
        contains((path: 'a.md', kind: 'recovery', text: 'local edit 中文')),
      );
      expect(await tester.runAsync(flow.a.readAsString), 'new disk');
      await flow.close();
    },
  );

  testWidgets('failed backup cancels workspace switch without losing input', (
    tester,
  ) async {
    final flow = await _Flow.create(tester);
    await flow.start();
    await flow.tap(find.text('a.md').first);
    await tester.runAsync(() => flow.index.writeAsString('{broken'));
    await flow.edit();
    await flow.back();
    await flow.tap(flow.external);
    expect(find.text('b.md'), findsWidgets);
    await flow.tap(find.text('a.md').first);
    expect(flow.source.text, 'local edit 中文');
    expect(await tester.runAsync(flow.index.readAsString), '{broken');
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
      expect(await flow.copies(), isEmpty);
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
      session.edit('local edit 中文');
      await journal.put(DocumentDraft.capture(fixture.store, session));
      session.dispose();
    });
  }

  File get index =>
      File(p.join(journal.file.parent.path, 'backups', 'index.json'));
  Future<List<({String path, String text, String kind})>> copies() async =>
      (await tester.runAsync(() => privateBackups(journal.file.parent)))!;

  Future<void> start({String? initial}) => io(
    () => tester.pumpWidget(
      StarMdApp(store: fixture.store, initialDocumentPath: initial),
    ),
  );
  Future<void> tap(Finder item) => io(() => tester.tap(item));
  Future<void> back() => tap(find.byTooltip('Back'));
  Future<void> edit() => io(() async {
    source.text = 'local edit 中文';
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
