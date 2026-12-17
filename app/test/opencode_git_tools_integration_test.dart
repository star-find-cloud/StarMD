import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:git2dart/git2dart.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/ai/file_tools/file_tool_execution.dart';
import 'package:starmd/ai/file_tools/opencode_file_mutation.dart';
import 'package:starmd/ai/file_tools/opencode_file_queries.dart';
import 'package:starmd/ai/file_tools/opencode_file_revert.dart';
import 'package:starmd/ai/file_tools/opencode_file_workspace.dart';
import 'package:starmd/ai/file_tools/opencode_turn_file_backup.dart';
import 'package:starmd/ai/git_tools/opencode_git_tools.dart';
import 'package:starmd/ai/session/session_runner.dart';
import 'package:starmd/ai/session/session_store.dart';
import 'package:starmd/ai/session/session_tool_permission.dart';
import 'package:starmd/ai/session/session_tool_registry.dart';
import 'package:starmd/ai/session/session_tool_runtime.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/git/repository_service.dart';

const _session = 'native-git';
const _finish = SessionModelFinish(reason: 'stop');

SessionToolCall _call(
  String id,
  String name, [
  Map<String, Object?> input = const {},
]) => SessionToolCall(id: id, name: name, input: input);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory home, root;
  late DocumentStore documents;
  late RepositoryService repository;
  late OpenCodeSessionStore sessions;
  late SessionToolPermission permissions;
  late OpenCodeFileLocks locks;
  late OpencodeTurnFileBackup journal;
  SessionRunCoordinator? coordinator;
  late List<Object> lifecycleErrors;
  late Set<String> deniedPaths;
  late bool dirtyDocuments;
  late List<String> checkoutSteps;
  SessionToolSelection? selection;

  File file(String name) => File(p.join(root.path, name));

  setUp(() async {
    home = await Directory.systemTemp.createTemp('starmd-native-git-tools-');
    root = await Directory(p.join(home.path, 'worktree')).create();
    final private = await Directory(p.join(home.path, 'private')).create();
    documents = DocumentStore(root, WorkspaceQueue());
    repository = RepositoryService(documents);
    sessions = await OpenCodeSessionStore.open(
      File(p.join(private.path, 'session.sqlite3')),
    );
    sessions.create(sessionId: _session, workspaceId: 'test');
    permissions = SessionToolPermission(
      rules: const [
        SessionPermissionRule('*', '*', SessionPermissionEffect.allow),
      ],
    );
    locks = OpenCodeFileLocks();
    lifecycleErrors = [];
    deniedPaths = {};
    checkoutSteps = [];
    dirtyDocuments = false;
    selection = null;
    coordinator = null;
    journal = await OpencodeTurnFileBackup.open(
      workspace: documents,
      privateDirectory: private,
      hasUnsavedChanges: (_) => false,
      withPaths: <T>(paths, action) =>
          locks.run(paths.map((path) => p.join(root.path, path)), action),
    );
    await repository.execute(RepositoryCommand.init);
    addTearDown(() async {
      await coordinator?.close();
      sessions.close();
      journal.close();
      await home.delete(recursive: true);
    });

    // The fixture asserts exact LF bytes after native checkout/stash restore,
    // regardless of the host's Git line-ending configuration.
    final repo = Repository.open(root.path);
    try {
      final config = repo.config;
      try {
        config['core.autocrlf'] = 'false';
      } finally {
        config.free();
      }
    } finally {
      repo.free();
    }
  });

  void bind(Stream<SessionStreamEvent> Function(int) response) {
    final workspace = OpenCodeFileWorkspace(
      documents: documents,
      permissions: permissions,
      scopeFor: (_) {
        bool canAccess(String path) => !deniedPaths.contains(path);
        return selection == null
            ? SessionToolScope.workspace(canAccess: canAccess)
            : SessionToolScope.selection(
                canAccess: canAccess,
                current: () => selection,
              );
      },
    );
    final mutations = OpenCodeFileMutations(
      workspace: workspace,
      execution: FileToolExecution(sessions, journal),
      locks: locks,
    );
    final git = OpenCodeGitTools(
      workspace: workspace,
      hasUnsavedDocuments: () => dirtyDocuments,
      coordinateCheckout: (checkout) async {
        checkoutSteps.add('before');
        try {
          await checkout();
        } finally {
          checkoutSteps.add('after');
        }
      },
    );
    final runtime = SessionToolRuntime(
      registry: SessionToolRegistry([
        ...openCodeFileQueries(workspace, sessions: sessions),
        ...mutations.tools,
        ...git.tools,
      ]),
      permissions: permissions,
      accessFor: (_, _) =>
          throw StateError('Tool resolves its actual resources'),
    );
    var step = 0;
    final runner = OpenCodeSessionRunner(
      sessions,
      stream: (_) => response(++step),
      select: (id) => runtime.select(
        const SessionRunnerSelection(
          agent: 'build',
          model: SessionModelRef(providerId: 'local', id: 'fixture'),
          system: [],
        ),
        sessionId: id,
      ),
      retryWait: (_) async {},
    );
    coordinator = SessionRunCoordinator(
      sessions,
      drain: runner.drain,
      reportLifecycleFailure: (error, _) => lifecycleErrors.add(error),
    );
  }

  Future<void> seed(Map<String, String> content) async {
    for (final entry in content.entries) {
      await file(entry.key).parent.create(recursive: true);
      await file(entry.key).writeAsString(entry.value);
      await repository.execute(RepositoryCommand.stage, path: entry.key);
    }
    await repository.execute(
      RepositoryCommand.commit,
      name: 'Fixture',
      email: 'fixture@example.invalid',
      message: 'seed',
    );
  }

  Future<String> addOtherBranch(Map<String, String> content) async {
    final from = await repository.branchCatalog();
    await repository.createAndSwitchBranch('other', from);
    await seed(content);
    final current = await repository.branchCatalog();
    await repository.switchBranch(
      current.branches.singleWhere((b) => b.name == from.branch),
      current,
    );
    return from.branch;
  }

  Future<SessionAdmission> run() async {
    final turn = await sessions.prompt(
      sessionId: _session,
      resume: false,
      prepare: (_) => {'text': 'work'},
    );
    await coordinator!.run(_session);
    expect(lifecycleErrors, isEmpty);
    return turn;
  }

  Map<String, Object?> result(String id) {
    final event = sessions
        .events(_session)
        .where(
          (event) =>
              event.kind == SessionEventKind.toolSuccess &&
              event.data['id'] == id,
        )
        .single;
    final blocks = event.data['content'] as List;
    final text = (blocks.single as Map)['text'] as String;
    return (jsonDecode(text) as Map).cast<String, Object?>();
  }

  Iterable<SessionEvent> failures() => sessions
      .events(_session)
      .where((event) => event.kind == SessionEventKind.toolFailed);

  Future<SessionToolPermissionPrompt> expectPermission(
    String call,
    String action,
    List<String> expected,
  ) async {
    final waiting = Stopwatch()..start();
    while (permissions.pending(_session).isEmpty &&
        waiting.elapsed < const Duration(seconds: 5)) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    final pending = permissions.pending(_session);
    expect(pending, hasLength(1), reason: '$call: $action');
    final prompt = pending.single;
    expect(prompt.request.callId, call);
    expect(prompt.request.action, action);
    expect(prompt.request.resources, unorderedEquals(expected));
    expect(
      prompt.request.targets.map((target) => target.path),
      unorderedEquals(expected),
    );
    return prompt;
  }

  String contentsAt(String name, {required bool index}) {
    final repo = Repository.open(root.path);
    try {
      if (index) {
        final staging = repo.index;
        try {
          final blob = Blob.lookup(repo: repo, oid: staging[name].oid);
          try {
            return blob.content;
          } finally {
            blob.free();
          }
        } finally {
          staging.free();
        }
      }
      final head = repo.headCommit;
      try {
        final tree = head.tree;
        try {
          final entry = tree[name];
          final blob = Blob.lookup(repo: repo, oid: entry.oid);
          try {
            return blob.content;
          } finally {
            blob.free();
          }
        } finally {
          tree.free();
        }
      } finally {
        head.free();
      }
    } finally {
      repo.free();
    }
  }

  test(
    'Agent commits staged A and keeps saved B unstaged, without Git CLI',
    () async {
      await seed({'note.md': 'baseline\n'});
      await file('note.md').writeAsString('stage-A\n');
      bind((step) async* {
        if (step == 1) yield _call('stage', 'git_stage', {'path': 'note.md'});
        if (step == 2) {
          await file('note.md').writeAsString('worktree-B\n');
          yield _call('diff', 'git_diff', {'path': 'note.md'});
        }
        if (step == 3) {
          yield _call('commit', 'git_commit', {
            'name': 'Fixture',
            'email': 'fixture@example.invalid',
            'message': 'commit A',
          });
        }
        if (step == 4) yield _call('stage-B', 'git_stage', {'path': 'note.md'});
        if (step == 5) {
          yield _call('unstage-B', 'git_unstage', {'path': 'note.md'});
        }
        if (step == 6) yield _call('status', 'git_status');
        yield _finish;
      });
      await run();
      expect(failures(), isEmpty);
      expect(result('stage'), {
        'path': 'note.md',
        'staged': true,
        'unstaged': false,
      });
      expect((result('diff')['index'] as Map)['text'], contains('+stage-A'));
      expect(
        (result('diff')['worktree'] as Map)['text'],
        contains('+worktree-B'),
      );
      expect(result('commit')['paths'], ['note.md']);
      expect(result('unstage-B'), {
        'path': 'note.md',
        'staged': false,
        'unstaged': true,
      });
      expect(result('status')['staged'], isEmpty);
      expect(result('status')['unstaged'], ['note.md']);
      expect(contentsAt('note.md', index: false), 'stage-A\n');
      expect(contentsAt('note.md', index: true), 'stage-A\n');
      expect(await file('note.md').readAsString(), 'worktree-B\n');
      expect(permissions.pending(_session), isEmpty);
    },
  );

  test(
    'Explicit denied diff path cannot leak contents or mutate Index',
    () async {
      await seed({'allowed.md': 'initial\n', 'private.md': 'initial\n'});
      await file('allowed.md').writeAsString('visible text\n');
      await file('private.md').writeAsString('hidden payload\n');
      permissions.setSessionRules(_session, [
        SessionPermissionRule(
          'read',
          file('private.md').path,
          SessionPermissionEffect.deny,
        ),
        SessionPermissionRule(
          'git_stage',
          file('private.md').path,
          SessionPermissionEffect.deny,
        ),
      ]);
      bind((step) async* {
        if (step == 1) yield _call('diff', 'git_diff', {'section': 'worktree'});
        if (step == 2) {
          yield _call('blocked', 'git_stage', {'path': 'private.md'});
        }
        yield _finish;
      });
      await run();
      final patch = (result('diff')['worktree'] as Map)['text'] as String;
      expect(patch, contains('visible text'));
      expect(
        patch,
        isNot(anyOf(contains('private.md'), contains('hidden payload'))),
      );
      expect(
        failures().single.data.toString(),
        contains('permission.rejected'),
      );
      final snapshot = await repository.execute(RepositoryCommand.status);
      expect(snapshot.staged, isEmpty);
      expect(contentsAt('private.md', index: true), 'initial\n');
      expect(await file('private.md').readAsString(), 'hidden payload\n');
    },
  );

  test(
    'Status asks once for the root and eligible paths before returning names',
    () async {
      const staged = 'index.md';
      const both = 'both.md';
      const working = 'worktree.md';
      const denied = 'denied.md';
      await seed({
        for (final path in [staged, both, working, denied]) path: 'base\n',
      });
      for (final path in [staged, both, denied]) {
        await file(path).writeAsString('staged\n');
        await repository.execute(RepositoryCommand.stage, path: path);
      }
      for (final path in [both, working, denied]) {
        await file(path).writeAsString('worktree\n');
      }
      permissions.setSessionRules(_session, [
        SessionPermissionRule(
          'git_status',
          file(both).path,
          SessionPermissionEffect.ask,
        ),
        SessionPermissionRule(
          'git_status',
          file(denied).path,
          SessionPermissionEffect.deny,
        ),
      ]);
      bind((step) async* {
        if (step == 1) yield _call('approve-status', 'git_status');
        if (step == 2) yield _call('decline-status', 'git_status');
        yield _finish;
      });

      final running = run();
      final paths = [
        root.path,
        ...[staged, both, working].map((path) => file(path).path),
      ];
      final approval = await expectPermission(
        'approve-status',
        'git_status',
        paths,
      );
      Iterable<Object?> successes() => sessions
          .events(_session)
          .where((event) => event.kind == SessionEventKind.toolSuccess)
          .map((event) => event.data['id']);
      expect(successes(), isEmpty);
      expect(
        permissions.reply(approval.id, SessionPermissionReply.once),
        isTrue,
      );

      // A one-time decision does not authorize a later status call.
      final decline = await expectPermission(
        'decline-status',
        'git_status',
        paths,
      );
      expect(successes(), ['approve-status']);
      const feedback = 'Keep the Git status private.';
      expect(
        permissions.reply(
          decline.id,
          SessionPermissionReply.reject,
          feedback: feedback,
        ),
        isTrue,
      );
      await running.timeout(const Duration(seconds: 5));
      final status = result('approve-status');
      expect(status['staged'], unorderedEquals([staged, both]));
      expect(status['unstaged'], unorderedEquals([both, working]));
      expect(successes(), ['approve-status']);
      final failure = failures().single.data;
      expect(failure['id'], 'decline-status');
      expect(failure['error'], containsPair('type', 'permission.rejected'));
      expect(failure['error'], containsPair('message', feedback));
      expect(permissions.pending(_session), isEmpty);
    },
  );

  test('Split diff asks only for its own Git and read paths; full diff asks for both', () async {
    const staged = 'index-only.md';
    const working = 'worktree-only.md';
    const deniedGit = 'hidden-index.md';
    const deniedRead = 'hidden-worktree.md';
    await seed({
      for (final path in [staged, working, deniedGit, deniedRead])
        path: 'base\n',
    });
    await file(staged).writeAsString('visible index\n');
    await file(deniedGit).writeAsString('private index\n');
    for (final path in [staged, deniedGit]) {
      await repository.execute(RepositoryCommand.stage, path: path);
    }
    await file(working).writeAsString('visible worktree\n');
    await file(deniedRead).writeAsString('private worktree\n');
    permissions.setSessionRules(_session, [
      for (final action in ['git_diff', 'read'])
        for (final path in [staged, working])
          SessionPermissionRule(
            action,
            file(path).path,
            SessionPermissionEffect.ask,
          ),
      SessionPermissionRule(
        'git_diff',
        file(deniedGit).path,
        SessionPermissionEffect.deny,
      ),
      SessionPermissionRule(
        'read',
        file(deniedRead).path,
        SessionPermissionEffect.deny,
      ),
    ]);
    bind((step) async* {
      if (step == 1) {
        yield _call('index-only', 'git_diff', {'section': 'index'});
      }
      if (step == 2) {
        yield _call('worktree-only', 'git_diff', {'section': 'worktree'});
      }
      if (step == 3) yield _call('full', 'git_diff');
      yield _finish;
    });

    final running = run();
    for (final (call, names) in [
      ('index-only', [staged]),
      ('worktree-only', [working]),
      ('full', [staged, working]),
    ]) {
      final paths = [for (final name in names) file(name).path];
      for (final action in ['git_diff', 'read']) {
        final prompt = await expectPermission(call, action, [
          if (action == 'git_diff') root.path,
          ...paths,
        ]);
        expect(
          permissions.reply(prompt.id, SessionPermissionReply.once),
          isTrue,
        );
      }
    }
    await running.timeout(const Duration(seconds: 5));
    expect(failures(), isEmpty);
    expect(permissions.pending(_session), isEmpty);
    expect(result('index-only').keys, ['index']);
    expect(result('worktree-only').keys, ['worktree']);
    expect(
      (result('index-only')['index'] as Map)['text'],
      contains('+visible index'),
    );
    expect(
      (result('worktree-only')['worktree'] as Map)['text'],
      contains('+visible worktree'),
    );
    final full = result('full');
    final index = (full['index'] as Map)['text'] as String;
    final worktree = (full['worktree'] as Map)['text'] as String;
    expect(index, contains('+visible index'));
    expect(worktree, contains('+visible worktree'));
    for (final name in [
      deniedGit,
      deniedRead,
      'private index',
      'private worktree',
    ]) {
      expect(index, isNot(contains(name)));
      expect(worktree, isNot(contains(name)));
    }
  });

  test('Checkout obeys editor guard and retains staged, unstaged and untracked work', () async {
    await seed({'mixed.md': 'baseline\n'});
    final from = await addOtherBranch({'other.md': 'on other\n'});

    await file('mixed.md').writeAsString('A\n');
    await repository.execute(RepositoryCommand.stage, path: 'mixed.md');
    await file('mixed.md').writeAsString('B\n');
    await file('untracked.txt').writeAsString('keep\n');
    dirtyDocuments = true;
    bind((step) async* {
      if (step == 1) {
        yield _call('unsaved', 'git_switch_branch', {'branch': 'other'});
      }
      if (step == 2) {
        expect((await repository.branchCatalog()).branch, from);
        expect(await file('other.md').exists(), false);
        dirtyDocuments = false;
        yield _call('switch', 'git_switch_branch', {'branch': 'other'});
      }
      if (step == 3) yield _call('branches', 'git_branches');
      if (step == 4) {
        yield _call('create', 'git_create_branch', {'branch': 'feature/new'});
      }
      yield _finish;
    });
    await run();
    expect(failures().single.data.toString(), contains('unsavedDocuments'));
    expect(result('switch')['branch'], 'other');
    expect(result('branches')['branch'], 'other');
    expect(result('create')['branch'], 'feature/new');
    expect(checkoutSteps, [
      'before',
      'after',
      'before',
      'after',
      'before',
      'after',
    ]);
    expect(contentsAt('mixed.md', index: true), 'A\n');
    expect(contentsAt('mixed.md', index: false), 'baseline\n');
    expect(await file('mixed.md').readAsString(), 'B\n');
    expect(await file('untracked.txt').readAsString(), 'keep\n');
    expect(await file('other.md').readAsString(), 'on other\n');
  });

  test(
    'Repository visibility does not authorize denied commit or checkout paths',
    () async {
      await seed({'held.md': 'baseline\n'});
      final from = await addOtherBranch({'protected.md': 'other\n'});
      await file('held.md').writeAsString('already staged\n');
      await repository.execute(RepositoryCommand.stage, path: 'held.md');
      deniedPaths.addAll([file('held.md').path, file('protected.md').path]);
      final before = _gitState(root);
      bind((step) async* {
        if (step == 1) {
          yield _call('commit', 'git_commit', {
            'message': 'must not commit',
            'name': 'Fixture',
            'email': 'fixture@example.invalid',
          });
        }
        if (step == 2) {
          deniedPaths.remove(file('held.md').path);
          yield _call('switch', 'git_switch_branch', {'branch': 'other'});
        }
        yield _finish;
      });
      await run();
      expect(failures().map((event) => event.data['id']), ['commit', 'switch']);
      expect(
        failures().map((event) => (event.data['error']! as Map)['type']),
        everyElement('permission.rejected'),
      );
      expect(_gitState(root), before);
      expect((await repository.branchCatalog()).branch, from);
      expect(await file('protected.md').exists(), false);
      expect(checkoutSteps, isEmpty);
    },
  );

  test('An ordinary tool failure preserves the stash OID and actual switched branch', () async {
    await seed({'note.md': 'base\n'});
    await addOtherBranch({'collision.txt': 'tracked on other\n'});
    await file('collision.txt').writeAsString('local untracked\n');
    bind((step) async* {
      if (step == 1) {
        yield _call('switch', 'git_switch_branch', {'branch': 'other'});
      }
      if (step == 2) yield _call('branches', 'git_branches');
      yield _finish;
    });
    await run();
    final recovery = failures().single.data;
    expect((recovery['error']! as Map)['type'], 'branchStashRetained');
    final oid = (recovery['metadata']! as Map)['stashOid'];
    expect(oid, matches(RegExp(r'^[0-9a-f]{40}$')));
    expect(_gitState(root)['stashes'], [oid]);
    expect(result('branches')['branch'], 'other');
    expect(await file('collision.txt').readAsString(), 'tracked on other\n');
    expect(checkoutSteps, ['before', 'after']);
  });

  test(
    'Diff uses the ordinary file-read decision before returning text',
    () async {
      await seed({'note.md': 'baseline\n'});
      await file('note.md').writeAsString('fixture change\n');
      permissions.setSessionRules(_session, [
        SessionPermissionRule(
          'read',
          file('note.md').path,
          SessionPermissionEffect.ask,
        ),
      ]);
      bind((step) async* {
        if (step == 1) yield _call('review', 'git_diff');
        yield _finish;
      });
      final running = run();
      final waiting = Stopwatch()..start();
      while (permissions.pending(_session).isEmpty &&
          waiting.elapsed < const Duration(seconds: 5)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final request = permissions.pending(_session).single;
      expect(request.request.action, 'read');
      expect(request.request.targets.map((target) => target.path), [
        file('note.md').path,
      ]);
      expect(
        permissions.reply(
          request.id,
          SessionPermissionReply.reject,
          feedback: 'Keep this patch private.',
        ),
        isTrue,
      );
      await running;
      expect(
        failures().single.data.toString(),
        isNot(contains('fixture change')),
      );
      expect(permissions.pending(_session), isEmpty);
    },
  );

  test(
    'Case-insensitive Index reports and diffs the saved Git spelling',
    () async {
      final repo = Repository.open(root.path);
      final config = repo.config;
      try {
        config['core.ignorecase'] = 'true';
      } finally {
        config.free();
        repo.free();
      }
      await seed({'Note.md': 'original\n'});
      await file('Note.md').writeAsString('updated\n');
      bind((step) async* {
        if (step == 1) yield _call('stage', 'git_stage', {'path': 'note.md'});
        if (step == 2) yield _call('diff', 'git_diff', {'path': 'NOTE.md'});
        yield _finish;
      });
      await run();
      expect(failures(), isEmpty);
      expect(result('stage')['staged'], isTrue);
      expect(result('stage')['unstaged'], isFalse);
      expect((result('diff')['index'] as Map)['text'], contains('+updated'));
      expect(contentsAt('Note.md', index: true), 'updated\n');
    },
  );

  test(
    'A configured ask uses only one ordinary permission for the concrete Index',
    () async {
      await seed({'note.md': 'baseline\n'});
      await file('note.md').writeAsString('staged\n');
      await repository.execute(RepositoryCommand.stage, path: 'note.md');
      permissions.setSessionRules(_session, const [
        SessionPermissionRule('git_commit', '*', SessionPermissionEffect.ask),
      ]);
      bind((step) async* {
        if (step == 1) {
          yield _call('commit', 'git_commit', {
            'message': 'normal permission',
            'name': 'Fixture',
            'email': 'fixture@example.invalid',
          });
        }
        yield _finish;
      });
      final running = run();
      final waiting = Stopwatch()..start();
      while (permissions.pending(_session).isEmpty &&
          waiting.elapsed < const Duration(seconds: 5)) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final permission = permissions.pending(_session).single;
      expect(permission.request.action, 'git_commit');
      expect(permission.request.targets.map((target) => target.path), [
        root.path,
        file('note.md').path,
      ]);
      expect(
        permissions.reply(permission.id, SessionPermissionReply.once),
        isTrue,
      );
      await running.timeout(const Duration(seconds: 5));
      expect(result('commit')['paths'], ['note.md']);
      expect(contentsAt('note.md', index: false), 'staged\n');
      expect(permissions.pending(_session), isEmpty);
    },
  );

  test(
    'Real write, stage and commit stay independent from file-only chat rewind',
    () async {
      await seed({'note.md': 'baseline\n', 'other.txt': 'stable\n'});
      await file('other.txt').writeAsString('previous stash\n');
      final native = Repository.open(root.path);
      final author = Signature.create(
        name: 'Fixture',
        email: 'fixture@example.invalid',
      );
      final head = native.head;
      try {
        Stash.create(
          repo: native,
          stasher: author,
          message: 'previous stash',
        ).free();
        Reference.create(
          repo: native,
          name: 'refs/remotes/fixture/main',
          target: head.target,
        ).free();
      } finally {
        head.free();
        author.free();
        native.free();
      }
      await file('other.txt').writeAsString('outside file\n');
      bind((step) async* {
        if (step == 1) {
          yield _call('write', 'write', {
            'path': 'note.md',
            'content': 'from agent\n',
          });
        }
        if (step == 2) yield _call('stage', 'git_stage', {'path': 'note.md'});
        if (step == 3) {
          yield _call('commit', 'git_commit', {
            'name': 'Fixture',
            'email': 'fixture@example.invalid',
            'message': 'stage in same turn',
          });
        }
        if (step == 4) {
          yield _call('other', 'grep', {'pattern': 'outside file'});
        }
        yield _finish;
      });
      final turn = await run();
      expect(failures(), isEmpty);
      expect(result('commit')['paths'], ['note.md']);
      final before = _gitState(root);
      final rewind = OpenCodeFileRevert(sessions, journal);
      final report = await rewind.stage(_session, turn.id);
      expect(report.failures, isEmpty);
      expect(report.restored, ['note.md']);
      expect(await file('note.md').readAsString(), 'baseline\n');
      expect(await file('other.txt').readAsString(), 'outside file\n');
      expect(_gitState(root), before);
      rewind.commit(_session);
      expect(_gitState(root), before);
      expect(contentsAt('note.md', index: false), 'from agent\n');
      expect(contentsAt('note.md', index: true), 'from agent\n');
    },
  );
}

/// The Git oracle is independent of the model tool outputs and uses libgit2
/// directly. We don't start a Git process or write a real user repository.
Map<String, Object?> _gitState(Directory root) {
  final repo = Repository.open(root.path);
  final head = repo.head;
  final index = repo.index;
  try {
    return {
      'head': head.target.sha,
      'branch': head.name,
      'index': {for (final entry in index) entry.path: entry.oid.sha},
      'stashes': [for (final stash in repo.stashes) stash.oid.sha],
      'refs': {
        for (final name in repo.references) name: _reference(repo, name),
      },
    };
  } finally {
    index.free();
    head.free();
    repo.free();
  }
}

String _reference(Repository repo, String name) {
  final ref = Reference.lookup(repo: repo, name: name);
  try {
    return ref.target.sha;
  } finally {
    ref.free();
  }
}
