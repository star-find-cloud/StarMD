import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/document_backups.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/main.dart';

import 'support/isolated_workspace.dart';

void main() {
  for (final (label, cancelled) in [
    ('checkout excludes input and unlocks on success', false),
    ('checkout excludes input and unlocks on cancellation', true),
    ('dirty checkout restores the pending autosave', null),
  ]) {
    testWidgets(label, (tester) async {
      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      final store = _CheckoutStore(fixture.store.root, fixture.store.queue);
      addTearDown(store.resume);
      final backups = _EditingBackups(WorkspaceManager(store).managed);
      addTearDown(backups.resume);
      tester.platformDispatcher.localesTestValue = const [Locale('en')];
      addTearDown(tester.platformDispatcher.clearLocalesTestValue);
      await tester.binding.setSurfaceSize(const Size(1400, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      Future<String> git(List<String> args) async {
        final result = await Process.run('git', [
          '-C',
          store.root.path,
          ...args,
        ]);
        expect(result.exitCode, 0, reason: '${result.stderr}');
        return (result.stdout as String).trim();
      }

      Future<void> until(bool Function() condition) async {
        for (var step = 0; step < 180; step++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 25)),
          );
          await tester.pump(const Duration(milliseconds: 25));
          if (condition()) return;
        }
        fail('Checkout UI did not reach the expected state');
      }

      final file = File('${store.root.path}/note.md');
      await tester.runAsync(() async {
        await git(['init', '-b', 'main']);
        await git(['config', 'user.name', 'StarMD Test']);
        await git(['config', 'user.email', 'test@example.invalid']);
        await git(['config', 'commit.gpgSign', 'false']);
        await file.writeAsString('# Main content');
        await git(['add', 'note.md']);
        await git(['commit', '-m', 'main']);
        await git(['switch', '-c', 'review']);
        await file.writeAsString('# Review content');
        await git(['commit', '-am', 'review']);
        await git(['switch', 'main']);
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(platform: TargetPlatform.windows),
            home: Home(
              store: store,
              documentBackups: backups,
              onLocale: (_) {},
            ),
          ),
        );
      });
      final editor = find.byType(LiveDocumentEditor);
      final branch = find
          .byKey(const ValueKey('document-branch'))
          .hitTestable();
      final entry = find.text('note.md').hitTestable();
      await until(
        () => branch.evaluate().isNotEmpty && entry.evaluate().isNotEmpty,
      );
      await tester.runAsync(() => tester.tap(entry));
      await until(() => editor.evaluate().isNotEmpty);
      final initial = tester.widget<LiveDocumentEditor>(editor).controller;

      await tester.runAsync(() => tester.tap(branch));
      final target = find
          .byKey(const ValueKey('branch-ref:heads/review'))
          .hitTestable();
      await until(() => target.evaluate().isNotEmpty);
      if (cancelled == null) {
        // Deliver the pending editor revision before checkout acquires the
        // lock, and hold its private copy long enough for autosave to be due.
        backups.delayNextEdit = true;
        initial.source.text = '# Pending autosave';
        await until(() => backups.entered.isCompleted);
        await tester.runAsync(() => tester.tap(target));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 1250));
        expect(await tester.runAsync(file.readAsString), '# Main content');
        expect(initial.source.session.dirty, isTrue);

        backups.resume();
        final denied = find.text('Save your edits before continuing.');
        await until(() => denied.evaluate().isNotEmpty);
        expect(
          await tester.runAsync(() => git(['branch', '--show-current'])),
          'main',
        );
        // No further user input. The write which reached its deadline during
        // the lock should still run now that the same editor is writable.
        await until(() => !initial.source.session.dirty);
        expect(await tester.runAsync(file.readAsString), '# Pending autosave');
        await tester.pumpWidget(const SizedBox());
        return;
      }
      store.pauseCheckout = true;
      await tester.runAsync(() => tester.tap(target));
      await until(() => store.entered.isCompleted);
      // Let the branch-picker transition finish while the worktree is held.
      await tester.pump(const Duration(milliseconds: 400));

      final editorPoint = tester.getTopLeft(editor) + const Offset(30, 30);
      await tester.tapAt(editorPoint);
      await tester.pump();
      if (tester.testTextInput.hasAnyClients) {
        tester.testTextInput.updateEditingValue(
          const TextEditingValue(
            text: 'Input during checkout',
            selection: TextSelection.collapsed(offset: 21),
          ),
        );
        await tester.pump();
      }
      expect(initial.source.text, '# Main content');
      expect(initial.source.session.dirty, isFalse);

      store.cancelCheckout = cancelled;
      store.resume();
      bool canOpenFile() => find
          .descendant(
            of: find.byKey(const ValueKey('document:note.md')),
            matching: find.byWidgetPredicate(
              (widget) => widget is InkWell && widget.onTap != null,
            ),
          )
          .hitTestable()
          .evaluate()
          .isNotEmpty;
      await until(
        () => canOpenFile() && (cancelled || editor.evaluate().isEmpty),
      );
      expect(
        await tester.runAsync(() => git(['branch', '--show-current'])),
        cancelled ? 'main' : 'review',
      );
      if (!cancelled) {
        await tester.runAsync(() => tester.tap(entry));
        await until(() => editor.evaluate().isNotEmpty);
      }
      final current = tester.widget<LiveDocumentEditor>(editor).controller;
      if (cancelled) expect(current, same(initial));
      expect(
        current.source.text,
        cancelled ? '# Main content' : '# Review content',
      );
      await tester.tapAt(tester.getTopLeft(editor) + const Offset(30, 30));
      await tester.pump();
      expect(tester.testTextInput.hasAnyClients, isTrue);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(milliseconds: 350));
    }, variant: const TargetPlatformVariant({TargetPlatform.windows}));
  }
}

class _CheckoutStore extends DocumentStore {
  _CheckoutStore(super.root, super.queue);

  bool pauseCheckout = false;
  bool cancelCheckout = false;
  final entered = Completer<void>();
  final _resume = Completer<void>();

  void resume() {
    if (!_resume.isCompleted) _resume.complete();
  }

  @override
  Future<Directory> resolveDirectory(String relative) async {
    if (relative.isEmpty && pauseCheckout) {
      pauseCheckout = false;
      entered.complete();
      await _resume.future;
      if (cancelCheckout) throw const AppError(AppErrorCode.operationCancelled);
    }
    return super.resolveDirectory(relative);
  }
}

class _EditingBackups extends DocumentBackups {
  _EditingBackups(super.managed);

  bool delayNextEdit = false;
  final entered = Completer<void>();
  final _resume = Completer<void>();

  void resume() {
    if (!_resume.isCompleted) _resume.complete();
  }

  @override
  Future<void> protect(
    String root,
    String path,
    List<int> bytes, {
    bool previous = false,
    String? name,
    String? preserveId,
  }) async {
    if (delayNextEdit && !previous) {
      delayNextEdit = false;
      entered.complete();
      await _resume.future;
    }
    return super.protect(
      root,
      path,
      bytes,
      previous: previous,
      name: name,
      preserveId: preserveId,
    );
  }
}
