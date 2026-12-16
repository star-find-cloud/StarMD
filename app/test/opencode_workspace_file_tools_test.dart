import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/ai/file_tools/opencode_file_mutation.dart';
import 'package:starmd/ai/file_tools/opencode_file_queries.dart';
import 'package:starmd/ai/file_tools/opencode_file_revert.dart';
import 'package:starmd/ai/file_tools/opencode_file_workspace.dart';
import 'package:starmd/ai/file_tools/opencode_turn_file_backup.dart';
import 'package:starmd/ai/session/session_runner.dart';
import 'package:starmd/ai/session/session_model_transport.dart';
import 'package:starmd/ai/session/session_store.dart';
import 'package:starmd/ai/session/session_tool_permission.dart';
import 'package:starmd/ai/session/session_tool_registry.dart';
import 'package:starmd/ai/session/session_tool_runtime.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_file_mode.dart';
import 'package:starmd/models/model_config.dart';

import 'support/model_server.dart';
import 'support/opencode_session_responses_fixture.dart';

class _LoopbackHttp extends HttpOverrides {}

const _session = 'real-files';
const _finish = SessionModelFinish(reason: 'stop');
const _eof = SessionModelStreamException(
  kind: SessionModelErrorKind.interrupted,
  message: 'Test physical stream ended before the terminal frame',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory tmp, root;
  late File transcript;
  late OpenCodeSessionStore sessions;
  late OpencodeTurnFileBackup journal;
  late OpenCodeFileWorkspace workspace;
  late SessionToolPermission permissions;
  late OpenCodeFileLocks locks;
  late SessionRunCoordinator coordinator;
  late List<Object> lifecycle;
  DocumentSession? editor;
  SessionToolSelection? selection;
  var selectionOnly = false;
  Future<void> Function(File target)? beforeReplacement;
  File file(String name) => File(p.join(root.path, name));

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('starmd-real-file-tools-');
    root = await Directory(p.join(tmp.path, 'workspace')).create();
    final private = await Directory(p.join(tmp.path, 'private')).create();
    transcript = File(p.join(private.path, 'session.sqlite3'));
    sessions = await OpenCodeSessionStore.open(transcript);
    sessions.create(sessionId: _session, workspaceId: 'test');
    beforeReplacement = null;
    final documents = DocumentStore(
      root,
      WorkspaceQueue(),
      replace: (staging, target) async {
        await beforeReplacement?.call(target);
        await staging.rename(target.path);
      },
    );
    permissions = SessionToolPermission(
      rules: const [
        SessionPermissionRule('*', '*', SessionPermissionEffect.allow),
        SessionPermissionRule(
          'read',
          '*/outside-read.md',
          SessionPermissionEffect.deny,
        ),
      ],
    );
    locks = OpenCodeFileLocks();
    workspace = OpenCodeFileWorkspace(
      documents: documents,
      permissions: permissions,
      scopeFor: (_) => selectionOnly
          ? SessionToolScope.selection(
              canAccess: (_) => true,
              current: () => selection,
            )
          : SessionToolScope.workspace(canAccess: (_) => true),
      editorFor: (_) => editor,
    );
    journal = await OpencodeTurnFileBackup.open(
      workspace: documents,
      privateDirectory: private,
      hasUnsavedChanges: (_) => editor?.dirty ?? false,
      withPaths: <T>(paths, action) =>
          locks.run(paths.map(workspace.canonical), action),
    );
    lifecycle = [];
    selection = null;
    selectionOnly = false;
    editor = null;
    addTearDown(() async {
      await coordinator.close();
      sessions.close();
      journal.close();
      await tmp.delete(recursive: true);
    });
  });

  void bind(
    Stream<SessionStreamEvent> Function(int step) script, {
    String model = 'fixture',
    SessionModelStream? transportStream,
  }) {
    var step = 0;
    final mutations = OpenCodeFileMutations(
      workspace: workspace,
      sessions: sessions,
      backup: journal,
      locks: locks,
    );
    final runtime = SessionToolRuntime(
      registry: SessionToolRegistry([
        ...openCodeFileQueries(workspace, sessions: sessions),
        ...mutations.tools,
      ]),
      permissions: permissions,
      accessFor: (_, _) =>
          throw StateError('File handlers resolve their actual resources'),
    );
    final runner = OpenCodeSessionRunner(
      sessions,
      stream: transportStream ?? ((_) => script(++step)),
      select: (id) => runtime.select(
        SessionRunnerSelection(
          agent: 'build',
          model: SessionModelRef(providerId: 'local', id: model),
          system: const [],
        ),
        sessionId: id,
      ),
      retryWait: (_) async {},
    );
    coordinator = SessionRunCoordinator(
      sessions,
      drain: runner.drain,
      reportLifecycleFailure: (error, _) => lifecycle.add(error),
    );
  }

  Future<SessionAdmission> admit() => sessions.prompt(
    sessionId: _session,
    resume: false,
    prepare: (_) => {'text': 'work'},
  );
  Iterable<SessionEvent> records(SessionEventKind kind) =>
      sessions.events(_session).where((e) => e.kind == kind);
  SessionToolCall tool(String id, String name, Map<String, Object?> input) =>
      SessionToolCall(id: id, name: name, input: input);
  Future<void> waitForWrites(int n) async {
    final limit = Stopwatch()..start();
    while (records(SessionEventKind.toolSuccess).length < n) {
      if (limit.elapsed > const Duration(seconds: 5)) {
        throw StateError(
          'Expected $n tool successes, got ${sessions.events(_session).map((e) => (e.kind, e.data)).toList()}',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  test('complete writes survive drop, incomplete call does not run, staged revert restores bytes', () async {
    final original = [239, 187, 191, ...'before\r\n'.codeUnits];
    await file('original.md').writeAsBytes(original);
    await file('incomplete.md').writeAsString('untouched');
    bind((step) async* {
      if (step != 1) {
        yield _finish;
        return;
      }
      yield tool('written', 'write', {
        'path': 'original.md',
        'content': 'changed',
      });
      yield tool('created', 'write', {
        'path': 'nested/new.md',
        'content': 'new text',
      });
      await waitForWrites(2);
      yield const SessionToolInputStart(id: 'partial', name: 'write');
      yield const SessionToolInputDelta(
        id: 'partial',
        name: 'write',
        text: '{"path":"incomplete.md"',
      );
      throw _eof;
    });
    final turn = await admit();
    await coordinator.run(_session);
    expect(records(SessionEventKind.retryScheduled), hasLength(1));
    expect(records(SessionEventKind.toolCalled), hasLength(2));
    expect(records(SessionEventKind.toolSuccess), hasLength(2));
    expect(await file('original.md').readAsBytes(), [
      239,
      187,
      191,
      ...'changed'.codeUnits,
    ]);
    expect(await file('nested/new.md').readAsString(), 'new text');
    expect(await file('incomplete.md').readAsString(), 'untouched');
    final rewind = OpenCodeFileRevert(sessions, journal);
    final report = await rewind.stage(_session, turn.id);
    expect(report.failures, isEmpty);
    expect(report.restored, unorderedEquals(['original.md', 'nested/new.md']));
    expect(await file('original.md').readAsBytes(), original);
    expect(await file('nested/new.md').exists(), false);
    expect(await file('incomplete.md').readAsString(), 'untouched');
    expect(sessions.stagedBoundary(_session), turn.id);
    expect(lifecycle, isEmpty);
  });

  test('read-after-write and grep use actual authorized bytes; path outside is rejected', () async {
    await file('outside-read.md').writeAsString('shared secret\n');
    bind((step) async* {
      if (step == 1) {
        yield tool('write', 'write', {
          'path': 'in.md',
          'content': 'shared text\n',
        });
      }
      if (step == 2) {
        yield tool('read', 'read', {'path': 'in.md'});
        yield tool('find', 'grep', {
          'pattern': 'shared',
          'literal': true,
          'path': '.',
        });
        yield tool('outside', 'read', {'path': '../private/session.sqlite3'});
      }
      yield _finish;
    });
    await admit();
    await coordinator.run(_session);
    expect(records(SessionEventKind.toolSuccess).length, 3);
    final successful = records(SessionEventKind.toolSuccess)
        .map((e) => e.data.toString())
        .join('\n');
    expect(successful, contains('shared text'));
    expect(successful, isNot(contains('shared secret')));
    expect(
      records(SessionEventKind.toolFailed).single.data.toString(),
      contains('invalidPath'),
    );
  });

  test('selection edit modifies only attached occurrence and read shows only current selection', () async {
    const contents = 'old outside\nold inside\nno outside';
    await file('range.md').writeAsString(contents);
    editor = await workspace.documents.open('range.md');
    selectionOnly = true;
    selection = SessionToolSelection(
      file('range.md').path,
      start: 12,
      end: 22,
      revision: editor!.revision,
    );
    bind((step) async* {
      if (step == 1) yield tool('read', 'read', {'path': 'range.md'});
      if (step == 2) {
        yield tool('edit', 'edit', {
          'path': 'range.md',
          'oldString': 'old',
          'newString': 'new',
        });
      }
      yield _finish;
    });
    await admit();
    await coordinator.run(_session);
    expect(
      await file('range.md').readAsString(),
      'old outside\nnew inside\nno outside',
    );
    final successful = records(SessionEventKind.toolSuccess)
        .map((e) => e.data.toString())
        .join('\n');
    expect(successful, contains('old inside'));
    expect(successful, isNot(contains('old outside')));
  });
  test('patch checks all resolved paths before changing any file', () async {
    await file('first.md').writeAsString('before\n');
    await file('denied.md').writeAsString('keep\n');
    permissions.setSessionRules(_session, const [
      SessionPermissionRule(
        'edit',
        '*/denied.md',
        SessionPermissionEffect.deny,
      ),
    ]);
    bind((step) async* {
      if (step == 1) {
        yield tool('patch', 'patch', {
          'patchText': [
            '*** Begin Patch',
            '*** Update File: first.md',
            '@@',
            '-before',
            '+after',
            '*** Delete File: denied.md',
            '*** End Patch',
          ].join('\n'),
        });
      }
      yield _finish;
    }, model: 'gpt-5-fixture');
    final turn = await admit();
    await coordinator.run(_session);
    expect(await file('first.md').readAsString(), 'before\n');
    expect(await file('denied.md').readAsString(), 'keep\n');
    expect(
      records(SessionEventKind.toolFailed).single.data.toString(),
      contains('permission.rejected'),
    );
    final report = await OpenCodeFileRevert(
      sessions,
      journal,
    ).stage(_session, turn.id);
    expect(report.restored, isEmpty);
    expect(report.failures, isEmpty);
  });

  test(
    'restore reports partial effects and keeps a later independent write',
    () async {
      await file('left.md').writeAsString('left before');
      await file('right.md').writeAsString('right before');
      bind((step) async* {
        if (step == 1) {
          yield tool('left', 'write', {
            'path': 'left.md',
            'content': 'left tool',
          });
          yield tool('right', 'write', {
            'path': 'right.md',
            'content': 'right tool',
          });
          await waitForWrites(2);
        }
        yield _finish;
      });
      final turn = await admit();
      await coordinator.run(_session);
      await file('right.md').writeAsString('right later user');
      final revert = OpenCodeFileRevert(sessions, journal);
      final result = await revert.stage(_session, turn.id);
      expect(result.restored, ['left.md']);
      expect(result.failures.keys, ['right.md']);
      expect(sessions.stagedBoundary(_session), isNull);
      expect(await file('left.md').readAsString(), 'left before');
      expect(await file('right.md').readAsString(), 'right later user');
      final cleared = await revert.clear(_session);
      expect(cleared.complete, isTrue);
      expect(await file('left.md').readAsString(), 'left tool');
      expect(await file('right.md').readAsString(), 'right later user');
    },
  );
  test(
    'failed source removal leaves the move target journaled and reversible',
    () async {
      await file('from.md').writeAsString('old source\n');
      await file('to.md').writeAsString('old target\n');
      beforeReplacement = (target) async {
        if (p.basename(target.path) == 'to.md') {
          beforeReplacement = null;
          await file('from.md').writeAsString('external source\n');
        }
      };
      bind((step) async* {
        if (step == 1) {
          yield tool('move', 'patch', {
            'patchText': [
              '*** Begin Patch',
              '*** Update File: from.md',
              '*** Move to: to.md',
              '@@',
              '-old source',
              '+moved text',
              '*** End Patch',
            ].join('\n'),
          });
        }
        yield _finish;
      }, model: 'gpt-5-fixture');
      final turn = await admit();
      await coordinator.run(_session);
      expect(await file('from.md').readAsString(), 'external source\n');
      expect(await file('to.md').readAsString(), 'moved text\n');
      expect(
        records(SessionEventKind.toolFailed).single.data.toString(),
        contains('but failed to remove'),
      );
      final restored = await OpenCodeFileRevert(
        sessions,
        journal,
      ).stage(_session, turn.id);
      expect(restored.complete, isTrue);
      expect(restored.restored, ['to.md']);
      expect(await file('from.md').readAsString(), 'external source\n');
      expect(await file('to.md').readAsString(), 'old target\n');
    },
  );
  test('TLS provider drops after two actual writes, restart replays only landings', () async {
    final previous = HttpOverrides.current;
    HttpOverrides.global = _LoopbackHttp();
    addTearDown(() => HttpOverrides.global = previous);
    final server = await ModelServer.create();
    addTearDown(server.close);
    final transport = OpenCodeModelTransport(
      clientFactory: server.client,
      authorize: (_) => (
        config: ModelConfig(
          id: ModelConfig.newId(),
          provider: ModelProvider.custom,
          name: 'Node 5 synthetic TLS',
          model: 'fixture',
          endpoint: server.endpoint,
          protocol: ModelProtocol.responses,
        ),
        key: 'test-key',
      ),
    );
    await file('first.md').writeAsString('one before');
    await file('third.md').writeAsString('unchanged');
    server.handler = (request) async {
      final count = server.bodies.length;
      final response = request.response;
      startModelSse(response);
      startOpenCodeResponse(response, 'r$count');
      if (count == 1) {
        writeOpenCodeResponseCall(
          response,
          index: 0,
          name: 'write',
          arguments: '{"path":"first.md","content":"one after"}',
          completed: true,
        );
        writeOpenCodeResponseCall(
          response,
          index: 1,
          name: 'write',
          arguments: '{"path":"second.md","content":"two created"}',
          completed: true,
        );
        await response.flush();
        await waitForWrites(2);
        writeOpenCodeResponseCall(
          response,
          index: 2,
          name: 'write',
          arguments: '{"path":"third.md","content":',
          completed: false,
        );
        await response.flush();
        return; // Server closes this actual TLS SSE response without a terminal.
      }
      finishOpenCodeResponse(
        response,
        'Recovered without repeating local edits.',
      );
    };
    bind(
      (_) => throw StateError('The test must use transport'),
      transportStream: transport.stream,
    );
    final turn = await admit();
    try {
      await coordinator.run(_session).timeout(const Duration(seconds: 15));
    } on SessionRunFailure catch (error) {
      fail(
        'TLS runner returned ${error.error}; requests: ${server.bodies.length}; events: ${sessions.events(_session).map((e) => (e.kind, e.data)).toList()}',
      );
    }
    expect(server.bodies.length, 2);
    final replay = server.bodies.last['input'].toString();
    expect(replay, contains('call_0'));
    expect(replay, contains('call_1'));
    expect(replay, isNot(contains('call_2')));
    expect(records(SessionEventKind.toolSuccess), hasLength(2));
    expect(await file('first.md').readAsString(), 'one after');
    expect(await file('second.md').readAsString(), 'two created');
    expect(await file('third.md').readAsString(), 'unchanged');
    final rewind = OpenCodeFileRevert(sessions, journal);
    final applied = await rewind.stage(_session, turn.id);
    expect(applied.restored, unorderedEquals(['first.md', 'second.md']));
    expect(await file('first.md').readAsString(), 'one before');
    expect(await file('second.md').exists(), false);
  });

  test('implicit prompt commit reconciles exact file intent after reopening transcript', () async {
    await file('one.md').writeAsString('baseline\n');
    bind((step) async* {
      if (step == 1) {
        yield tool('write', 'write', {
          'path': 'one.md',
          'content': 'AI bytes\n',
        });
      }
      yield _finish;
    });
    final original = await admit();
    await coordinator.run(_session);
    final rewind = OpenCodeFileRevert(sessions, journal);
    expect((await rewind.stage(_session, original.id)).complete, true);
    expect(await file('one.md').readAsString(), 'baseline\n');
    final next = await admit(); // Prompts implicitly commit the observed stage.
    expect(sessions.stagedBoundary(_session), isNull);
    expect(sessions.committedFileRevertIntents(_session), hasLength(1));
    final reopened = await OpenCodeSessionStore.open(transcript);
    try {
      final reconstructed = OpenCodeFileRevert(reopened, journal);
      expect((await reconstructed.clear(_session)).restored, isEmpty);
      expect(await file('one.md').readAsString(), 'baseline\n');
      expect([
        ...reopened.inbox(_session).map((entry) => entry.id),
        ...reopened.messages(_session).map((entry) => entry.id),
      ], contains(next.id));
    } finally {
      reopened.close();
    }
  });
  test(
    'same path writes serialize and stage returns only the first bytes',
    () async {
      await file('one.md').writeAsString('initial');
      bind((step) async* {
        if (step == 1) {
          yield tool('first', 'write', {'path': 'one.md', 'content': 'first'});
          yield tool('second', 'write', {
            'path': 'one.md',
            'content': 'second',
          });
          await waitForWrites(2);
        }
        yield _finish;
      });
      final turn = await admit();
      await coordinator.run(_session);
      expect(await file('one.md').readAsString(), 'second');
      final stage = await OpenCodeFileRevert(
        sessions,
        journal,
      ).stage(_session, turn.id);
      expect(stage.restored, ['one.md']);
      expect(await file('one.md').readAsString(), 'initial');
    },
  );

  test(
    'live permission changes block queued write before disk or journal',
    () async {
      await file('lock.md').writeAsString('original');
      permissions.setSessionRules(_session, const [
        SessionPermissionRule('edit', '*', SessionPermissionEffect.ask),
      ]);
      bind((step) async* {
        if (step == 1) {
          yield tool('waiting', 'write', {
            'path': 'lock.md',
            'content': 'blocked',
          });
        }
        yield _finish;
      });
      final turn = await admit();
      final run = coordinator.run(_session);
      final start = Stopwatch()..start();
      while (permissions.pending(_session).isEmpty &&
          start.elapsed < const Duration(seconds: 3)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final pending = permissions.pending(_session).single;
      expect(await file('lock.md').readAsString(), 'original');
      expect(pending.request.targets.single.path, file('lock.md').path);
      permissions.setSessionRules(_session, const [
        SessionPermissionRule(
          'edit',
          '*/lock.md',
          SessionPermissionEffect.deny,
        ),
      ]);
      expect(permissions.reply(pending.id, SessionPermissionReply.once), false);
      await run;
      expect(await file('lock.md').readAsString(), 'original');
      expect(
        records(SessionEventKind.toolFailed).single.data.toString(),
        contains('permission.rejected'),
      );
      final stage = await OpenCodeFileRevert(
        sessions,
        journal,
      ).stage(_session, turn.id);
      expect(stage.restored, isEmpty);
    },
  );

  test(
    'existing private file permissions are not widened by a whole file write',
    () async {
      await file('private.md').writeAsString('before');
      setWorkspaceFileMode(file('private.md').path, 384); // 0600
      bind((step) async* {
        if (step == 1) {
          yield tool('write', 'write', {
            'path': 'private.md',
            'content': 'after',
          });
        }
        yield _finish;
      });
      await admit();
      await coordinator.run(_session);
      expect(await file('private.md').readAsString(), 'after');
      expect((await file('private.md').stat()).mode & 511, 384);
    },
    skip: Platform.isWindows ? 'POSIX permission bits' : false,
  );
  test(
    'case-only patch move preserves native spelling and restores original path',
    () async {
      await file('same.md').writeAsString('before\n');
      bind((step) async* {
        if (step == 1) {
          yield tool('case', 'patch', {
            'patchText': [
              '*** Begin Patch',
              '*** Update File: same.md',
              '*** Move to: Same.md',
              '@@',
              '-before',
              '+after',
              '*** End Patch',
            ].join('\n'),
          });
        }
        yield _finish;
      }, model: 'gpt-5-fixture');
      final turn = await admit();
      await coordinator.run(_session);
      expect(await root.list().map((e) => p.basename(e.path)).toList(), [
        'Same.md',
      ]);
      expect(await file('Same.md').readAsString(), 'after\n');
      final report = await OpenCodeFileRevert(
        sessions,
        journal,
      ).stage(_session, turn.id);
      expect(report.complete, isTrue);
      expect(await root.list().map((e) => p.basename(e.path)).toList(), [
        'same.md',
      ]);
      expect(await file('same.md').readAsString(), 'before\n');
    },
  );
  test(
    'corrected filename still requests its own canonical read grant',
    () async {
      final corrected = file('with\u00a0space.md');
      await corrected.writeAsString('report title');
      permissions.setSessionRules(_session, [
        SessionPermissionRule(
          'read',
          corrected.path,
          SessionPermissionEffect.ask,
        ),
      ]);
      bind((step) async* {
        if (step == 1) {
          yield tool('filename', 'read', {'path': 'with space.md'});
        }
        yield _finish;
      });
      await admit();
      final run = coordinator.run(_session);
      final start = Stopwatch()..start();
      while (permissions.pending(_session).isEmpty &&
          start.elapsed < const Duration(seconds: 3)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final pending = permissions.pending(_session).single;
      expect(pending.request.targets.single.path, corrected.path);
      expect(records(SessionEventKind.toolSuccess), isEmpty);
      expect(
        permissions.reply(pending.id, SessionPermissionReply.once),
        isTrue,
      );
      await run;
      expect(
        records(SessionEventKind.toolSuccess).single.data.toString(),
        contains('report title'),
      );
    },
  );
  test('read of a nested file loads nearest authorized instructions once and retains them on reopen', () async {
    await file('AGENTS.md')
        .writeAsString('root boot guidance, not discovered twice');
    await file('section/CLAUDE.md').create(recursive: true);
    await file('section/CLAUDE.md')
        .writeAsString('parent fallback instructions');
    await file('section/deep/AGENTS.md').create(recursive: true);
    await file('section/deep/AGENTS.md').writeAsString('deep instructions');
    await file('section/deep/CLAUDE.md').writeAsString('lower priority secret');
    await file('section/deep/read.md').writeAsString('document contents');
    bind((step) async* {
      if (step == 1) {
        yield tool('read1', 'read', {'path': 'section/deep/read.md'});
        yield tool('read2', 'read', {'path': 'section/deep/read.md'});
      }
      if (step == 2) {
        yield tool('read3', 'read', {'path': 'section/deep/read.md'});
      }
      yield _finish;
    });
    await admit();
    await coordinator.run(_session);
    final injected = records(SessionEventKind.synthetic).single;
    final paths = (injected.data['metadata'] as Map)['instruction'] as Map;
    expect(paths['paths'], [
      p.join(root.path, 'section', 'deep', 'AGENTS.md'),
      p.join(root.path, 'section', 'CLAUDE.md'),
    ]);
    expect(
      injected.data['text'],
      allOf(
        contains('deep instructions'),
        contains('parent fallback instructions'),
      ),
    );
    expect(
      injected.data['text'],
      isNot(
        anyOf(
          contains('lower priority secret'),
          contains('root boot guidance'),
        ),
      ),
    );
    await coordinator.close();
    sessions.close();
    sessions = await OpenCodeSessionStore.open(transcript);
    expect(sessions.injectedFileInstructionPaths(_session), paths['paths']);
    bind((step) async* {
      if (step == 1) {
        yield tool('on-reopen', 'read', {'path': 'section/deep/read.md'});
      }
      yield _finish;
    });
    await admit();
    await coordinator.run(_session);
    expect(records(SessionEventKind.synthetic), hasLength(1));
  });

  test(
    'nested guidance cannot read a child outside the file permission grant',
    () async {
      await file('folder/AGENTS.md').create(recursive: true);
      await file('folder/AGENTS.md')
          .writeAsString('not authorized for model context');
      await file('folder/text.md').writeAsString('ordinary result');
      permissions.setSessionRules(_session, [
        SessionPermissionRule(
          'read',
          file('folder/AGENTS.md').path,
          SessionPermissionEffect.deny,
        ),
      ]);
      bind((step) async* {
        if (step == 1) {
          yield tool('authorized', 'read', {'path': 'folder/text.md'});
        }
        yield _finish;
      });
      await admit();
      await coordinator.run(_session);
      expect(
        records(SessionEventKind.toolSuccess).single.data.toString(),
        contains('ordinary result'),
      );
      expect(records(SessionEventKind.synthetic), isEmpty);
    },
  );

  test('missing nested path names the first missing folder and an authorized suggestion', () async {
    await Directory(p.join(root.path, 'docs', 'examples'))
        .create(recursive: true);
    bind((step) async* {
      if (step == 1) {
        yield tool('missing', 'read', {
          'path': 'docs/exampls/missing/guide.md',
        });
      }
      yield _finish;
    });
    await admit();
    await coordinator.run(_session);
    final message = records(SessionEventKind.toolFailed).single.data.toString();
    expect(message, contains(p.join('docs', 'exampls')));
    expect(message, contains('The nearest folder that does is docs'));
    expect(message, contains(p.join('docs', 'examples')));
  });

  test(
    'finds a Unicode NFC-equivalent actual file with workspace authority',
    () async {
      await file('Cafe\u0301.md').writeAsString('actual decomposed spelling');
      bind((step) async* {
        if (step == 1) {
          yield tool('nfc', 'read', {'path': 'Caf\u00e9.md'});
        }
        yield _finish;
      });
      await admit();
      await coordinator.run(_session);
      expect(
        records(SessionEventKind.toolSuccess).single.data.toString(),
        contains('actual decomposed spelling'),
      );
    },
  );
  test('empty grep fails before permission or workspace enumeration', () async {
    await file('match.md').writeAsString('alpha 45\n');
    permissions.setSessionRules(_session, const [
      SessionPermissionRule('grep', '*', SessionPermissionEffect.ask),
    ]);
    bind((step) async* {
      if (step == 1) {
        yield tool('empty', 'grep', {'path': '.', 'pattern': ''});
      }
      yield _finish;
    });
    await admit();
    await coordinator.run(_session).timeout(const Duration(seconds: 3));
    expect(records(SessionEventKind.toolSuccess), isEmpty);
    expect(
      records(SessionEventKind.toolFailed).single.data.toString(),
      contains('Pattern must not be empty'),
    );
    expect(permissions.pending(_session), isEmpty);
  });
  test('nested regular-expression search uses ancestor ignore and survives malformed UTF-8', () async {
    await file('nested/visible.md').create(recursive: true);
    await file('nested/visible.md').writeAsString('alpha 42\n');
    await file('nested/hidden.md').writeAsString('alpha 99\n');
    await file('nested/damaged.md')
        .writeAsBytes([255, ...'alpha 413\nalpha 17\n'.codeUnits]);
    await file('.ignore').writeAsString('[\nhidden.md\n');
    bind((step) async* {
      if (step == 1) {
        yield tool('re', 'grep', {
          'path': 'nested',
          'pattern': r'^alpha\s+\d+$',
        });
      }
      yield _finish;
    });
    await admit();
    await coordinator.run(_session);
    final matched = records(SessionEventKind.toolSuccess).single.data
        .toString();
    expect(matched, allOf(contains('alpha 42'), contains('alpha 17')));
    expect(matched, isNot(anyOf(contains('alpha 99'), contains('alpha 413'))));
  });
  test(
    'search never consumes an ancestor ignore file whose read is denied',
    () async {
      final ignore = await file('.ignore').writeAsString('included.md\n');
      await file('nested/included.md').create(recursive: true);
      await file('nested/included.md').writeAsString('actual match\n');
      permissions.setSessionRules(_session, [
        SessionPermissionRule(
          'read',
          ignore.path,
          SessionPermissionEffect.deny,
        ),
      ]);
      bind((step) async* {
        if (step == 1) {
          yield tool('ignore-denied', 'grep', {
            'path': 'nested',
            'pattern': 'actual',
            'literal': true,
          });
        }
        yield _finish;
      });
      await admit();
      await coordinator.run(_session);
      expect(
        records(SessionEventKind.toolSuccess).single.data.toString(),
        contains('actual match'),
      );
    },
  );
  for (final (ignoreName, deniedPattern) in [
    ('.gitignore', 'a.md'),
    ('.gitignore', 'b.md'),
    ('.ignore', 'a.md'),
    ('.rgignore', 'b.md'),
  ]) {
    test(
      'glob lists filenames without using a read-denied $ignoreName ($deniedPattern)',
      () async {
        final target = await Directory(p.join(root.path, 'nested')).create();
        await Directory(p.join(root.path, '.git')).create();
        final ignore = await File(p.join(target.path, ignoreName))
            .writeAsString('$deniedPattern\n');
        for (final name in ['a.md', 'b.md', 'control.md']) {
          await File(p.join(target.path, name)).writeAsString('needle\n');
        }
        final controlIgnore = ignoreName == '.ignore' ? '.rgignore' : '.ignore';
        await File(p.join(target.path, controlIgnore))
            .writeAsString('control.md\n');
        permissions.setSessionRules(_session, [
          SessionPermissionRule(
            'read',
            ignore.path,
            SessionPermissionEffect.deny,
          ),
          SessionPermissionRule(
            'read',
            p.join(target.path, 'a.md'),
            SessionPermissionEffect.deny,
          ),
        ]);
        bind((step) async* {
          if (step == 1) {
            yield tool('denied-rule-glob', 'glob', {
              'path': 'nested',
              'pattern': '',
            });
          }
          yield _finish;
        });
        await admit();
        await coordinator.run(_session);
        final result = records(SessionEventKind.toolSuccess).single.data
            .toString();
        expect(result, allOf(contains('a.md'), contains('b.md')));
        expect(result, isNot(contains('control.md')));
        expect(permissions.pending(_session), isEmpty);
      },
    );
  }
  test(
    'ordinary workspace does not lose search matches to a standalone gitignore',
    () async {
      await file('nested/note.md').create(recursive: true);
      await file('nested/note.md').writeAsString('ordinary file\n');
      await file('nested/other.md').writeAsString('ordinary file\n');
      await file('.gitignore').writeAsString('note.md\n');
      await file('.ignore').writeAsString('other.md\n');
      bind((step) async* {
        if (step == 1) {
          yield tool('ordinary', 'grep', {
            'path': 'nested',
            'pattern': 'ordinary',
            'literal': true,
          });
        }
        yield _finish;
      });
      await admit();
      await coordinator.run(_session);
      final search = records(SessionEventKind.toolSuccess).single.data
          .toString();
      expect(search, contains('note.md'));
      expect(search, isNot(contains('other.md')));
    },
  );
  for (final toolName in ['grep', 'glob']) {
    for (final confirmedRoot in [true, false]) {
      for (final marker in ['absent', 'directory', 'file']) {
        test(
          '$toolName: partial Git authority root=$confirmedRoot middle=$marker',
          () async {
            final middle = p.join(root.path, 'middle');
            final target = await Directory(p.join(middle, 'target'))
                .create(recursive: true);
            if (confirmedRoot) {
              await Directory(p.join(root.path, '.git')).create();
            }
            await File(p.join(root.path, '.gitignore'))
                .writeAsString('outer.md\n');
            final markerPath = p.join(middle, '.git');
            if (marker == 'directory') await Directory(markerPath).create();
            if (marker == 'file') {
              await File(markerPath)
                  .writeAsString('gitdir: /unopened-fixture-metadata\n');
            }
            await File(p.join(middle, '.gitignore'))
                .writeAsString('middle.md\n');
            await File(p.join(target.path, '.gitignore'))
                .writeAsString('local.md\n');
            await File(p.join(target.path, '.ignore'))
                .writeAsString('ordinary.md\n');
            for (final name in [
              'local.md',
              'outer.md',
              'middle.md',
              'ordinary.md',
              'plain.md',
            ]) {
              await File(p.join(target.path, name)).writeAsString('needle\n');
            }
            permissions.setSessionRules(_session, [
              SessionPermissionRule(
                'read',
                middle,
                SessionPermissionEffect.deny,
              ),
              SessionPermissionRule(
                'read',
                p.join(middle, '.gitignore'),
                SessionPermissionEffect.deny,
              ),
            ]);
            bind((step) async* {
              if (step == 1) {
                yield tool('partial-git', toolName, {
                  'path': 'middle/target',
                  'pattern': toolName == 'grep' ? 'needle' : '',
                  if (toolName == 'grep') 'literal': true,
                });
              }
              yield _finish;
            });
            await admit();
            await coordinator.run(_session);
            final result = records(SessionEventKind.toolSuccess).single.data
                .toString();
            expect(result, contains('plain.md'));
            expect(
              result,
              contains('outer.md'),
              reason: 'inheritance across denied middle is unknown',
            );
            expect(
              result,
              contains('middle.md'),
              reason: 'the denied parent must not supply rules',
            );
            expect(result, isNot(contains('ordinary.md')));
            expect(
              result,
              confirmedRoot
                  ? isNot(contains('local.md'))
                  : contains('local.md'),
              reason: 'only already established Git membership may activate target-local rules',
            );
            expect(lifecycle, isEmpty);
          },
        );
      }
    }
  }
}
