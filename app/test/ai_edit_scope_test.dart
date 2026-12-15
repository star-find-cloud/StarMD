import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_request_service.dart';
import 'package:starmd/ai/ai_scope.dart';
import 'package:starmd/ai/ai_tools.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/context_budget.dart';
import 'package:starmd/ai/conversation_note.dart';
import 'package:starmd/ai/heading_index.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/models/model_catalog.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/oauth/chatgpt_evidence.dart';

import 'support/isolated_workspace.dart';

final _model = ModelConfig(
  id: ModelConfig.newId(),
  provider: ModelProvider.custom,
  name: 'Fixture',
  model: 'fixture',
  endpoint: 'https://edit-scope.invalid/v1',
  protocol: ModelProtocol.chatCompletions,
);

class _Models extends Fake with ChangeNotifier implements ModelRegistry {
  @override
  int authorizationEpoch(String id) => 1;
  @override
  ModelConfig? resolve(ModelConfig model) => model;
  @override
  bool isAuthorized(ModelConfig model) => true;
  @override
  String? keyFor(ModelConfig model) => 'synthetic-only';
  @override
  Future<String> requestKey(ModelConfig model) async => 'synthetic-only';
  @override
  CatalogModel metadata(ModelConfig model) =>
      CatalogModel('fixture', 'Fixture');
  @override
  void recordResult(
    ModelConfig expected,
    String usedKey, {
    required bool success,
    int? epoch,
  }) {}
}

/// Answers with scripted turns and records the tool result each request saw.
class _Replay extends ModelHttpTransport {
  final turns = <ModelTurn>[];
  final outputs = <Map<String, dynamic>?>[];
  final calls = <String>[];

  @override
  Future<ModelTurn> sendTurn({
    String? effort,
    ChatGptEvidence? evidence,
    required ModelConfig model,
    required String key,
    required List<Map<String, Object?>> messages,
    required ChatCancellation cancellation,
    required void Function(String) onDelta,
    List<ModelTool> tools = const [],
    int? outputTokens,
  }) async {
    final output = messages.where((m) => m['role'] == 'tool').lastOrNull;
    // The tool result of each round, as the request after it saw it.
    if (output != null) {
      outputs.add(
        jsonDecode(output['content'] as String) as Map<String, dynamic>,
      );
    }
    expect(turns, isNotEmpty, reason: 'Unexpected model request');
    final turn = turns.removeAt(0);
    for (final call in turn.calls) {
      expect(tools.map((tool) => tool.name), contains(call.name));
    }
    calls.addAll(turn.calls.map((call) => call.name));
    return turn;
  }
}

ModelToolCall _call(int id, String name, Map<String, Object> args) =>
    ModelToolCall('c$id', name, jsonEncode(args));

ModelTurn _tool(int id, String name, Map<String, Object> args) => ModelTurn(
  '',
  calls: [_call(id, name, args)],
  continuation: [
    {
      'role': 'assistant',
      'tool_calls': [_call(id, name, args).chatItem],
    },
  ],
);

Map<String, Object> _edit(String path, List<(String, String)> pairs) => {
  'path': path,
  'edits': [
    for (final (before, after) in pairs)
      {'old_text': before, 'new_text': after},
  ],
};

/// Two sections with the same table header.
const _rule = '| --- | --- |';
const _guide =
    '# 图鉴\r\n\r\n## 火系\r\n\r\n| 名称 | 稀有度 |\r\n$_rule\r\n| 小火龙 | 3 |\r\n\r\n'
    '攻击力 10\r\n\r\n## 水系\r\n\r\n| 名称 | 稀有度 |\r\n$_rule\r\n| 杰尼龟 | 2 |\r\n\r\n'
    '攻击力 20\r\n';
const _water = '## 水系';
const _scopedRule = '| :--- | :--- |';

/// One section that repeats a table rule inside itself.
const _nested =
    '# 图鉴\r\n\r\n## 火系\r\n\r\n| 名称 |\r\n| --- |\r\n| 小火龙 |\r\n\r\n'
    '| 技能 |\r\n| --- |\r\n| 喷火 |\r\n\r\n'
    '## 水系\r\n\r\n| 名称 |\r\n| --- |\r\n| 杰尼龟 |\r\n';

final TypeMatcher<AppError> _anyAppError = isA<AppError>();

Matcher _failed(AppErrorCode code) =>
    _anyAppError.having((e) => e.code, 'code', code);

int _count(String text, String part) => part.allMatches(text).length;

