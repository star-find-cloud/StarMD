import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_tools.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
import 'package:starmd/ai/wiki_tools.dart';

import 'support/isolated_workspace.dart';
import 'support/wiki_clones.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('wiki tool sessions reject other tokens, bound pages, and retry proposals without writing', () async {
    final f = await IsolatedWorkspace.create();
    addTearDown(f.dispose);
    final ws = (await divergentWiki(f.store, f.container)).ours;
    final grant = WikiTools(ws, await ws.authorization(), []);
    addTearDown(grant.close);
    final tools = AiTools([], null, [], wiki: grant);
    Future<Map> call(String name, Map args) async => jsonDecode(
      await tools.execute(ModelToolCall(name, name, jsonEncode(args))),
    ) as Map;
    final prep = await call('wiki_merge_prepare', {});
    final session = prep['session'];
    expect((await call('wiki_merge_prepare', {}))['session'], session);
    expect(
      (await call('wiki_merge_conflicts', {'session': 'other'}))['status'],
      'stale_session',
    );
    for (final offset in [-1, 2, '0']) {
      expect(
        (await call('wiki_merge_conflicts', {
          'session': session,
          'offset': offset,
        }))['status'],
        'invalid_arguments',
      );
    }
    // next_offset is the field the result returns; the parameter stays offset.
    expect(
      (await call('wiki_merge_conflicts', {
        'session': session,
        'next_offset': 0,
      }))['status'],
      'invalid_arguments',
    );
    final page = await call('wiki_merge_conflicts', {'session': session});
    expect(page['ours']['evidence'], 'unavailable');
    expect(jsonEncode(page), isNot(contains('SECRET_UNSELECTED_BLOCK')));
    final args = {
      'session': session,
      'record': 'rule',
      'choice': 'ours',
      'reason': 'Preserve local claim',
    };
    for (var i = 0; i < 2; i++) {
      expect((await call('wiki_merge_propose', args))['suggested'], 1);
    }
    expect((await ws.relations()).single.claim, 'ours');
    expect(await ws.pending, isFalse);
  });
}
