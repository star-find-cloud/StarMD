import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/files/document_store.dart';
import 'package:starmd/wiki/wiki_store.dart';
import 'package:starmd/wiki/wiki_workspace.dart';

import 'wiki_history_test.dart' show rule;
import 'wiki_workspace_test.dart' show wikiTestGit;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('first Wiki edit on unborn branch, followed by fast-forward deletion and recreation', () async {
    final root = await Directory.systemTemp.createTemp('wiki-forward');
    addTearDown(() => root.delete(recursive: true));
    final local = await Directory(p.join(root.path, 'local')).create();
    final peer = Directory(p.join(root.path, 'peer'));
    WikiWorkspace workspace(Directory repo) => WikiWorkspace(
      DocumentStore(repo, WorkspaceQueue()),
      Directory(p.join(root.path, 'private')),
    );
    final a = workspace(local), b = workspace(peer);
    await wikiTestGit(local, ['init', '-b', 'main']);
    await a.edit(null, rule('new', 'first'));
    await wikiTestGit(local, ['add', wikiSnapshotPath]);
    await wikiTestGit(local, ['commit', '-m', 'first']);
    await wikiTestGit(root, ['clone', local.path, peer.path]);
    expect((await b.relations()).single.claim, 'first');
    await wikiTestGit(local, ['rm', '--', wikiSnapshotPath]);
    await wikiTestGit(local, ['commit', '-m', 'delete library']);
    await wikiTestGit(peer, ['pull', '--ff-only', local.path, 'main']);
    expect(await b.relations(), isEmpty);
    await a.edit(null, rule('other', 'new library'));
    await wikiTestGit(local, ['add', wikiSnapshotPath]);
    await wikiTestGit(local, ['commit', '-m', 'new library']);
    await wikiTestGit(peer, ['pull', '--ff-only', local.path, 'main']);
    expect((await b.relations()).single.id, 'other');
    expect(await wikiTestGit(peer, ['status', '--porcelain']), isEmpty);
  });
}
