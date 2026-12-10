import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/document_drafts.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';

import '../test/support/isolated_workspace.dart';

/// Run twice in separate Windows Debug processes: STARMDS_RECOVERY_PHASE=write,
/// then read. Phase one deliberately leaves only its synthetic fixture on disk.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('draft survives a Windows Debug process restart', (tester) async {
    expect(Platform.isWindows, isTrue);
    final evidence = Platform.environment['STARMDS_EVIDENCE']!;
    final phase = Platform.environment['STARMDS_RECOVERY_PHASE'];
    expect(phase, anyOf('write', 'read'));
    final marker = File(p.join(evidence, 'restart-target.txt'));
    late DocumentStore store;
    if (phase == 'write') {
      final fixture = await IsolatedWorkspace.create();
      store = fixture.store;
      // Explicitly exercise an upgraded manual-save workspace.
      await WorkspaceManager(store).load();
      await marker.writeAsString(store.root.path);
      await store.import('restart.md', [
        239,
        187,
        191,
        ...utf8.encode('original\r\n'),
      ]);
    } else {
      final root = p.normalize(await marker.readAsString());
      expect(p.basename(root), 'workspace');
      expect(p.basename(p.dirname(root)), startsWith('starmd-test-'));
      expect(p.isWithin(Directory.systemTemp.absolute.path, root), isTrue);
      store = DocumentStore(Directory(root), WorkspaceQueue());
      addTearDown(() => store.root.parent.delete(recursive: true));
    }
    final journal = DraftStore(
      File('${WorkspaceManager(store).managed.path}/document-drafts.json'),
    );
    Finder label(String en, String zh) =>
        find.byWidgetPredicate((w) => w is Text && [en, zh].contains(w.data));
    Future<void> click(Finder finder) async {
      await tester.tap(finder);
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 350));
      await tester.pump(const Duration(milliseconds: 350));
    }

    await tester.pumpWidget(StarMdApp(store: store));
    await tester.pumpAndSettle();
    await click(find.text('restart.md').first);
    if (phase == 'read') {
      expect(label('Unsaved changes restored', '已恢复未保存的修改'), findsOneWidget);
      expect(label('Restore draft', '恢复草稿'), findsNothing);
    }
    await tester.pumpAndSettle();
    final source = tester
        .widget<LiveDocumentEditor>(find.byType(LiveDocumentEditor))
        .controller
        .source;
    if (phase == 'write') {
      source.text = 'draft 中文 📝\n';
      await tester.pumpAndSettle();
      for (var i = 0; i < 30; i++) {
        if ((await journal.list(store))
            .any((d) => d.text == 'draft 中文 📝\r\n')) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      expect((await journal.list(store)).single.text, 'draft 中文 📝\r\n');
      expect((await store.open('restart.md')).text, 'original\r\n');
    } else {
      expect(source.session.text, 'draft 中文 📝\r\n');
      expect(source.session.dirty, isTrue);
      expect(source.session.hasBom, isTrue);
      expect((await store.open('restart.md')).text, 'original\r\n');
      await click(label('Save', '保存'));
      await tester.pumpAndSettle();
      expect((await store.open('restart.md')).text, 'draft 中文 📝\r\n');
      expect(await journal.list(store), isEmpty);
    }
    await File(p.join(evidence, 'restart-$phase.json')).writeAsString(
      jsonEncode({
        'platform': 'windows',
        'mode': 'debug',
        'phase': phase,
        'processId': pid,
        'passed': true,
        'bom': true,
        'lineEnding': 'CRLF',
      }),
    );
    await tester.pumpWidget(const SizedBox());
  });
}
