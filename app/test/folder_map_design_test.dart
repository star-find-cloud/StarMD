import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_request_service.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/l10n/strings.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';

import 'support/isolated_workspace.dart';
import 'support/model_server.dart';

class _LocalHttp extends HttpOverrides {}

const _prompt = '新增 夜林城 地图设计，关联敌怪，幽狼';
const _rules = 'doc/地图设计.md', _enemies = 'doc/敌怪.md';
const _anchor = '待补地图';
const _map = '# 地图设计\n地形=月栎双环坡\n$_anchor';
const _wolf = '# 敌怪\n幽狼=兽谱-W719\n灰狼=兽谱-G001';
const _marker = '接下来是敌怪文档。<｜｜DSML｜｜invoke name="read_markdown">';

/// Joins real serialized tool results to the corresponding provider calls.
/// The replay cannot derive a source value from a manifest or an unpaired item.
Map<String, String> _pages(List messages) {
  final calls = <String, String>{};
  final pages = <String, String>{};
  for (final message in messages) {
    for (final call in message['tool_calls'] as List? ?? []) {
      final fn = call['function'];
      if (fn['name'] == 'read_markdown') {
        calls[call['id'] as String] =
            jsonDecode(fn['arguments'] as String)['path'] as String;
      }
    }
    if (message['role'] != 'tool') continue;
    final result = jsonDecode(message['content'] as String);
    final path = calls[message['tool_call_id']];
    if (path != null &&
        path == result['path'] &&
        result['status'] == 'ok' &&
        result['offset_utf16'] == 0 &&
        result['next_offset_utf16'] == -1) {
      pages[path] = result['content'] as String;
    }
  }
  return pages;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ModelServer server;
  late IsolatedWorkspace fixture;
  late ModelRegistry registry;
  late ModelConfig model;
  late ChatSession chat;
  late AiRequestService service;
  late Map<String, LiveDocumentController> controllers;
  late HttpOverrides? prior;
  late String expectedRules, expectedTerrain;
  var repeatProposal = false;

  setUp(() async {
    expectedRules = _map;
    expectedTerrain = '月栎双环坡';
    repeatProposal = false;
    prior = HttpOverrides.current;
    HttpOverrides.global = _LocalHttp();
    server = await ModelServer.create();
    fixture = await IsolatedWorkspace.create();
    await fixture.store.createDirectory('doc');
    for (final entry in {_rules: _map, _enemies: _wolf}.entries) {
      await fixture.store.import(entry.key, utf8.encode(entry.value));
    }
    registry = ModelRegistry(
      PreferencesStore(File('${fixture.container.path}/prefs.json')),
    );
    await registry.load();
    model = ModelConfig(
      id: ModelConfig.newId(),
      provider: ModelProvider.deepseek,
      name: 'DeepSeek',
      model: 'deepseek-flash',
      endpoint: server.endpoint,
      protocol: ModelProtocol.chatCompletions,
    );
    await registry.put(model);
    await registry.authorize(model, 'synthetic-key', remember: false);
    controllers = {};
    service = AiRequestService(
      models: registry,
      currentStore: () => fixture.store,
      document: (path) async =>
          controllers[path] ??= await LiveDocumentController.create(
            SourceTextController(await fixture.store.open(path)),
          ),
      transport: ModelHttpTransport(clientFactory: server.client),
    );
    chat = ChatSession(fixture.store.root.absolute.path)
      ..updateIndex([_rules, _enemies])
      ..chooseFolder('doc')
      ..draft.text = _prompt;
  });

  tearDown(() async {
    chat.dispose();
    for (final controller in controllers.values) {
      final source = controller.source;
      controller.dispose();
      source.dispose();
      source.session.dispose();
    }
    registry.dispose();
    await server.close();
    await fixture.dispose();
    HttpOverrides.global = prior;
  });

  void reply(HttpResponse response, String text) {
    writeChatDelta(response, text);
    finishChatSse(response);
  }

  void tool(HttpResponse response, String name, Map<String, Object> arguments) {
    writeChatToolFragment(response, {
      'index': 0,
      'id': 'step-${server.bodies.length}',
      'type': 'function',
      'function': {'name': name, 'arguments': jsonEncode(arguments)},
    });
    finishChatSse(response, tools: true);
  }

  // Model emulation only. The two identifiers and proposed edit come from
  // the received tool output, and the actual app owns review and retry state.
  void design(HttpResponse response, Map body) {
    final messages = body['messages'] as List;
    final pages = _pages(messages);
    if (body['tools'] == null) {
      reply(response, '证据不足，未生成设计。');
      return;
    }
    for (final path in [_rules, _enemies]) {
      if (!pages.containsKey(path)) {
        tool(response, 'read_markdown', {'path': path, 'offset': 0});
        return;
      }
    }
    String? lookup(String path, String key) => pages[path]!
        .split('\n')
        .where((line) => line.startsWith('$key='))
        .firstOrNull
        ?.substring(key.length + 1);
    final terrain = lookup(_rules, '地形'), enemy = lookup(_enemies, '幽狼');
    if (terrain == null || enemy == null) {
      reply(response, '缺少地形规则或幽狼条目。');
      return;
    }
    final plan = '夜林城：在$terrain的内圈布置幽狼（$enemy），外圈保留撤退道路。';
    final destinations = [
      for (final line in pages[_rules]!.split('\n'))
        if (line.startsWith('候选地图文件=')) line.substring('候选地图文件='.length),
    ];
    if (destinations.length > 1) {
      reply(response, '$plan\n请选择写入文件：${destinations.join(' 或 ')}。');
      return;
    }
    final statuses = [
      for (final m in messages)
        if (m['role'] == 'tool') jsonDecode(m['content'] as String)['status'],
    ];
    if (statuses.contains('queued_for_review') &&
        (!repeatProposal || statuses.contains('proposal_already_queued'))) {
      reply(response, '$plan\n依据：$_rules、$_enemies。');
    } else {
      tool(response, 'propose_markdown_edit', {
        'path': _rules,
        'edits': [
          {'old_text': pages[_rules]!.split('\n').last, 'new_text': plan},
        ],
      });
    }
  }

  void verifyPackets() {
    final first = server.bodies.first;
    expect(first['model'], 'deepseek-flash');
    final user = (first['messages'] as List).last['content'] as String;
    final parts = user.split('\n\nAuthorized context (JSON data):\n');
    expect(parts.first, _prompt);
    expect(jsonDecode(parts.last)['workspace_folder'], {
      'path': 'doc',
      'files': containsAll([_rules, _enemies]),
    });
    expect(user, isNot(contains('兽谱-W719')));
    expect(user, isNot(contains('月栎双环坡')));
    for (final body in server.bodies) {
      expect(jsonEncode(body['messages']), isNot(contains('DSML')));
    }
  }

  Future<void> verifyReview() async {
    final last = chat.turns.last;
    expect(last.state, ChatTurnState.complete, reason: last.error?.name);
    expect(last.response, contains(expectedTerrain));
    expect(last.response, contains('兽谱-W719'));
    expect(last.response, isNot(contains('兽谱-G001')));
    expect(last.response, contains(_rules));
    expect(last.response, contains(_enemies));
    expect(_pages(server.bodies.last['messages'] as List), {
      _rules: expectedRules,
      _enemies: _wolf,
    });
    expect(chat.allowsReview(last, service), isTrue);
    expect(
      chat.turns.expand((turn) => turn.reply?.proposals ?? const []).length,
      1,
    );
    final proposal = last.reply!.proposals.single;
    expect(proposal.applied, isFalse);
    expect(proposal.snapshot.path, _rules);
    expect(proposal.edits.single.before, _anchor);
    expect(proposal.result, contains('夜林城：在$expectedTerrain的内圈布置幽狼（兽谱-W719）'));
    for (final entry in {_rules: _map, _enemies: _wolf}.entries) {
      expect(
        controllers[entry.key]!.source.session.text,
        entry.key == _rules ? expectedRules : entry.value,
      );
      expect(
        await (await fixture.store.resolve(entry.key)).readAsBytes(),
        utf8.encode(entry.value),
      );
    }
  }

  for (final leaks in [
    <int>{},
    {2},
  ]) {
    test(
      'AND-AI-04 design and single diff review after malformed rounds $leaks',
      () async {
        server.handler = (req) async {
          startModelSse(req.response);
          if (leaks.contains(server.bodies.length)) {
            reply(req.response, _marker);
          } else {
            design(req.response, server.bodies.last);
          }
        };
        await chat.send(model, service);
        verifyPackets();
        await verifyReview();
        expect(server.bodies.length, 4 + leaks.length);
      },
    );
  }

  test('AND-AI-04 a second malformed round after a repair ends with a plain answer', () async {
    // AG03 allows one automatic correction. A later leak disables tools at
    // once instead of paying for a second full-context retry.
    const leaks = {1, 3};
    server.handler = (req) async {
      startModelSse(req.response);
      if (leaks.contains(server.bodies.length)) {
        reply(req.response, _marker);
      } else {
        design(req.response, server.bodies.last);
      }
    };
    await chat.send(model, service);
    final turn = chat.turns.single;
    expect(turn.state, ChatTurnState.complete, reason: turn.error?.name);
    expect(turn.response, contains('证据不足'));
    expect(turn.reply!.proposals, isEmpty);
    verifyPackets();
    expect(server.bodies.length, 4);
    expect(server.bodies.last.containsKey('tools'), isFalse);
    expect(_pages(server.bodies.last['messages'] as List), {_rules: _map});
  });

  test(
    'AND-AI-05 repeated native and legacy edits leave one review per target',
    () async {
      const mapEdit = {'old_text': _anchor, 'new_text': '夜林城'};
      const wolfEdit = {
        'old_text': '幽狼=兽谱-W719',
        'new_text': '幽狼=兽谱-W719（夜林城）',
      };
      server.handler = (req) async {
        startModelSse(req.response);
        final round = server.bodies.length;
        if (round <= 2) {
          tool(req.response, 'read_markdown', {
            'path': round == 1 ? _rules : _enemies,
          });
        } else if (round <= 4) {
          tool(req.response, 'propose_markdown_edit', {
            'path': _rules,
            'edits': [mapEdit],
          });
        } else {
          final block = jsonEncode({
            'version': 1,
            'edits': [
              {'path': _rules, ...mapEdit},
              {'path': _enemies, ...wolfEdit},
            ],
          });
          reply(
            req.response,
            '```starmd-edit\n$block\n```\n```starmd-edit\n$block\n```',
          );
        }
      };
      await chat.send(model, service);
      final turn = chat.turns.single;
      expect(turn.state, ChatTurnState.complete);
      expect(server.bodies, hasLength(5));
      expect(_pages(server.bodies.last['messages'] as List), {
        _rules: _map,
        _enemies: _wolf,
      });
      final results = [
        for (final m in server.bodies.last['messages'] as List)
          if (m['role'] == 'tool') jsonDecode(m['content'] as String)['status'],
      ];
      expect(results, [
        'ok',
        'ok',
        'queued_for_review',
        'proposal_already_queued',
      ]);
      expect(turn.reply!.proposalError, isNull);
      final proposals = turn.reply!.proposals;
      expect(proposals.map((p) => p.snapshot.path), [_rules, _enemies]);
      expect(proposals.map((p) => p.edits.length), [1, 1]);
      expect(controllers[_rules]!.source.text, _map);
      expect(controllers[_enemies]!.source.text, _wolf);
    },
  );

  test(
    'AND-AI-04 can present two documented destinations before choosing a file',
    () async {
      const first = 'doc/主线地图.md', second = 'doc/支线地图.md';
      final mapWithChoices = '$_map\n候选地图文件=$first\n候选地图文件=$second';
      await (await fixture.store.resolve(_rules)).writeAsString(mapWithChoices);
      for (final path in [first, second]) {
        await fixture.store.import(path, utf8.encode(_anchor));
      }
      chat.updateIndex([_rules, _enemies, first, second]);
      server.handler = (req) async {
        startModelSse(req.response);
        design(req.response, server.bodies.last);
      };
      await chat.send(model, service);
      final turn = chat.turns.single;
      expect(turn.state, ChatTurnState.complete);
      expect(turn.response, contains('夜林城：在月栎双环坡的内圈布置幽狼（兽谱-W719）'));
      expect(turn.response, contains('$first 或 $second'));
      expect(turn.reply!.proposals, isEmpty);
      expect(_pages(server.bodies.last['messages'] as List), {
        _rules: mapWithChoices,
        _enemies: _wolf,
      });
      expect(controllers.keys, [_rules, _enemies]);
      expect(server.bodies.length, 3);
      for (final path in [first, second]) {
        expect(
          await (await fixture.store.resolve(path)).readAsString(),
          _anchor,
        );
      }
    },
  );

  for (final (successCount, plainFallback) in [
    (0, false),
    (1, false),
    (3, false),
    (1, true),
  ]) {
    test(
      'AND-AI-04 $successCount successful rounds, plain fallback $plainFallback, retry rebuilds one proposal',
      () async {
        var retry = false;
        if (successCount == 3) {
          expectedTerrain = '霜桥同心环';
          expectedRules = _map.replaceFirst('月栎双环坡', expectedTerrain);
          (await service.document(_rules)).source.text = expectedRules;
        }
        server.handler = (req) async {
          startModelSse(req.response);
          if (!retry &&
              server.bodies.length > successCount &&
              !(plainFallback && server.bodies.last['tools'] == null)) {
            reply(req.response, _marker);
          } else {
            design(req.response, server.bodies.last);
          }
        };
        await chat.send(model, service);
        final failed = chat.turns.single;
        if (plainFallback) {
          expect(failed.state, ChatTurnState.complete);
          expect(failed.response, contains('证据不足'));
          expect(failed.reply!.proposals, isEmpty);
        } else {
          expect(failed.state, ChatTurnState.failed);
          expect(failed.error, AppErrorCode.aiToolProtocol);
          expect(failed.reply, isNull);
        }
        final verified = _pages(server.bodies.last['messages'] as List);
        expect(
          verified.keys,
          successCount == 0
              ? isEmpty
              : successCount == 1
              ? [_rules]
              : [_rules, _enemies],
        );
        final missing = [
          _rules,
          _enemies,
        ].where((path) => !verified.containsKey(path));
        expect(failed.unverifiedToolPaths, unorderedEquals(missing));
        if (successCount < 3) {
          final gap = const Strings(true)
              .toolProtocolMissing(failed.unverifiedToolPaths);
          expect(
            gap,
            contains(_enemies),
            reason: 'Recovery must name the missing enemy source.',
          );
          if (successCount == 0) expect(gap, contains(_rules));
        }
        expect(
          await (await fixture.store.resolve(_rules)).readAsString(),
          _map,
        );
        if (controllers.containsKey(_rules)) {
          expect(controllers[_rules]!.source.session.text, expectedRules);
        }
        final before = server.bodies.length;
        expect(chat.canRetry(failed, service), isTrue);
        retry = true;
        repeatProposal = successCount == 3;
        await chat.retry(failed, service);
        expect(_pages(server.bodies[before]['messages'] as List), isEmpty);
        expect(
          chat.turns.last.request.submissionId,
          same(failed.request.submissionId),
        );
        expect(chat.allowsReview(failed, service), isFalse);
        expect(server.bodies.length - before, repeatProposal ? 5 : 4);
        if (repeatProposal) {
          final last = server.bodies.last['messages'] as List;
          final statuses = [
            for (final m in last)
              if (m['role'] == 'tool')
                jsonDecode(m['content'] as String)['status'],
          ];
          expect(statuses, [
            'ok',
            'ok',
            'queued_for_review',
            'proposal_already_queued',
          ]);
        }
        verifyPackets();
        await verifyReview();
      },
    );
  }
}
