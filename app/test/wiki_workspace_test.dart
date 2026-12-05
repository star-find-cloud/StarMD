import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/wiki/wiki_workspace.dart';
import 'package:starmd/wiki/wiki_store.dart';
import 'package:starmd/files/document_store.dart';

import 'wiki_history_test.dart' show rule;

Future<String> wikiTestGit(
  Directory dir,
  List<String> args, {
  bool conflict = false,
}) async {
  final run = await Process.run('git', [
    '-c',
    'user.name=Wiki',
    '-c',
    'user.email=wiki@example.invalid',
    ...args,
  ], workingDirectory: dir.path);
  expect(run.exitCode, conflict ? 1 : 0, reason: '${args.first} ${run.stderr}');
  return (run.stdout as String).trim();
}

void wikiWorkspaceTests() {
  test('two clones recover a published result after staging fails and retain both edits', () async {
    final root = await Directory.systemTemp.createTemp('wiki-git');
    addTearDown(() => root.delete(recursive: true));
    final a = await Directory(p.join(root.path, 'a')).create();
    final b = Directory(p.join(root.path, 'b'));
    final private = Directory(p.join(root.path, 'private'));
    final ws = WikiWorkspace(DocumentStore(a, WorkspaceQueue()), private);
    await wikiTestGit(a, ['init', '-b', 'main']);
    await wikiTestGit(a, ['commit', '--allow-empty', '-m', 'initial']);
    final before = rule('x', '10');
    await ws.edit(null, before);
    await wikiTestGit(a, ['add', wikiSnapshotPath]);
    await wikiTestGit(a, ['commit', '-m', 'base']);
    await wikiTestGit(root, ['clone', a.path, b.path]);
    final peer = WikiWorkspace(DocumentStore(b, WorkspaceQueue()), private);
    await ws.edit(before, rule('x', '20'));
    await wikiTestGit(a, ['commit', '-am', 'ours']);
    await peer.edit(before, rule('x', '30'));
    await peer.edit(null, rule('added', 'new'));
    await wikiTestGit(b, ['commit', '-am', 'theirs']);
    await wikiTestGit(a, ['fetch', b.path, 'main']);
    await wikiTestGit(a, ['merge', 'FETCH_HEAD'], conflict: true);
    final review = await ws.prepare();
    expect(review.plan.conflicts.keys, ['x']);
    final lock = File(p.join(a.path, '.git', 'index.lock'));
    await lock.create();
    await expectLater(
      ws.apply(review, {'x': rule('x', '25')}),
      throwsA(anything),
    );
    expect(await ws.pending, isTrue);
    expect(
      (await ws.relations()).map((r) => r.claim),
      containsAll(['25', 'new']),
    );
    expect(await wikiTestGit(a, ['ls-files', '-u']), isNotEmpty);
    await lock.delete();
    final restarted = WikiWorkspace(
      DocumentStore(a, WorkspaceQueue()),
      private,
    );
    await restarted.recover();
    await restarted.recover();
    expect(await ws.pending, isFalse);
    expect(await wikiTestGit(a, ['ls-files', '-u']), isEmpty);
    await review.cancel();
    await wikiTestGit(a, ['commit', '-m', 'resolved']);
    await wikiTestGit(b, ['pull', '--ff-only', a.path, 'main']);
    expect(
      (await peer.relations()).map((r) => r.claim),
      containsAll(['25', 'new']),
    );
  });
  test(
    'pending edit survives failed replacement and external branch change',
    () async {
      final root = await Directory.systemTemp.createTemp('wiki-fault');
      addTearDown(() => root.delete(recursive: true));
      final repo = await Directory(p.join(root.path, 'repo')).create();
      await wikiTestGit(repo, ['init', '-b', 'main']);
      await wikiTestGit(repo, ['commit', '--allow-empty', '-m', 'initial']);
      final private = Directory(p.join(root.path, 'private'));
      final broken = WikiWorkspace(
        DocumentStore(
          repo,
          WorkspaceQueue(),
          replace: (a, b) async => throw const FileSystemException('disk full'),
        ),
        private,
      );
      await expectLater(
        broken.edit(null, rule('x', 'saved')),
        throwsA(anything),
      );
      expect(await broken.pending, isTrue);
      await wikiTestGit(repo, ['switch', '-c', 'other']);
      final restarted = WikiWorkspace(
        DocumentStore(repo, WorkspaceQueue()),
        private,
      );
      await expectLater(restarted.recover(), throwsA(anything));
      expect(await restarted.relations(), isEmpty);
      await wikiTestGit(repo, ['switch', 'main']);
      await restarted.recover();
      expect((await restarted.relations()).single.claim, 'saved');
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  wikiWorkspaceTests();
}
