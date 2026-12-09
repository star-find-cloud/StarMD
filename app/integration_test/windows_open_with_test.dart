import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart' as app;

import '../test/support/isolated_workspace.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('Windows opens the requested original on startup', (
    tester,
  ) async {
    final fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(app.filesChannel, (call) async {
      expect(call.method, 'root');
      return fixture.store.root.path;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(app.filesChannel, null),
    );
    final index = LinkedDocumentIndex(
      WorkspaceManager(fixture.store).managed,
      fixture.store.queue,
    );
    const name = '测试 note.md';
    final folder = await Directory(p.join(fixture.container.path, '外部目录'))
        .create();
    final external = File(p.join(folder.path, name));
    await File(p.join(folder.path, 'sibling.md')).writeAsString('# Sibling');
    final nested = await Directory(p.join(folder.path, 'nested')).create();
    await File(p.join(nested.path, 'child.md')).writeAsString('# Child');
    await File(p.join(folder.path, 'image.txt')).writeAsString('text');
    final internal = File(p.join(fixture.store.root.path, name));
    await external.writeAsString('# External');
    await internal.writeAsString('# Internal');
    for (final file in [external, external, internal]) {
      await app.main([file.path]);
      await tester.pumpAndSettle();
      final editor = tester.widget<LiveDocumentEditor>(
        find.byType(LiveDocumentEditor),
      );
      expect(editor.controller.source.session.text, await file.readAsString());
      expect(await index.list('local'), isEmpty);
      final manager = WorkspaceManager(fixture.store);
      final active = await manager.load();
      expect(p.equals(active.root.path, file.parent.path), isTrue);
      expect(manager.entries.length, 2);
      if (file == external) {
        expect(
          await active.list(),
          unorderedEquals([name, 'sibling.md', 'nested/child.md']),
        );
      }
      expect(await fixture.store.list(), [name]);
      await tester.pumpWidget(const SizedBox());
    }
    var pickerCalls = 0;
    messenger.setMockMethodCallHandler(app.filesChannel, (call) async {
      pickerCalls++;
      if (call.method != 'pick') throw StateError(call.method);
      return {'name': name, 'path': p.normalize(external.path)};
    });
    tester.platformDispatcher.localesTestValue = const [Locale('en')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await tester.pumpWidget(app.StarMdApp(store: fixture.store));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Import document'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Local import'));
    final timeout = DateTime.now().add(const Duration(seconds: 10));
    while (find.byType(LiveDocumentEditor).evaluate().isEmpty &&
        DateTime.now().isBefore(timeout)) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
    expect(pickerCalls, 1);
    expect(
      tester
          .widget<LiveDocumentEditor>(find.byType(LiveDocumentEditor))
          .controller
          .source
          .session
          .text,
      '# External',
    );
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('sibling.md'), findsWidgets);
    expect(find.text('Linked documents'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
