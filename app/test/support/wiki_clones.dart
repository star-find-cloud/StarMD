import 'dart:io';

import 'package:starmd/files/document_store.dart';
import 'package:starmd/wiki/wiki_evidence.dart';
import 'package:starmd/wiki/wiki_store.dart';
import 'package:starmd/wiki/wiki_workspace.dart';

import '../wiki_workspace_test.dart' show wikiTestGit;

Future<({WikiWorkspace ours, WikiWorkspace peer})> divergentWiki(
  DocumentStore store,
  Directory container,
) async {
  final repo = store.root;
  final private = Directory('${container.path}/private');
  final ws = WikiWorkspace(store, private);
  await wikiTestGit(repo, ['init', '-b', 'main']);
  final md = File('${repo.path}/rules.md');
  await md.writeAsString('# Rules\n\nThree turns.\n\nSECRET_UNSELECTED_BLOCK');
  await wikiTestGit(repo, ['add', 'rules.md']);
  await wikiTestGit(repo, ['commit', '-m', 'rules']);
  final paragraph = wikiParagraphs(await md.readAsString()).first;
  WikiRelation row(String claim) => WikiRelation(
    'rule',
    'Duration',
    'rules.md',
    paragraph.digest,
    claim,
    headingPath: paragraph.heading,
  );
  await ws.edit(null, row('base'));
  await wikiTestGit(repo, ['add', wikiSnapshotPath]);
  await wikiTestGit(repo, ['commit', '-m', 'base']);
  final other = Directory('${container.path}/peer');
  await wikiTestGit(container, ['clone', repo.path, other.path]);
  final peer = WikiWorkspace(DocumentStore(other, WorkspaceQueue()), private);
  await ws.edit(row('base'), row('ours'));
  await peer.edit(row('base'), row('theirs'));
  await wikiTestGit(repo, ['commit', '-am', 'ours']);
  await wikiTestGit(other, ['commit', '-am', 'theirs']);
  await wikiTestGit(repo, ['fetch', other.path, 'main']);
  await wikiTestGit(repo, ['merge', 'FETCH_HEAD'], conflict: true);
  return (ours: ws, peer: peer);
}
