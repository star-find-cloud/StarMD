import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';

import '../test/support/isolated_workspace.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('startup removes only missing sources across workspace indexes', (
    tester,
  ) async {
    final fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    final index = LinkedDocumentIndex(
      WorkspaceManager(fixture.store).managed,
      fixture.store.queue,
    );
    LinkedDocument inFolder(String folder) => LinkedDocument.fromMap({
      'name': 'W36.md',
      'path': p.join(fixture.container.path, folder, 'W36.md'),
    });
    final missing = inFolder('missing-parent');
    final valid = inFolder('available');
    final file = File(valid.source);
    await file.parent.create();
    await file.writeAsString('Keep these bytes');
    final removed = LinkedDocument.fromMap({
      'name': 'deleted.md',
      'path': p.join(file.parent.path, 'deleted.md'),
    });
    for (final workspace in ['local', 'repo-other']) {
      for (final entry in [missing, valid, removed]) {
        await index.remember(workspace, entry);
      }
    }
    await tester.pumpWidget(StarMdApp(store: fixture.store));
    await tester.pumpAndSettle();
    expect(find.text(valid.source), findsNothing);
    expect(find.text('available'), findsWidgets);
    expect(find.text(missing.source), findsNothing);
    expect(find.text(removed.source), findsNothing);
    expect(await index.list('local'), isEmpty);
    final catalog = WorkspaceManager(fixture.store);
    await catalog.load();
    expect(catalog.activeId, 'local');
    expect(catalog.entryForRoot(file.parent.path), isNotNull);
    expect(await file.readAsString(), 'Keep these bytes');
    await tester.pumpWidget(const SizedBox());
    await file.delete();
    await tester.pumpWidget(StarMdApp(store: fixture.store));
    await tester.pumpAndSettle();
    expect((await index.list('local')), isEmpty);
    expect((await index.list('repo-other')), isEmpty);
    expect(find.text(valid.source), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
