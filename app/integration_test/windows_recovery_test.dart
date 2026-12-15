import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';

import '../test/support/isolated_workspace.dart';
import '../test/support/private_backups.dart';

/// Run twice in separate Windows Debug processes: STARMDS_RECOVERY_PHASE=write,
/// then read. Phase one deliberately leaves only its synthetic fixture on disk.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'unfinished edits survive privately across Windows Debug processes',
    (tester) async {
      expect(Platform.isWindows, isTrue);
      final evidence = Platform.environment['STARMDS_EVIDENCE']!;
      final phase = Platform.environment['STARMDS_RECOVERY_PHASE'];
      expect(phase, anyOf('write', 'read'));
      final marker = File(p.join(evidence, 'restart-target.txt'));
      late IsolatedWorkspace fixture;
      if (phase == 'write') {
        fixture = await IsolatedWorkspace.create();
        final store = fixture.store;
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
        fixture = await IsolatedWorkspace.resume(await marker.readAsString());
        addTearDown(fixture.dispose);
      }
      final store = fixture.store;
      final managed = WorkspaceManager(store).managed;
      Future<void> click(Finder finder) async {
        await tester.tap(finder);
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 350));
        await tester.pump(const Duration(milliseconds: 350));
      }

      await tester.pumpWidget(StarMdApp(store: store));
      await tester.pumpAndSettle();
      await click(find.text('restart.md').first);
      await tester.pumpAndSettle();
      final source = tester
          .widget<LiveDocumentEditor>(find.byType(LiveDocumentEditor))
          .controller
          .source;
      if (phase == 'write') {
        source.text = 'unfinished 中文 📝\n';
        await tester.pumpAndSettle();
        for (var i = 0; i < 30; i++) {
          if ((await privateBackups(managed)).isNotEmpty) break;
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        expect((await privateBackups(managed)).single, (
          path: 'restart.md',
          kind: 'editing',
          text: 'unfinished 中文 📝\r\n',
        ));
        expect(source.session.dirty, isTrue);
      } else {
        expect(source.session.text, 'original\r\n');
        expect(source.session.dirty, isFalse);
        expect(source.session.hasBom, isTrue);
        expect((await privateBackups(managed)).single, (
          path: 'restart.md',
          kind: 'recovery',
          text: 'unfinished 中文 📝\r\n',
        ));
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        await click(find.byKey(const ValueKey('backup-hub')));
        await click(find.byKey(const ValueKey('backup-restart.md-recovery')));
        expect(
          find.textContaining('unfinished 中文 📝', findRichText: true),
          findsWidgets,
        );
        expect(
          find.byKey(const ValueKey('backup-restore')).hitTestable(),
          findsOneWidget,
        );
      }
      expect(await File(p.join(store.root.path, 'restart.md')).readAsBytes(), [
        239,
        187,
        191,
        ...utf8.encode('original\r\n'),
      ]);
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
    },
  );
}
