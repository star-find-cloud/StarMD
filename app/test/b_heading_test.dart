import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_request_service.dart';
import 'package:starmd/ai/ai_scope.dart';
import 'package:starmd/ai/ai_tools.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/context_budget.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/model_catalog.dart';
import 'package:starmd/oauth/chatgpt_evidence.dart';
import 'package:flutter/foundation.dart';

import 'support/isolated_workspace.dart';

final _model = ModelConfig(
  id: ModelConfig.newId(),
  provider: ModelProvider.custom,
  name: 'Fixture',
  model: 'fixture',
  endpoint: 'https://heading.invalid/v1',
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

class _Replay extends ModelHttpTransport {
  _Replay(this.next);
  final ModelTurn Function(int, Map<String, dynamic>?) next;
  final calls = <String>[];
  final systems = <String>[];
  int requests = 0, wireBytes = 0;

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
    final wire = ModelHttpTransport.wirePayload(model, messages, tools, effort);
    wireBytes += utf8.encode(jsonEncode(wire)).length;
    systems.add(messages.first['content'] as String);
    final output = messages.where((item) => item['role'] == 'tool').lastOrNull;
    final turn = next(
      ++requests,
      output == null
          ? null
          : jsonDecode(output['content'] as String) as Map<String, dynamic>,
    );
    calls.addAll(turn.calls.map((call) => call.name));
    for (final call in turn.calls) {
      expect(tools.any((tool) => tool.name == call.name), isTrue);
    }
    return turn;
  }
}

ModelToolCall _call(String name, Map<String, Object> args, [int id = 0]) =>
    ModelToolCall('c$id', name, jsonEncode(args));

ModelTurn _tool(int id, String name, Map<String, Object> args) {
  final call = _call(name, args, id);
  return ModelTurn(
    '',
    calls: [call],
    continuation: [
      {
        'role': 'assistant',
        'tool_calls': [call.chatItem],
      },
    ],
  );
}

Map<String, Object> _edit(String path, String before, String after) => {
  'path': path,
  'edits': [
    {'old_text': before, 'new_text': after},
  ],
};

