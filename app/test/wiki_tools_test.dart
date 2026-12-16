import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/wiki_tools.dart';

import 'support/isolated_workspace.dart';
import 'support/wiki_clones.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('wiki tool sessions reject other tokens, bound pages, and retry proposals without writing', () async {
    final f = await IsolatedWorkspace.create();
    addTearDown(f.dispose);
    final ws = (await divergentWiki(f.store, f.container)).ours;
    final grant = WikiTools(ws, await ws.authorization());
    addTearDown(grant.close);
    final prep = await grant.prepare();
    final session = prep['session'] as String;
    expect((await grant.prepare())['session'], session);
    Future<Never> noEvidence(String path) async {
      throw StateError('Invalid session/offset must not read files');
    }

    expect(
      (await grant.conflicts('other', 0, noEvidence))['status'],
      'stale_session',
    );
    expect(
      (await grant.conflicts(session, 2, noEvidence))['status'],
      'invalid_arguments',
    );
    final page = await grant.conflicts(session, 0, (_) async => null);
    expect((page['ours'] as Map)['evidence'], 'unavailable');
    expect(jsonEncode(page), isNot(contains('SECRET_UNSELECTED_BLOCK')));
    final args = {
      'session': session,
      'record': 'rule',
      'choice': 'ours',
      'reason': 'Preserve local claim',
    };
    for (var i = 0; i < 2; i++) {
      expect((await grant.suggest(args))['suggested'], 1);
    }
    expect((await ws.relations()).single.claim, 'ours');
    expect(await ws.pending, isFalse);
  });
}
