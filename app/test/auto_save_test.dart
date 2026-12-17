import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/auto_save.dart';
import 'package:starmd/files/document_store.dart';

import 'support/isolated_workspace.dart';

DocumentSession _session(String text) =>
    DocumentSession('note.md', text, utf8.encode(text), false);

class _Fixture {
  _Fixture({bool restored = false}) {
    if (restored) session.edit('historical draft');
    scheduler = AutoSave(
      session: session,
      enabled: () => enabled,
      composing: () => composing,
      blocked: () => blocked,
      save: () async {
        final text = session.text;
        attempts.add(text);
        await beforeWrite?.call();
        if (!scheduler.canSave || failWrite) return;
        writes.add(text);
        final disk = _session(text);
        expectSync(session.acceptMatchingDisk(disk), isTrue);
        disk.dispose();
      },
    );
    addTearDown(() {
      scheduler.dispose();
      session.dispose();
    });
  }

  final session = _session('base');
  late final AutoSave scheduler;
  bool enabled = true, composing = false, blocked = false, failWrite = false;
  final attempts = <String>[], writes = <String>[];
  Future<void> Function()? beforeWrite;
}

void main() {
  const second = Duration(seconds: 1);
  test('undo to the old baseline during replacement survives flush', () async {
    final fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    final file = await File('${fixture.store.root.path}/note.md')
        .writeAsString('base');
    final session = await fixture.store.open('note.md');
    addTearDown(session.dispose);
    final writes = <String>[];
    final store = DocumentStore(
      fixture.store.root,
      fixture.store.queue,
      replace: (temporary, target) async {
        writes.add(await temporary.readAsString());
        if (writes.length == 1) {
          // This replacement already passed the final write guard.
          session.edit('base');
          expect(session.dirty, isFalse);
        }
        await temporary.rename(target.path);
      },
    );
    late final AutoSave scheduler;
    scheduler = AutoSave(
      session: session,
      enabled: () => true,
      composing: () => false,
      blocked: () => false,
      save: () async {
        await store.save(session, stillCurrent: () => scheduler.canSave);
      },
    );
    addTearDown(scheduler.dispose);
    session.edit('in progress');
    await scheduler.flush();
    expect(writes, ['in progress', 'base']);
    expect(await file.readAsString(), 'base');
    expect(session.dirty, isFalse);
  });

  testWidgets(
    'draft-only AI application invalidates writes until another edit',
    (tester) async {
      final gate = Completer<void>();
      final f = _Fixture()..beforeWrite = () => gate.future;
      f.session.edit('before AI');
      await tester.pump(second);
      f.session.edit('reviewed draft');
      f.scheduler.holdDraft();
      expect(f.scheduler.canSave, isFalse);
      gate.complete();
      await f.scheduler.flush();
      await tester.pump(second);
      expect(f.attempts, ['before AI']);
      expect(f.writes, isEmpty);
      expect(f.session.dirty, isTrue);
      f.session.edit('continue editing');
      await tester.pump(second);
      expect(f.writes, ['continue editing']);
    },
  );

  testWidgets('opening a dirty historical draft never starts a save', (
    tester,
  ) async {
    final f = _Fixture(restored: true);
    f.scheduler.preferencesChanged();
    f.scheduler.inputChanged();
    await tester.pump(const Duration(seconds: 5));
    await f.scheduler.flush();
    expect(f.attempts, isEmpty);
    expect(f.session.dirty, isTrue);
    f.session.edit('continued');
    await tester.pump(second);
    expect(f.writes, ['continued']);
  });

  testWidgets('only text edits postpone the one-second deadline', (
    tester,
  ) async {
    final f = _Fixture();
    f.session.edit('one');
    await tester.pump(const Duration(milliseconds: 700));
    f.session.edit('two');
    await tester.pump(const Duration(milliseconds: 999));
    f.scheduler.inputChanged();
    f.scheduler.preferencesChanged();
    expect(f.attempts, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    expect(f.writes, ['two']);
    f.session.edit('three');
    f.session.edit('two');
    await tester.pump(second);
    await f.scheduler.flush();
    expect(f.attempts, ['two']);
  });

  testWidgets('a short worktree pause keeps the original autosave deadline', (
    tester,
  ) async {
    final f = _Fixture();
    f.session.edit('pending');
    await tester.pump(const Duration(milliseconds: 400));
    f.scheduler.setWorktreePaused(true);
    await tester.pump(const Duration(milliseconds: 200));
    f.scheduler.setWorktreePaused(false);
    await tester.pump(const Duration(milliseconds: 399));
    expect(f.attempts, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    expect(f.writes, ['pending']);
  });

  testWidgets('only a save interrupted by the worktree pause restarts', (
    tester,
  ) async {
    final gate = Completer<void>();
    final f = _Fixture()..beforeWrite = () => gate.future;
    f.session.edit('pending');
    await tester.pump(second);
    expect(f.attempts, ['pending']);
    f.scheduler.setWorktreePaused(true);
    gate.complete();
    await tester.pump(second);
    expect(f.writes, isEmpty);

    f.scheduler.setWorktreePaused(false);
    await tester.pump(second);
    expect(f.attempts, ['pending', 'pending']);
    expect(f.writes, ['pending']);

    f.failWrite = true;
    f.session.edit('earlier write error');
    await tester.pump(second);
    f.scheduler.setWorktreePaused(true);
    f.scheduler.setWorktreePaused(false);
    await tester.pump(second);
    expect(f.attempts, ['pending', 'pending', 'earlier write error']);
    expect(f.session.dirty, isTrue);
  });

  testWidgets('composition end without another text edit re-arms saving', (
    tester,
  ) async {
    final f = _Fixture()..composing = true;
    f.session.edit('中文');
    await tester.pump(second);
    await f.scheduler.flush();
    expect(f.attempts, isEmpty);
    f.composing = false;
    f.scheduler.inputChanged();
    await tester.pump(second);
    expect(f.writes, ['中文']);
  });

  testWidgets('disabled, conflict and clean sessions do not write', (
    tester,
  ) async {
    final f = _Fixture()..enabled = false;
    f.session.edit('pending');
    await f.scheduler.flush();
    await tester.pump(second);
    f.enabled = true;
    f.scheduler.preferencesChanged();
    f.blocked = true;
    await tester.pump(second);
    await f.scheduler.flush();
    expect(f.attempts, isEmpty);
    f.blocked = false;
    await f.scheduler.flush();
    await f.scheduler.flush();
    expect(f.writes, ['pending']);
  });

  testWidgets(
    'flush joins an active save and drains newer input exactly once',
    (tester) async {
      final gate = Completer<void>();
      final f = _Fixture()..beforeWrite = () => gate.future;
      f.session.edit('one');
      await tester.pump(second);
      var finished = false;
      final joined = Future.wait([f.scheduler.flush(), f.scheduler.flush()])
          .whenComplete(() => finished = true);
      f.session.edit('two');
      await tester.pump(second);
      expect(f.attempts, ['one']);
      expect(finished, isFalse);
      expect(f.scheduler.canSave, isFalse);
      gate.complete();
      await joined;
      expect(f.attempts, ['one', 'two']);
      expect(f.writes, ['two']);
      expect(finished, isTrue);
      await tester.pump(second);
      expect(f.attempts, hasLength(2));
    },
  );

  testWidgets('new edits retain their own deadline during a timed write', (
    tester,
  ) async {
    final gate = Completer<void>();
    final f = _Fixture()..beforeWrite = () => gate.future;
    f.session.edit('one');
    await tester.pump(second);
    f.session.edit('two');
    gate.complete();
    await tester.pump(const Duration(milliseconds: 999));
    expect(f.attempts, ['one']);
    await tester.pump(const Duration(milliseconds: 1));
    expect(f.writes, ['two']);
  });

  testWidgets('disable then re-enable invalidates a queued write', (
    tester,
  ) async {
    final gate = Completer<void>();
    final f = _Fixture()..beforeWrite = () => gate.future;
    f.session.edit('one');
    await tester.pump(second);
    f.enabled = false;
    f.scheduler.preferencesChanged();
    f.enabled = true;
    f.scheduler.preferencesChanged();
    gate.complete();
    await tester.pump();
    expect(f.writes, isEmpty);
    await tester.pump(second);
    expect(f.writes, ['one']);
  });

  testWidgets('dispose invalidates queued and future requests', (tester) async {
    final gate = Completer<void>();
    final f = _Fixture()..beforeWrite = () => gate.future;
    f.session.edit('one');
    await tester.pump(second);
    f.scheduler.dispose();
    gate.complete();
    await f.scheduler.flush();
    f.session.edit('two');
    await tester.pump(second);
    expect(f.writes, isEmpty);
    expect(f.attempts, ['one']);
  });

  testWidgets('failed write leaves the draft dirty and never spins', (
    tester,
  ) async {
    final f = _Fixture()..failWrite = true;
    f.session.edit('unsaved');
    await tester.pump(second);
    await tester.pump(const Duration(seconds: 10));
    expect(f.attempts, ['unsaved']);
    await f.scheduler.flush();
    expect(f.attempts, hasLength(2));
    expect(f.session.dirty, isTrue);
    f.failWrite = false;
    await f.scheduler.flush();
    expect(f.writes, ['unsaved']);
  });
}