Future<Map<String, dynamic>> _execute(
  AiTools tools,
  String name,
  Map<String, Object> args,
) async =>
    jsonDecode(await tools.execute(_call(name, args))) as Map<String, dynamic>;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late IsolatedWorkspace fixture;
  late String path;
  late LiveDocumentController editor;
  late _Models models;

  setUp(() async {
    fixture = await IsolatedWorkspace.create();
    models = _Models();
  });

  tearDown(() async {
    models.dispose();
    await fixture.dispose();
  });

  Future<void> open(String raw, {String name = 'guide.md'}) async {
    await Directory('${fixture.store.root.path}/scope').create();
    path = 'scope/$name';
    await File('${fixture.store.root.path}/$path').writeAsString(raw);
    editor = await LiveDocumentController.create(
      SourceTextController(await fixture.store.open(path)),
    );
    addTearDown(() {
      final source = editor.source;
      editor.dispose();
      source.dispose();
      source.session.dispose();
    });
  }

  Future<ChatReply> replay(
    _Replay transport, {
    bool folder = false,
    AiSelection? range,
  }) =>
      AiRequestService(
        models: models,
        currentStore: () => fixture.store,
        document: (requested) async {
          expect(requested, path);
          return editor;
        },
        budget: const ContextBudget(1024 * 1024),
        transport: transport,
      ).respond(
        ChatRequest(
          workspace: fixture.store.root.path,
          model: _model,
          prompt:
              'Find the requested heading and revise only the exact marker.',
          paths: [if (!folder || range != null) path],
          selections: {if (range != null) path: range},
          folder: folder ? 'scope' : null,
          folderPaths: [if (folder) path],
        ),
        ChatCancellation(),
        (_) {},
      );

  Future<AiTools> tools([AiSelection? range]) async => AiTools(
    [await AiDocumentSnapshot.capture(fixture.store, editor, range)],
    null,
    [],
  );

  for (final units in [32768, 235140, 786432]) {
    test('randomized real folder replay and scale comparison at $units UTF-16 units', () async {
      final random = Random(units);
      final id = random.nextInt(1 << 30).toRadixString(36);
      final title = 'Install-$id';
      final marker = 'OLD-${random.nextInt(1 << 30).toRadixString(36)}';
      final replacement = 'NEW-$id';
      final section = '## $title\r\n\r\nVisit $marker.\r\n\r\n';
      final close = '## Uninstall-$id\r\n\r\nKeep this.\r\n';
      final preamble = '# Desktop-$id\r\n\r\n~~~md\r\n## $title\r\n~~~\r\n\r\n';
      final line = '${'normal prose ' * 43}\r\n\r\n';
      final filler = (line * (units ~/ line.length + 1));
      final target = (units * (.75 + .12 * random.nextDouble())).floor();
      final before = filler.substring(0, (target ~/ line.length) * line.length);
      final tail =
          units -
          preamble.length -
          before.length -
          section.length -
          close.length;
      final raw = '$preamble$before$section$close${filler.substring(0, tail)}';
      await open(raw, name: '$id.md');
      expect(raw.length, units);

      final indexed = _Replay((step, output) {
        switch (step) {
          case 1:
            return _tool(step, 'locate_heading', {
              'path': path,
              'title': title,
            });
          case 2:
            expect(output!['status'], 'ok');
            expect(output['body_read'], isFalse);
            expect(output.containsKey('content'), isFalse);
            final heading = (output['candidates'] as List).single as Map;
            expect(heading['parent_path'], ['Desktop-$id']);
            return _tool(step, 'read_markdown', {
              'path': path,
              'offset': heading['start_offset_utf16'] as int,
              'end_offset': heading['end_offset_utf16'] as int,
            });
          case 3:
            expect(output!['content'], section);
            expect(output['next_offset_utf16'], -1);
            return _tool(
              step,
              'propose_markdown_edit',
              _edit(path, marker, replacement),
            );
          default:
            expect(output!['status'], 'queued_for_review');
            return const ModelTurn('Ready to review.');
        }
      });
      final watch = Stopwatch()..start();
      final indexedReply = await replay(indexed, folder: true);
      final indexedUs = watch.elapsedMicroseconds;
      expect(indexed.calls, [
        'locate_heading',
        'read_markdown',
        'propose_markdown_edit',
      ]);
      expect(indexed.requests, 4);
      expect(
        indexedReply.proposals.single.result,
        raw.replaceFirst(marker, replacement),
      );
      expect(editor.source.session.text, raw);
      expect(
        await File('${fixture.store.root.path}/$path').readAsString(),
        raw,
      );

      final sequential = _Replay((step, output) {
        if (output?['status'] == 'queued_for_review')
          return const ModelTurn('Ready to review.');
        if (output != null &&
            ('${output['content']}${output['following_context'] ?? ''}')
                .contains(marker)) {
          return _tool(
            step,
            'propose_markdown_edit',
            _edit(path, marker, replacement),
          );
        }
        final offset = output?['next_offset_utf16'] as int? ?? 0;
        if (offset == -1 || step == 17)
          return const ModelTurn('Target not reached.');
        return _tool(step, 'read_markdown', {'path': path, 'offset': offset});
      });
      watch.reset();
      final sequentialReply = await replay(sequential, folder: true);
      final sequentialUs = watch.elapsedMicroseconds;
      // AG02: pages grow with the window, so the same sequential strategy now
      // reaches a marker in files of every size within a few reads. The
      // largest file needs two pages; one page holds about 348000 units.
      expect(
        sequentialReply.proposals.single.result,
        raw.replaceFirst(marker, replacement),
      );
      expect(sequential.calls.length, units == 786432 ? 3 : 2);
      expect(sequential.requests, sequential.calls.length + 1);
      expect(
        sequential.wireBytes,
        lessThan(sequential.requests * ModelHttpTransport.maxRequestBytes),
      );

      // The 8,192 comparison changes only the local pager, keeping the
      // same fixture and 16 tool rounds. It makes no transport calls.
      watch.reset();
      var largePages = 0, largeBytes = 0, largeOffset = 0;
      var largeMatched = false;
      var lastTail = '';
      while (largePages < 16 && largeOffset != -1 && !largeMatched) {
        final page = contextPage(raw, largeOffset, limit: 8192);
        final body = page['content'] as String;
        largeMatched = '$lastTail$body'.contains(marker);
        lastTail = body.substring(max(0, body.length - 64));
        largeBytes += utf8.encode(jsonEncode(page)).length;
        largeOffset = page['next_offset_utf16'] as int;
        largePages++;
      }
      final largeUs = watch.elapsedMicroseconds;
      expect(largeMatched, units == 32768);

      final runner = await tools();
      final query = {'path': path, 'title': title};
      expect(runner.cachedHeadingIndexes, 0);
      final initialRss = ProcessInfo.currentRss;
      watch.reset();
      final first = await _execute(runner, 'locate_heading', query);
      final coldUs = watch.elapsedMicroseconds;
      expect(runner.cachedHeadingIndexes, 1);
      final heat = <int>[];
      for (var i = 0; i < 25; i++) {
        watch.reset();
        expect(await _execute(runner, 'locate_heading', query), first);
        heat.add(watch.elapsedMicroseconds);
        expect(runner.cachedHeadingIndexes, 1);
      }
      heat.sort();
      runner.releaseHeadingIndexes();
      expect(runner.cachedHeadingIndexes, 0);
      // Numeric benchmark evidence only. No fixture titles or document data.
      // ignore: avoid_print
      print(
        'W84 units=$units indexed_requests=${indexed.requests} indexed_wire_bytes=${indexed.wireBytes} indexed_us=$indexedUs '
        '2048_requests=${sequential.requests} 2048_wire_bytes=${sequential.wireBytes} 2048_us=$sequentialUs '
        '8192_local_pages=$largePages 8192_result_bytes=$largeBytes 8192_local_us=$largeUs 8192_matched=$largeMatched '
        'cold_us=$coldUs warm_queries=25 warm_median_us=${heat[12]} warm_p95_us=${heat[23]} '
        'rss_before_cold=$initialRss rss_after_release=${ProcessInfo.currentRss} process_peak_rss=${ProcessInfo.maxRss}',
      );
    });
  }

  test('oversize Chinese source remains readable but AI stops before loading or dispatch', () async {
    const start = '## start\nBEGIN\n';
    const middle = '\n## middle\nMIDDLE\n';
    const end = '\n## target\nEND-4827\n';
    const fill = 786432 - start.length - middle.length - end.length;
    final raw =
        '$start${'文' * (fill ~/ 2)}$middle${'档' * (fill - fill ~/ 2)}$end';
    expect(raw.length, 786432);
    final bytes = utf8.encode(raw);
    expect(bytes.length, 2359190);
    const path = 'oversize.md';
    final file = File('${fixture.store.root.path}/$path');
    await file.writeAsBytes(bytes);
    final source = SourceTextController(await fixture.store.open(path));
    addTearDown(() {
      source.dispose();
      source.session.dispose();
    });
    // MD can fall back to SourceTextController when the live kernel refuses
    // a large UTF-8 source. The AI service must stop before loading either.
    expect(source.text, raw);
    final transport = _Replay(
      (_, _) => throw StateError('Unexpected dispatch'),
    );
    final service = AiRequestService(
      models: models,
      currentStore: () => fixture.store,
      document: (_) => throw StateError('AI must preflight before loading'),
      transport: transport,
    );
    await expectLater(
      service.respond(
        ChatRequest(
          workspace: fixture.store.root.path,
          model: _model,
          prompt: 'Locate target.',
          paths: [path],
        ),
        ChatCancellation(),
        (_) {},
      ),
      throwsA(
        isA<AppError>().having(
          (e) => e.code,
          'code',
          AppErrorCode.aiEditorLimit,
        ),
      ),
    );
    expect(transport.requests, 0);
    expect(source.session.revision, 0);
    expect(listEquals(await file.readAsBytes(), bytes), isTrue);
  });

  test('selection hides parent, rejects clipped and fenced headings; CRLF and emoji stay exact', () async {
    const raw =
        '# HiddenAncestor\r\n\r\n~~~\r\n# FakeHeading\r\n~~~\r\n\r\n## Visible 📝\r\n\r\n正文😀\r\n\r\n## HiddenEnd\r\n';
    await open(raw);
    final start = raw.indexOf('# FakeHeading');
    final end = raw.indexOf('End');
    final runner = await tools(AiSelection(start, end, 0, raw));
    for (final title in [
      'HiddenAncestor',
      'FakeHeading',
      'Hidden',
      'HiddenEnd',
    ]) {
      final missing = await _execute(runner, 'locate_heading', {
        'path': path,
        'title': title,
      });
      expect(missing['status'], 'heading_not_found');
    }
    final found = await _execute(runner, 'locate_heading', {
      'path': path,
      'title': 'Visible 📝',
    });
    final candidate = (found['candidates'] as List).single as Map;
    expect(candidate['parent_path'], isEmpty);
    expect(candidate['line'], 4);
    expect(candidate['start_offset_utf16'], raw.indexOf('## Visible') - start);
    expect(candidate['end_offset_utf16'], raw.indexOf('## HiddenEnd') - start);
    final stale = runner.documents.single;
    editor.source.session.edit('$raw\r\nNew revision');
    expect(() => stale.validateMemory(editor), throwsA(isA<AppError>()));
    await expectLater(
      _execute(runner, 'locate_heading', {'path': path, 'title': 'Visible 📝'}),
      throwsA(
        isA<AppError>().having(
          (e) => e.code,
          'code',
          AppErrorCode.aiContextChanged,
        ),
      ),
    );
  });

  test('baseline paragraph fallback, CRLF marker and end bounds', () async {
    final raw = '${'a' * 2043}\r\nMARKER😀\r\nsecond line';
    await open(raw);
    final runner = await tools();
    final limit = raw.indexOf('second');
    // AG02: the whole requested range fits the default page budget, so the
    // CRLF marker and its surrogate pair arrive unsplit in one page.
    final first = await _execute(runner, 'read_markdown', {
      'path': path,
      'end_offset': limit,
    });
    expect(first['next_offset_utf16'], -1);
    expect(first['read_end_offset_utf16'], limit);
    expect(first.containsKey('following_context'), isFalse);
    expect(first['content'], raw.substring(0, limit));
    expect('${first['content']}'.substring(2045), 'MARKER😀\r\n');
    expect(
      (await _execute(runner, 'read_markdown', {
        'path': path,
        'end_offset': raw.indexOf('😀') + 1,
      }))['status'],
      'invalid_arguments',
    );
    expect(
      (await _execute(runner, 'locate_heading', {
        'path': path,
        'title': 'second line',
      }))['status'],
      'heading_not_found',
    );
  });

  test(
    'ambiguous lookup is paged, never silently edits first candidate',
    () async {
      final raw = [
        for (var i = 0; i < 7; i++)
          '# Platform $i\r\n\r\n## Install\r\n\r\nOnly-$i\r\n\r\n',
      ].join();
      await open(raw);
      final runner = await tools();
      final lookup = {'path': path, 'title': 'Install'};
      final first = await _execute(runner, 'locate_heading', lookup);
      expect(first['status'], 'heading_ambiguous');
      expect(first['total_matches'], 7);
      expect(first['next_cursor'], 5);
      final next = await _execute(runner, 'locate_heading', {
        ...lookup,
        'cursor': 5,
      });
      expect(next['status'], 'heading_ambiguous');
      expect(next['next_cursor'], -1);
      expect((next['candidates'] as List).length, 2);
      expect(
        (await _execute(
          runner,
          'propose_markdown_edit',
          _edit(path, 'Only-0', 'Update'),
        ))['status'],
        'heading_scope_unresolved',
      );
      final clarified = await tools();
      expect(
        (await _execute(clarified, 'locate_heading', {
          ...lookup,
          'parent_path': ['Platform 1'],
        }))['status'],
        'ok',
      );
      expect(
        (await _execute(
          clarified,
          'propose_markdown_edit',
          _edit(path, 'Only-0', 'Update'),
        ))['status'],
        'heading_scope_unresolved',
      );
      expect(
        (await _execute(
          clarified,
          'propose_markdown_edit',
          _edit(path, 'Only-1', 'Update'),
        ))['status'],
        'queued_for_review',
      );
      expect(
        clarified.edits.single.result,
        raw.replaceFirst('Only-1', 'Update'),
      );
    },
  );

  test(
    'missing heading blocks legacy proposal and unauthorized folder paths',
    () async {
      await open('# Deploy\n\nOld deploy.\n\n~~~\n# Install\n~~~\n');
      final transport = _Replay((step, output) {
        if (step == 1)
          return _tool(step, 'locate_heading', {
            'path': 'scope/../outside.md',
            'title': 'Install',
          });
        if (step == 2) {
          expect(output!['status'], 'path_not_authorized');
          return _tool(step, 'locate_heading', {
            'path': path,
            'title': 'Install',
          });
        }
        expect(output!['status'], 'heading_not_found');
        return ModelTurn(
          '```starmd-edit\n${jsonEncode({
            'version': 1,
            'edits': [
              {'path': path, 'old_text': 'Old deploy.', 'new_text': 'Wrong'},
            ],
          })}\n```',
        );
      });
      expect((await replay(transport, folder: true)).proposals, isEmpty);
      expect(transport.requests, 3);
      expect(transport.systems[0], isNot(contains('For unresolved headings')));
      expect(transport.systems[1], isNot(contains('For unresolved headings')));
      final guidance = transport.systems.last;
      expect(guidance, contains('For unresolved headings'));
      expect(guidance, contains('active language preference'));
      expect(guidance, contains('language of the latest question'));
      expect(guidance, contains('no code blocks or tool names'));
      expect(guidance, isNot(contains('Old deploy.')));
    },
  );
}
