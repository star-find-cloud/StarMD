import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/document_backups.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';

import '../../test/support/isolated_workspace.dart';

void main() {
  for (final fault in ['timing', 'cleanup', 'prune']) {
    testWidgets('autosave feedback: $fault', (tester) async {
      final env = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(env.dispose);
      tester.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      await tester.binding.setSurfaceSize(const Size(1100, 950));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final file = File('${env.store.root.path}/note.md');
      await tester.runAsync(() => file.writeAsString('A'));
      final watch = Stopwatch();
      final writes = <int>[];
      var triggered = false;
      final store = DocumentStore(
        env.store.root,
        env.store.queue,
        replace: (temp, target) async {
          await temp.rename(target.path);
          writes.add(watch.elapsedMilliseconds);
        },
        cleanup: (dir) async {
          if (fault == 'cleanup') {
            triggered = true;
            throw const FileSystemException('test cleanup failure');
          }
          await env.store.cleanup(dir);
        },
      );
      final catalog = DocumentBackups(
        WorkspaceManager(store).managed,
        replace: (temp, target) async {
          if (fault == 'prune' && await file.readAsString() == 'D') {
            final entries =
                jsonDecode(await temp.readAsString())['documents'] as List;
            final oldCount = entries
                .where((v) => v['kind'] == 'previous')
                .length;
            debugPrint('AUDIT catalog before publish previous=$oldCount');
            if (!triggered && oldCount == 2) {
              triggered = true;
              throw const FileSystemException('test catalog lock during prune');
            }
          }
          await temp.rename(target.path);
        },
      );
      Future<void> wait(int ms) async {
        final d = Duration(milliseconds: ms);
        await tester.runAsync(() => Future<void>.delayed(d));
        await tester.pump(d);
        await tester.pump();
      }

      Future<void> until(bool Function() condition) async {
        for (int j = 0; j < 120; j++) {
          await wait(30);
          if (condition()) return;
        }
        fail('Timed out at $fault');
      }

      await tester.runAsync(
        () => tester.pumpWidget(
          StarMdApp(store: store, documentBackups: catalog),
        ),
      );
      final link = find.text('note.md').hitTestable();
      await until(() => link.evaluate().isNotEmpty);
      await tester.runAsync(() => tester.tap(link.last));
      await until(() => find.byType(LiveDocumentEditor).evaluate().isNotEmpty);
      final doc = tester
          .widget<LiveDocumentEditor>(find.byType(LiveDocumentEditor))
          .controller;
      Future<String> disk() async =>
          (await tester.runAsync(file.readAsString))!;
      Future<void> edit(String text) async {
        await tester.runAsync(() async {
          watch
            ..reset()
            ..start();
          doc.source.text = text;
        });
        await tester.pump();
      }

      if (fault == 'timing') {
        for (final value in ['one', 'two']) {
          await edit(value);
          await wait(600);
          final text = await disk();
          debugPrint(
            'AUDIT $value elapsed=${watch.elapsedMilliseconds}ms disk=$text',
          );
          expect(text, 'A');
        }
        await until(() => !doc.source.session.dirty);
        expect(writes, hasLength(1));
        expect(writes.single, greaterThanOrEqualTo(1000));
        expect(await disk(), 'two');
      } else {
        for (final value in fault == 'cleanup' ? ['B'] : ['B', 'C', 'D']) {
          await edit(value);
          await until(
            () =>
                !doc.source.session.dirty &&
                find
                    .byKey(const ValueKey('document-saving'))
                    .evaluate()
                    .isEmpty,
          );
          expect(await disk(), value);
        }
        await until(
          () => find
              .textContaining('temporary files or old backups')
              .evaluate()
              .isNotEmpty,
        );
        expect(triggered, isTrue);
        expect(find.textContaining('Save failed'), findsNothing);
        expect(find.byKey(const ValueKey('document-dirty')), findsNothing);
        expect(
          find.textContaining('temporary files or old backups'),
          findsOneWidget,
        );
      }
      debugPrint(
        'AUDIT $fault writes=$writes faultInjected=$triggered dirty=${doc.source.session.dirty} disk=${await disk()}',
      );
      expect(find.text('Saved'), findsNothing);
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    });
  }
}