String _two(int value) => value.toString().padLeft(2, '0');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const path = 'guide.md';
  late IsolatedWorkspace fixture;

  setUp(() async {
    fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
  });

  Future<LiveDocumentController> open(String name, String raw) async {
    await fixture.store.import(name, utf8.encode(raw));
    final controller = await LiveDocumentController.create(
      SourceTextController(await fixture.store.open(name)),
    );
    addTearDown(() {
      final source = controller.source;
      controller.dispose();
      source.dispose();
      source.session.dispose();
    });
    return controller;
  }

  Future<AiDocumentSnapshot> snapshot(LiveDocumentController editor) =>
      AiDocumentSnapshot.capture(fixture.store, editor, null);

  Future<Map<String, dynamic>> run(
    AiTools tools,
    String name,
    Map<String, Object> args,
  ) async =>
      jsonDecode(await tools.execute(_call(0, name, args)))
          as Map<String, dynamic>;

  Future<({ChatReply reply, _Replay replay})> ask(
    String prompt,
    String path,
    LiveDocumentController editor,
    List<ModelTurn> turns,
  ) async {
    final models = _Models();
    addTearDown(models.dispose);
    final replay = _Replay()..turns.addAll(turns);
    final reply =
        await AiRequestService(
          models: models,
          currentStore: () => fixture.store,
          document: (requested) async {
            expect(requested, path);
            return editor;
          },
          budget: const ContextBudget(1024 * 1024),
          transport: replay,
        ).respond(
          ChatRequest(
            workspace: fixture.store.root.path,
            model: _model,
            prompt: prompt,
            paths: [path],
          ),
          ChatCancellation(),
          (_) {},
        );
    return (reply: reply, replay: replay);
  }

  group('empty document edits', () {
    const tool = 'propose_markdown_edit';
    final fill = _edit(path, [('', 'first')]);

    test(
      'the first body is unique across a batch and across repeated calls',
      () async {
        final editor = await open(path, '');
        final runner = AiTools([await snapshot(editor)], null, []);
        Future<Object?> edit(List<(String, String)> pairs) async =>
            (await run(runner, tool, _edit(path, pairs)))['status'];
        expect(await edit([('', '')]), 'invalid_proposal');
        expect(await edit([('', 'first'), ('', 'other')]), 'invalid_proposal');
        expect(
          await edit([('', 'x' * (AiEditProposal.maxProposalBytes + 1))]),
          AiTools.proposalLimitStatus,
        );
        expect(runner.edits, isEmpty);
        expect(await edit([('', 'first')]), 'queued_for_review');
        expect(await edit([('', 'first')]), 'proposal_already_queued');
        expect(await edit([('', 'other')]), 'invalid_proposal');
        expect(runner.edits.single.result, 'first');
        final file = await fixture.store.resolve(path);
        await file.writeAsString('written outside StarMD');
        await expectLater(
          runner.edits.single.snapshot.validate(fixture.store, editor),
          throwsA(_failed(AppErrorCode.aiContextChanged)),
        );
        expect(await file.readAsString(), 'written outside StarMD');
      },
    );

    test('empty old_text cannot replace whitespace, selections or missing headings', () async {
      final whitespace = await open(path, ' \r\n');
      final normal = AiTools([await snapshot(whitespace)], null, []);
      expect((await run(normal, tool, fill))['status'], 'invalid_proposal');
      final selection = await AiDocumentSnapshot.capture(
        fixture.store,
        whitespace,
        AiSelection(0, 1, whitespace.source.session.revision, ' \r\n'),
      );
      final selected = AiTools([selection], null, []);
      expect((await run(selected, tool, fill))['status'], 'invalid_proposal');
      const other = 'empty.md';
      final editor = await open(other, '');
      final args = _edit(other, [('', 'first')]);
      final doc = await snapshot(editor);
      final scoped = AiTools([doc], null, [], requestedTitle: 'Missing')
        ..bindTarget(doc);
      expect(
        (await run(scoped, tool, args))['status'],
        'heading_scope_unresolved',
      );
      expect(scoped.edits, isEmpty);
      expect(editor.source.session.text, isEmpty);
    });
  });

  group('section scope', () {
    test(
      'AG07 a repeated table rule is editable once its section is located',
      () async {
        final editor = await open(path, _guide);
        final runner = AiTools([await snapshot(editor)], null, []);
        final args = _edit(path, [(_rule, _scopedRule)]);
        // No heading is resolved, so the old text has to be unique in the file.
        final refused = await run(runner, 'propose_markdown_edit', args);
        expect(refused['status'], 'invalid_proposal');
        expect(refused.containsKey('hint'), isFalse);
        expect(runner.edits, isEmpty);

        final located = await run(runner, 'locate_heading', {
          'path': path,
          'title': '火系',
        });
        expect(located['status'], 'ok');
        final queued = await run(runner, 'propose_markdown_edit', args);
        expect(queued['status'], 'queued_for_review');
        final result = runner.edits.single.result;
        // Only the located section changed; 水系 keeps its rule.
        expect(result, _guide.replaceFirst(_rule, _scopedRule));
        expect(_count(result, _rule), 1);
        expect(result, contains('$_rule\r\n| 杰尼龟 | 2 |'));
        expect(editor.source.session.text, _guide);
      },
    );

    test(
      'AG07 text repeated inside the located section is still refused',
      () async {
        final editor = await open(path, _nested);
        final runner = AiTools([await snapshot(editor)], null, []);
        await run(runner, 'locate_heading', {'path': path, 'title': '火系'});
        final ambiguous = await run(
          runner,
          'propose_markdown_edit',
          _edit(path, [('| --- |', '| :--- |')]),
        );
        expect(ambiguous['status'], 'invalid_proposal');
        expect(runner.edits, isEmpty);
        // A longer old text that occurs once inside the section stays precise.
        const before = '| 技能 |\r\n| --- |';
        final queued = await run(
          runner,
          'propose_markdown_edit',
          _edit(path, [(before, '| 技能 |\r\n| :--- |')]),
        );
        expect(queued['status'], 'queued_for_review');
        final result = runner.edits.single.result;
        expect(result, _nested.replaceFirst(before, '| 技能 |\r\n| :--- |'));
        // The first table of 火系 and the table of 水系 are unchanged.
        expect(_count(result, '| --- |'), 2);
      },
    );

    test(
      'AG07 a located section never widens into the rest of the file',
      () async {
        final editor = await open(path, _guide);
        final runner = AiTools([await snapshot(editor)], null, []);
        await run(runner, 'locate_heading', {'path': path, 'title': '火系'});
        for (final outside in [
          // Only in 水系.
          '攻击力 20',
          // Starts in 火系 and ends at the next heading, or inside it.
          '| 小火龙 | 3 |\r\n\r\n攻击力 10\r\n\r\n$_water',
          '攻击力 10\r\n\r\n$_water\r\n\r\n| 名称 | 稀有度 |',
        ]) {
          final result = await run(
            runner,
            'propose_markdown_edit',
            _edit(path, [(outside, 'changed')]),
          );
          // The text exists in the file, so the scope is what blocks it.
          expect(
            result,
            containsPair('status', 'heading_scope_unresolved'),
            reason: outside,
          );
          expect(result, containsPair('hint', AiTools.headingScopeHint));
        }
        final missing = await run(
          runner,
          'propose_markdown_edit',
          _edit(path, [('missing text', 'changed')]),
        );
        expect(missing, containsPair('status', 'invalid_proposal'));
        expect(runner.edits, isEmpty);
        final inside = await run(
          runner,
          'propose_markdown_edit',
          _edit(path, [('攻击力 10', 'Damage 10')]),
        );
        expect(inside['status'], 'queued_for_review');
        expect(runner.edits.single.edits.single.before, '攻击力 10');
      },
    );

    test('AG07 a named or confirmed heading scopes the match without a locate call', () async {
      final editor = await open(path, _guide);
      final captured = await snapshot(editor);
      final args = _edit(path, [(_rule, _scopedRule)]);

      final named = AiTools([captured], null, [], requestedTitle: '火系')
        ..bindTarget(captured);
      final namedResult = await run(named, 'propose_markdown_edit', args);
      expect(namedResult['status'], 'queued_for_review');
      expect(
        named.edits.single.result,
        _guide.replaceFirst(_rule, _scopedRule),
      );

      final water = HeadingIndex(captured).find('水系').single;
      final chosen = AiTools(
        [captured],
        null,
        [],
        choice: (path: path, heading: water),
      );
      final chosenResult = await run(chosen, 'propose_markdown_edit', args);
      expect(chosenResult['status'], 'queued_for_review');
      final result = chosen.edits.single.result;
      expect(_count(result, _rule), 1);
      expect(result, contains('$_scopedRule\r\n| 杰尼龟 | 2 |'));
      expect(result, contains('$_rule\r\n| 小火龙 | 3 |'));
    });

    test(
      'AG07 validateEdits takes explicit ranges and stays strict without them',
      () async {
        final editor = await open(path, _guide);
        final captured = await snapshot(editor);
        final item = {'path': path, 'old_text': _rule, 'new_text': 'x'};
        final split = _guide.indexOf(_water);
        List<AiEditProposal> validate(List<({int start, int end})> ranges) =>
            AiEditProposal.validateEdits(
              [item],
              [captured],
              scopedRanges: {path: ranges},
            );
        expect(
          () => AiEditProposal.validateEdits([item], [captured]),
          throwsA(_failed(AppErrorCode.aiProposalInvalid)),
        );
        // Both sections hold the text.
        expect(
          () => validate([(start: 0, end: _guide.length)]),
          throwsA(_failed(AppErrorCode.aiProposalInvalid)),
        );
        // The rule of 火系 alone is enough too.
        expect(
          validate([(start: 0, end: split)]).single.edits.single.start,
          _guide.indexOf(_rule),
        );
        // A range after the rule of 火系 holds none of it.
        expect(
          () => validate([(start: _guide.indexOf('| 小火龙'), end: split)]),
          throwsA(_failed(AppErrorCode.aiProposalInvalid)),
        );
        // The rule of 水系 alone is enough.
        final second = validate([(start: split, end: _guide.length)]).single;
        final last = _guide.lastIndexOf(_rule);
        expect(second.edits.single.start, last);
        expect(
          second.result,
          _guide.replaceRange(last, last + _rule.length, 'x'),
        );
        // The same offset reached through overlapping ranges counts once.
        final twice = validate([
          (start: split, end: _guide.length),
          (start: split, end: _guide.length),
        ]).single;
        expect(twice.edits.single.start, last);
        expect(twice.result, second.result);
      },
    );
  });

  group('proposal limits', () {
    test(
      'AG07 fifteen replacements pass in one call and apply in place',
      () async {
        final raw = [for (var i = 1; i <= 15; i++) '第 $i 项：OLD-${_two(i)}\n']
            .join();
        final editor = await open(path, raw);
        final runner = AiTools([await snapshot(editor)], null, []);
        // Sent in reverse order, with one exact repeat.
        final result = await run(
          runner,
          'propose_markdown_edit',
          _edit(path, [
            for (var i = 15; i >= 1; i--) ('OLD-${_two(i)}', 'NEW-${_two(i)}'),
            ('OLD-08', 'NEW-08'),
          ]),
        );
        expect(result['status'], 'queued_for_review');
        final edits = runner.edits.single.edits;
        expect(edits, hasLength(15));
        expect(edits.map((edit) => edit.before), [
          for (var i = 1; i <= 15; i++) 'OLD-${_two(i)}',
        ]);
        expect(runner.edits.single.result, raw.replaceAll('OLD-', 'NEW-'));
        expect(editor.source.session.text, raw);
        final schema =
            runner.definitions
                    .singleWhere((tool) => tool.name == 'propose_markdown_edit')
                    .properties['edits']
                as Map;
        expect(schema['maxItems'], AiEditProposal.maxEditsPerFile);
      },
    );

    test(
      'AG07 more replacements than one call allows return a limit with a hint',
      () async {
        final count = AiEditProposal.maxEditsPerFile + 1;
        final raw = [for (var i = 1; i <= count; i++) 'OLD-$i\n'].join();
        final editor = await open(path, raw);
        final runner = AiTools([await snapshot(editor)], null, []);
        final result = await run(
          runner,
          'propose_markdown_edit',
          _edit(path, [for (var i = 1; i <= count; i++) ('OLD-$i', 'NEW-$i')]),
        );
        expect(result['status'], AiTools.proposalLimitStatus);
        expect(result['hint'], AiEditProposal.limitHint);
        expect(runner.edits, isEmpty);
        // Malformed arguments keep their own status.
        final empty = await run(
          runner,
          'propose_markdown_edit',
          _edit(path, []),
        );
        expect(empty['status'], 'invalid_arguments');
      },
    );

    test('AG07 the count is cumulative per file and an exact repeat stays idempotent', () async {
      final limit = AiEditProposal.maxEditsPerFile;
      final raw = [for (var i = 0; i <= limit; i++) 'OLD-${_two(i)}\n'].join();
      final editor = await open(path, raw);
      final runner = AiTools([await snapshot(editor)], null, []);
      final first = await run(
        runner,
        'propose_markdown_edit',
        _edit(path, [
          for (var i = 0; i < limit; i++) ('OLD-${_two(i)}', 'NEW-${_two(i)}'),
        ]),
      );
      expect(first['status'], 'queued_for_review');
      final over = await run(
        runner,
        'propose_markdown_edit',
        _edit(path, [('OLD-${_two(limit)}', 'NEW-${_two(limit)}')]),
      );
      expect(over['status'], AiTools.proposalLimitStatus);
      // The refused call leaves the queued replacements intact.
      expect(runner.edits.single.edits, hasLength(limit));
      expect(runner.edits.single.result, contains('OLD-${_two(limit)}\n'));
      expect(runner.edits.single.result, isNot(contains('NEW-${_two(limit)}')));
      final repeat = await run(
        runner,
        'propose_markdown_edit',
        _edit(path, [('OLD-00', 'NEW-00')]),
      );
      expect(repeat['status'], 'proposal_already_queued');
    });

    test('AG07 the byte budget counts old and new text together', () async {
      final a = 'a' * 150000, c = 'c' * 120000;
      final editor = await open(path, '$a\r\n$c\r\n');
      final runner = AiTools([await snapshot(editor)], null, []);
      final first = await run(
        runner,
        'propose_markdown_edit',
        _edit(path, [(a, 'A')]),
      );
      expect(first['status'], 'queued_for_review');
      final over = await run(
        runner,
        'propose_markdown_edit',
        _edit(path, [(c, 'C')]),
      );
      expect(over['status'], AiTools.proposalLimitStatus);
      expect(runner.edits.single.edits.single.before, a);
      // The same two edits in one call are refused before anything is queued.
      final fresh = AiTools([await snapshot(editor)], null, []);
      final both = await run(
        fresh,
        'propose_markdown_edit',
        _edit(path, [(a, 'A'), (c, 'C')]),
      );
      expect(both['status'], AiTools.proposalLimitStatus);
      expect(fresh.edits, isEmpty);

      // Exactly the budget passes; one more small edit does not.
      final half = 'x' * (AiEditProposal.maxProposalBytes ~/ 2 - 1);
      final other = 'y' * (AiEditProposal.maxProposalBytes ~/ 2 - 1);
      final exact = await open('exact.md', '$half\r\n$other\r\nz\r\n');
      final edge = AiTools([await snapshot(exact)], null, []);
      final full = await run(
        edge,
        'propose_markdown_edit',
        _edit('exact.md', [(half, '1'), (other, '2')]),
      );
      expect(full['status'], 'queued_for_review');
      final tip = await run(
        edge,
        'propose_markdown_edit',
        _edit('exact.md', [('z', '3')]),
      );
      expect(tip['status'], AiTools.proposalLimitStatus);
      expect(edge.edits.single.edits, hasLength(2));
    });

    test('AG07 a batch may change 32 files and no more', () async {
      final snapshots = <AiDocumentSnapshot>[];
      for (var i = 0; i <= AiEditProposal.maxFilesPerBatch; i++) {
        snapshots.add(await snapshot(await open('part-$i.md', 'token $i')));
      }
      List<Map<String, String>> items(int count) => [
        for (final doc in snapshots.take(count))
          {'path': doc.path, 'old_text': 'token', 'new_text': 'changed'},
      ];
      final allowed = AiEditProposal.maxFilesPerBatch;
      expect(
        AiEditProposal.validateEdits(items(allowed), snapshots),
        hasLength(allowed),
      );
      expect(
        () => AiEditProposal.validateEdits(items(snapshots.length), snapshots),
        throwsA(isA<AiProposalLimitExceeded>()),
      );
      // A legacy reply block over the per-file count fails with its usual code.
      final count = AiEditProposal.maxEditsPerFile + 1;
      final single = await snapshot(
        await open('many.md', [for (var i = 0; i < count; i++) 'M$i\n'].join()),
      );
      expect(
        () => AiEditProposal.parse(
          '```starmd-edit\n${jsonEncode({
            'version': 1,
            'edits': [
              for (var i = 0; i < count; i++) {'path': single.path, 'old_text': 'M$i', 'new_text': 'N$i'},
            ],
          })}\n```',
          [single],
        ),
        throwsA(
          _anyAppError
              .having((e) => e.code, 'code', AppErrorCode.aiProposalInvalid)
              .having((e) => e, 'type', isNot(isA<AiProposalLimitExceeded>())),
        ),
      );
    });
  });

  group('locator gate', () {
    ChatRequest request(String prompt, String path) => ChatRequest(
      workspace: fixture.store.root.path,
      model: _model,
      prompt: prompt,
      paths: [path],
    );

    test(
      'AG07 an edit that names no heading needs no locate_heading',
      () async {
        const raw = '# 安装\r\n\r\n请访问旧地址。\r\n';
        const file = 'install.md';
        final editor = await open(file, raw);
        for (final prompt in ['调整这一节的语气', '润色此小节正文', '修改其中两节的措辞']) {
          // Each wording asks for a section without naming one.
          expect(ConversationNote.editTitle(request(prompt, file)), isNull);
          final (:reply, :replay) = await ask(prompt, file, editor, [
            _tool(1, 'propose_markdown_edit', _edit(file, [('旧地址', '新地址')])),
            const ModelTurn('已提交审阅。'),
          ]);
          expect(replay.calls, ['propose_markdown_edit']);
          expect(
            (reply as AiChatReply).proposals.single.result,
            raw.replaceFirst('旧地址', '新地址'),
            reason: prompt,
          );
        }
        // A named heading is still extracted.
        expect(
          ConversationNote.editTitle(request('只修改「安装」章节的最后一段', file)),
          '安装',
        );
      },
    );

    test('AG07 a named heading that is not resolved returns the next step', () async {
      const raw =
          '# 桌面\r\n\r\n## 安装\r\n\r\n桌面旧地址。\r\n\r\n# 服务端\r\n\r\n## 安装\r\n\r\n服务端旧地址。\r\n';
      const file = 'dup.md';
      final editor = await open(file, raw);
      final (reply: reply, :replay) = await ask('只修改安装章节的最后一段', file, editor, [
        _tool(1, 'propose_markdown_edit', _edit(file, [('桌面旧地址。', '桌面新地址。')])),
        const ModelTurn('请选择要修改的“安装”。'),
      ]);
      expect(replay.calls, ['propose_markdown_edit']);
      expect(
        replay.outputs[0],
        containsPair('status', 'heading_scope_unresolved'),
      );
      expect(replay.outputs[0], containsPair('hint', AiTools.headingScopeHint));
      expect(reply.proposals, isEmpty);
      expect(editor.source.session.text, raw);
    });

    test(
      'AG07 a named unique heading scopes its edits and refuses the rest',
      () async {
        const raw =
            '# 安装\r\n\r\n请访问旧地址。\r\n\r\n# 卸载\r\n\r\n请访问旧地址。\r\n\r\n后文。\r\n';
        const file = 'named.md';
        final editor = await open(file, raw);
        final (:reply, :replay) = await ask('只修改「安装」章节的最后一段', file, editor, [
          // Outside the named section.
          _tool(1, 'propose_markdown_edit', _edit(file, [('后文。', '改')])),
          // The text exists twice in the file and once inside the section.
          _tool(
            2,
            'propose_markdown_edit',
            _edit(file, [('请访问旧地址。', '请访问新地址。')]),
          ),
          const ModelTurn('已提交审阅。'),
        ]);
        expect(
          replay.outputs[0],
          containsPair('status', 'heading_scope_unresolved'),
        );
        expect(
          replay.outputs[0],
          containsPair('hint', AiTools.headingScopeHint),
        );
        expect(replay.outputs[1], containsPair('status', 'queued_for_review'));
        final result = (reply as AiChatReply).proposals.single.result;
        expect(result, raw.replaceFirst('请访问旧地址。', '请访问新地址。'));
        expect(_count(result, '旧地址'), 1);
        expect(editor.source.session.text, raw);
      },
    );
  });

  group('attachments', () {
    test(
      'AG07 ten attachments are accepted and only an abusive count is refused',
      () async {
        final chat = ChatSession(fixture.store.root.path);
        addTearDown(chat.dispose);
        final paths = [
          for (var i = 0; i <= ChatSession.maxAttachments; i++) 'note-$i.md',
        ];
        chat.updateIndex(paths);
        for (final path in paths.take(10)) {
          chat.attach(path);
        }
        expect(chat.references, hasLength(10));
        for (final path
            in paths.skip(10).take(ChatSession.maxAttachments - 10)) {
          chat.attach(path);
        }
        expect(chat.references, hasLength(ChatSession.maxAttachments));
        expect(
          () => chat.attach(paths.last),
          throwsA(_failed(AppErrorCode.chatReferenceInvalid)),
        );
        expect(
          () =>
              chat.attachSelection(paths.last, const AiSelection(0, 1, 0, 'x')),
          throwsA(_failed(AppErrorCode.chatReferenceInvalid)),
        );
      },
    );
  });
}
