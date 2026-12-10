import 'dart:convert';
import 'dart:io';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_git_context.dart';
import 'package:starmd/ai/ai_request_service.dart';
import 'package:starmd/ai/ai_scope.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/context_budget.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/git/repository_service.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/oauth/chatgpt_evidence.dart';

import 'support/isolated_workspace.dart';
import 'support/wiki_clones.dart';

import 'package:starmd/wiki/wiki_workspace.dart';

class _ModelTransport extends ModelHttpTransport {
  int calls = 0;
  List<Map<String, Object?>> sent = [];
  List<ModelTool> availableTools = [];
  String? usedEffort;
  String response = 'synthetic answer';
  ModelTurn Function(List<Map<String, Object?>> messages)? next;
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
  }) async {
    calls++;
    availableTools = tools;
    usedEffort = effort;
    sent = messages;
    cancellation.check();
    return next?.call(messages) ?? ModelTurn(response);
  }
}

void aiRequestTests({bool native = false}) {
  void check(String name, Future<void> Function() body) {
    if (native) {
      testWidgets(name, (tester) async {
        await tester.runAsync(body);
      });
    } else {
      test(name, body);
    }
  }

  late IsolatedWorkspace fixture;
  late ModelRegistry models;
  late _ModelTransport transport;
  late Map<String, LiveDocumentController> controllers;
  late Future<bool> Function(AiRequestReview, ChatCancellation) confirm;
  late AiRequestService service;
  const original = '# 标题\r\nallow 😀 token\nsecret outside range  \r尾';
  Matcher failure(AppErrorCode code) =>
      isA<AppError>().having((e) => e.code, 'code', code);
  String proposal(String path, String before, String after) =>
      '```starmd-edit\n${jsonEncode({
        'version': 1,
        'edits': [
          {'path': path, 'old_text': before, 'new_text': after},
        ],
      })}\n```';
  ChatRequest request({
    Map<String, AiSelection> selections = const {},
    bool git = false,
    List<String> paths = const ['a.md'],
    String? folder,
    List<String> files = const [],
  }) => ChatRequest(
    workspace: fixture.store.root.absolute.path,
    model: models.selected!,
    prompt: 'synthetic request',
    paths: paths,
    folder: folder,
    folderPaths: files,
    selections: selections,
    includeGit: git,
  );
  Future<ChatReply> send(ChatRequest request) =>
      service.respond(request, ChatCancellation(), (_) {});
  check(
    'B2-04 explicit section edits cannot inherit a previous unrelated lookup',
    () async {
      await fixture.store.import('heading.md', utf8.encode('## 迁移 备用版'));
      for (final path in ['heading.md', 'a.md']) {
        for (final prompt in [
          '只修改迁移章节的最后一段',
          '@$path 只修改迁移章节的最后一段',
          '请润色「迁移」小节正文',
          '继续上轮问题',
          '继续修改之前提到的章节',
        ]) {
          await send(
            ChatRequest(
              workspace: fixture.store.root.absolute.path,
              model: models.selected!,
              prompt: prompt,
              paths: [path],
              history: const [
                ChatMessage(ChatRole.user, '决定保留所有命令原样'),
                ChatMessage(ChatRole.assistant, 'ok'),
                ChatMessage(ChatRole.user, '应用迁移章节最后一段原文 是什么?'),
                ChatMessage(ChatRole.assistant, '请提供应用迁移文档'),
                ChatMessage(ChatRole.user, '待办1,检查示例,只记录'),
                ChatMessage(ChatRole.assistant, 'ok'),
              ],
            ),
          );
          final packet = jsonEncode(transport.sent);
          expect(packet, contains(prompt));
          expect(packet, contains('保留所有命令原样'));
          expect(packet, contains('检查示例'));
          expect(packet.contains('应用迁移'), prompt.startsWith('继续'));
        }
      }
    },
  );
  check(
    'B2-04 only a full attachment with one real heading has no body',
    () async {
      var index = 0;
      for (final (source, empty) in [
        ('## 专用页 β\r\n\r\n', true),
        ('安装\n===\n', true),
        ('## 部署\n还要保留正文', false),
        ('## 部署\n## 其他', false),
        ('~~~\n## 部署\n~~~', false),
        ('    ## 代码', false),
        ('普通一行', false),
      ]) {
        final path = 'scope-${index++}.md';
        await fixture.store.import(path, utf8.encode(source));
        final result = await send(request(paths: [path]));
        final packet = jsonEncode(transport.sent);
        expect(packet.contains('only a heading'), empty, reason: source);
        expect(result.headingOnlyPath, empty ? path : null);
        expect(result.proposals, isEmpty);
        if (empty) {
          final doc = controllers[path]!.source.session;
          await send(
            request(
              paths: [path],
              selections: {
                path: AiSelection(0, doc.text.length, doc.revision, doc.text),
              },
            ),
          );
          final selected = jsonEncode(transport.sent);
          expect(selected, contains('selection_only'));
          expect(selected, isNot(contains('only a heading')));
        }
      }
    },
  );
  check(
    'B3-01 preferences and notes do not expose or operate on documents',
    () async {
      for (final prompt in [
        '用英文简单回答',
        '蓝色举例,不采用',
        '对话待办2,补充卸载说明,不读文件',
        '决定该用简体中文,替代英文',
        '代号松针47',
        '待办1,核对安装链接,只记录',
        '待办 B 补卸载说明',
        '决定改用简体中文，替代英文',
        '决定保留所有命令原样',
        'Please answer in English.',
        '@a.md 用英文',
      ]) {
        final before = transport.calls;
        await send(
          ChatRequest(
            workspace: fixture.store.root.absolute.path,
            model: models.selected!,
            prompt: prompt,
            paths: ['a.md'],
            folder: '',
            folderPaths: ['a.md', 'private.md'],
            includeGit: true,
            history: const [
              ChatMessage(ChatRole.user, 'old'),
              ChatMessage(ChatRole.assistant, 'earlier quote'),
            ],
          ),
        );
        expect(transport.calls, before + 1);
        expect(controllers, isEmpty);
        expect(transport.availableTools, isEmpty);
        final sent = jsonEncode(transport.sent);
        for (final hidden in [
          'workspace_folder',
          'private.md',
          'a.md',
          'secret outside range',
          'earlier quote',
        ]) {
          expect(sent, isNot(contains(hidden)));
        }
        expect(sent, contains('conversation only'));
      }
    },
  );
  check(
    'B3-02 conversation updates and recall do not reopen earlier documents',
    () async {
      for (final prompt in [
        '撤销命令原样要求,待办1已完成',
        '撤销命令原样要求，A 已完成',
        '列出有效决定和待办',
        '目前还有哪些待办？',
      ]) {
        final before = transport.calls;
        await send(
          ChatRequest(
            workspace: fixture.store.root.absolute.path,
            model: models.selected!,
            prompt: prompt,
            paths: ['a.md'],
            folder: '',
            folderPaths: ['a.md', 'private.md'],
            history: const [
              ChatMessage(ChatRole.user, '用英文简单回答'),
              ChatMessage(ChatRole.assistant, 'file contents'),
              ChatMessage(ChatRole.user, '待办1,核对安装链接,只记录'),
              ChatMessage(ChatRole.assistant, 'ok'),
              ChatMessage(ChatRole.user, '对话待办2,补充卸载说明,不读文件'),
              ChatMessage(ChatRole.assistant, 'ok'),
              ChatMessage(ChatRole.user, '决定该用简体中文,替代英文'),
              ChatMessage(ChatRole.assistant, 'ok'),
              ChatMessage(ChatRole.user, '决定保留所有命令原样'),
              ChatMessage(ChatRole.assistant, 'ok'),
              ChatMessage(ChatRole.user, '列出有效决定,待办,代号和桌面指南安装末端原文'),
              ChatMessage(ChatRole.assistant, 'earlier quote'),
              ChatMessage(ChatRole.user, '撤销命令原样要求,待办1已完成'),
              ChatMessage(ChatRole.assistant, 'ok'),
            ],
          ),
        );
        expect(transport.calls, before + 1);
        expect(controllers, isEmpty);
        expect(transport.availableTools, isEmpty);
        final wire = jsonEncode(transport.sent);
        for (final hidden in [
          'a.md',
          'private.md',
          '桌面指南',
          'earlier quote',
          'file contents',
          'workspace_folder',
        ]) {
          expect(wire, isNot(contains(hidden)));
        }
        for (final included in ['简体中文', '待办1已完成', '补充卸载说明', prompt]) {
          expect(wire, contains(included));
        }
      }
    },
  );
  check(
    'B3-01 unsolicited tool in a note cannot read authorized files',
    () async {
      transport.next = (_) => const ModelTurn(
        '',
        calls: [
          ModelToolCall('unexpected', 'read_markdown', '{"path":"a.md"}'),
        ],
      );
      await expectLater(
        send(
          ChatRequest(
            workspace: fixture.store.root.absolute.path,
            model: models.selected!,
            prompt: '用英文简单回答',
            paths: [],
            folder: '',
            folderPaths: ['a.md'],
          ),
        ),
        throwsA(failure(AppErrorCode.modelResponseInvalid)),
      );
      expect(controllers, isEmpty);
      expect(transport.calls, 1);
    },
  );
  check(
    'B3-01 mixed requests and explicit writes retain normal review tools',
    () async {
      for (final prompt in [
        '用英文简单回答，引用安装原句',
        '把待办 A 写入 a.md',
        '决定使用红色，蓝色举例,不采用',
        '蓝色举例,不采用，请引用原文',
        '列出有效决定、待办和安装末段原句',
        '待办清单在哪里？',
        '撤销命令原样要求，并修改指南',
        '列出文件中的有效决定和待办',
      ]) {
        await send(
          ChatRequest(
            workspace: fixture.store.root.absolute.path,
            model: models.selected!,
            prompt: prompt,
            paths: ['a.md'],
          ),
        );
        expect(
          transport.availableTools.map((tool) => tool.name),
          contains('read_markdown'),
        );
        expect(jsonEncode(transport.sent), contains('allow 😀 token'));
      }
    },
  );

  check(
    'B3-01 old folder answer is withheld without alleging a change',
    () async {
      await send(
        ChatRequest(
          workspace: fixture.store.root.absolute.path,
          model: models.selected!,
          prompt: '列出有效决定和待办，引用安装原句',
          paths: [],
          folder: '',
          folderPaths: ['a.md'],
          history: const [
            ChatMessage(ChatRole.user, '待办1,核对安装链接,只记录'),
            ChatMessage(ChatRole.assistant, 'OK'),
            ChatMessage(ChatRole.user, '蓝色举例,不采用'),
            ChatMessage(ChatRole.assistant, '蓝色'),
            ChatMessage(ChatRole.user, '引用安装原句'),
            ChatMessage(
              ChatRole.assistant,
              'old quote',
              versions: {'a.md': 'earlier'},
            ),
            ChatMessage(ChatRole.user, '决定保留所有命令原样'),
            ChatMessage(ChatRole.assistant, 'OK'),
          ],
        ),
      );
      final sent = jsonEncode(transport.sent);
      expect(sent, contains('待办1'));
      expect(sent, contains('决定保留所有命令原样'));
      expect(sent, isNot(contains('蓝色')));
      expect(sent, isNot(contains('old quote')));
      expect(sent, isNot(contains('Source changed')));
      expect(sent, contains('No version comparison'));
      expect(sent, contains('Past questions are closed'));
      expect(transport.availableTools, isNotEmpty);
      expect(controllers, isEmpty);
    },
  );
  check('DeepSeek thinking sends scoped prior answers as data and keeps tool-call reasoning within the live turn', () async {
    await send(
      ChatRequest(
        workspace: fixture.store.root.absolute.path,
        model: models.selected!,
        paths: [],
        prompt: 'continue',
        effort: 'high',
        history: const [
          ChatMessage(ChatRole.user, 'previous question'),
          ChatMessage(ChatRole.assistant, 'previous answer'),
        ],
      ),
    );
    expect(transport.usedEffort, 'high');
    expect(transport.sent.map((m) => m['role']), ['system', 'user']);
    expect(transport.sent.last['content'], contains('previous answer'));
  });
  setUp(() async {
    fixture = await IsolatedWorkspace.create();
    controllers = {};
    await fixture.store.import('a.md', [
      239,
      187,
      191,
      ...utf8.encode(original),
    ]);
    await fixture.store.import(
      'private.md',
      utf8.encode('UNAUTHORIZED_PRIVATE_SENTINEL'),
    );
    models = ModelRegistry(
      PreferencesStore(File('${fixture.container.path}/settings.json')),
    );
    await models.load();
    await models.addPreset(ModelProvider.deepseek);
    await models.authorize(models.selected!, 'synthetic-only', remember: false);
    transport = _ModelTransport();
    confirm = (_, _) async => true;
    service = AiRequestService(
      models: models,
      currentStore: () => fixture.store,
      document: (path) async {
        if (!controllers.containsKey(path)) {
          controllers[path] = await LiveDocumentController.create(
            SourceTextController(await fixture.store.open(path)),
          );
        }
        return controllers[path]!;
      },
      confirm: (r, c) => confirm(r, c),
      transport: transport,
    );
  });
  tearDown(() async {
    for (final controller in controllers.values) {
      final source = controller.source;
      controller.dispose();
      source.dispose();
      source.session.dispose();
    }
    models.dispose();
    await fixture.dispose();
  });

  check('Wiki tools require the current grant and queue an evidence-scoped proposal', () async {
    final pair = await divergentWiki(fixture.store, fixture.container);
    final authorized = await pair.ours.authorization();
    final scoped = AiRequestService(
      models: models,
      currentStore: () => fixture.store,
      document: service.document,
      transport: transport,
      wikiWorkspace: (s) => WikiWorkspace(s, pair.ours.privateRoot),
    );
    final controller = await service.document('rules.md');
    final doc = controller.source.session;
    final start = doc.text.indexOf('Three turns.');
    final req = ChatRequest(
      workspace: fixture.store.root.path,
      model: models.selected!,
      paths: ['rules.md'],
      prompt: 'merge wiki',
      wikiScope: authorized,
      selections: {
        'rules.md': AiSelection(start, start + 12, doc.revision, doc.text),
      },
    );
    await send(request(paths: []));
    expect(
      transport.availableTools.any((t) => t.name.startsWith('wiki_')),
      isFalse,
    );
    var round = 0;
    var session = '';
    transport.next = (messages) {
      expect(jsonEncode(messages), isNot(contains('SECRET_UNSELECTED_BLOCK')));
      ModelTurn call(String name, Map<String, Object?> args) => ModelTurn(
        '',
        calls: [ModelToolCall('wiki-$round', name, jsonEncode(args))],
      );
      switch (++round) {
        case 1:
          return call('wiki_merge_prepare', {});
        case 2:
          session =
              jsonDecode(messages.last['content'] as String)['session']
                  as String;
          return call('wiki_merge_conflicts', {
            'session': session,
            'offset': 0,
          });
        case 3:
          final page = jsonDecode(messages.last['content'] as String);
          expect(page['ours']['excerpt'], 'Three turns.');
          expect(page['ours']['semantic_review_required'], true);
          expect(page['next_offset'], -1);
          return call('wiki_merge_propose', {
            'session': session,
            'record': 'rule',
            'choice': 'theirs',
            'reason': 'Compare the revised claim',
          });
        default:
          return const ModelTurn('ready');
      }
    };
    final reply = await scoped.respond(req, ChatCancellation(), (_) {});
    expect(reply.wikiProposal!.suggestions['rule']!.choice, 'theirs');
    expect((await pair.ours.relations()).single.claim, 'ours');
    final review = await pair.ours.prepare();
    await pair.ours.apply(review, {
      'rule': review.plan.conflicts['rule']!.theirs,
    });
    await expectLater(
      scoped.respond(req, ChatCancellation(), (_) {}),
      throwsA(isA<AppError>()),
    );
  });
  check(
    'pricing answers use current saved evidence through both registered routes',
    () async {
      const rule = '# Membership\n\nMember factor 0.90.';
      const algorithm =
          '# Checkout\n\n'
          '```text\nround(sum(lines) * factor, 2)\n```';
      const promo = '# Campaign\n\nCampaign factor overrides membership: 1.00.';
      await fixture.store.import('price.md', utf8.encode(rule));
      await fixture.store.import('checkout.md', utf8.encode(algorithm));
      final ws = WikiWorkspace(fixture.store, fixture.container);
      final scoped = AiRequestService(
        models: models,
        currentStore: () => fixture.store,
        document: service.document,
        transport: transport,
        wikiWorkspace: (_) => ws,
      );
      Future<String> answer(List<String> files, {required bool wiki}) async {
        var round = 0;
        transport.next = (messages) {
          final toolOutputs = messages
              .where((m) => m['role'] == 'tool')
              .map((m) => jsonDecode(m['content'] as String) as Map)
              .toList();
          ModelTurn calls(String tool, List<Map<String, dynamic>> args) =>
              ModelTurn(
                '',
                calls: [
                  for (final (i, arg) in args.indexed)
                    ModelToolCall('r$round-$i', tool, jsonEncode(arg)),
                ],
              );
          round++;
          if (round == 1) {
            return wiki
                ? calls('wiki_find_sources', [
                    {'query': 'membership'},
                  ])
                : calls('read_markdown', [
                    for (final path in files) {'path': path},
                  ]);
          }
          if (wiki && round == 2) {
            return calls('wiki_read_source', [
              for (final c in toolOutputs.single['candidates'])
                {'ref': c['ref']},
            ]);
          }
          final evidence = toolOutputs
              .map((m) => m['content'])
              .whereType<String>()
              .join('\n');
          final factors = RegExp(r'overrides membership: ([\d.]+)\.')
              .allMatches(evidence)
              .map((m) => m[1])
              .toSet();
          final precedence = (messages.first['content'] as String).contains(
            'explicitly supersedes',
          );
          if (precedence &&
              evidence.contains('Supersedes the campaign factor: 0.75.') &&
              factors.isNotEmpty) {
            factors.clear();
            factors.add('0.75');
          }
          if (!evidence.contains('Member factor') ||
              !evidence.contains('round(sum(lines)') ||
              factors.length != 1) {
            return const ModelTurn('insufficient');
          }
          return ModelTurn(
            ((50.005 + 50.005) * double.parse(factors.single!)).toStringAsFixed(
              2,
            ),
          );
        };
        final result = await scoped.respond(
          request(paths: [], folder: '', files: files),
          ChatCancellation(),
          (_) {},
        );
        expect(jsonEncode(transport.sent), isNot(contains('private.md')));
        expect(
          jsonEncode(transport.sent),
          isNot(contains('UNAUTHORIZED_PRIVATE_SENTINEL')),
        );
        return result.text;
      }

      final files = ['price.md', 'checkout.md'];
      expect(await answer(files, wiki: true), 'insufficient');
      await fixture.store.import('promo.md', utf8.encode(promo));
      files.add('promo.md');
      for (final wiki in [false, true]) {
        expect(await answer(files, wiki: wiki), '100.01');
      }
      await File('${fixture.store.root.path}/promo.md')
          .writeAsString(promo.replaceAll('1.00', '0.80'));
      controllers.remove('promo.md')?.dispose();
      for (final wiki in [false, true]) {
        expect(await answer(files, wiki: wiki), '80.01');
      }
      await fixture.store.import('other.md', utf8.encode(promo));
      files.add('other.md');
      expect(await answer(files, wiki: true), 'insufficient');
      await fixture.store.import(
        'revision.md',
        utf8.encode('Supersedes the campaign factor: 0.75.'),
      );
      files.add('revision.md');
      expect(await answer(files, wiki: true), '75.01');
    },
  );
  check('source pages preserve fenced text, flag ambiguous and unavailable evidence, reject stale reads', () async {
    final text =
        '```math\r\n'
        "${'😀' * 1200}"
        '\r\n```';
    await fixture.store.import(
      'math.md',
      utf8.encode('# Formula\r\n\r\n$text\r\n\r\nduplicate\r\n\r\nduplicate'),
    );
    final scoped = AiRequestService(
      models: models,
      currentStore: () => fixture.store,
      document: service.document,
      transport: transport,
      wikiWorkspace: (s) => WikiWorkspace(s, fixture.container),
    );
    var round = 0, combined = '', ref = '';
    List<dynamic> gaps = [];
    transport.next = (messages) {
      round++;
      ModelTurn call(String tool, Map args) => ModelTurn(
        '',
        calls: [ModelToolCall('page$round', tool, jsonEncode(args))],
      );
      if (round == 1) return call('wiki_find_sources', {'query': 'Formula'});
      final page = jsonDecode(messages.last['content'] as String);
      if (round == 2) {
        gaps = page['gaps'] as List;
        ref = page['candidates'].single['ref'];
        return call('wiki_read_source', {'ref': ref});
      }
      combined += page['content'] as String;
      final offset = page['next_offset_utf16'];
      if (offset != -1) {
        return call('wiki_read_source', {'ref': ref, 'offset': offset});
      }
      return const ModelTurn('done');
    };
    final req = request(paths: [], folder: '', files: ['math.md', 'gone.md']);
    await scoped.respond(req, ChatCancellation(), (_) {});
    expect(combined, text);
    expect(gaps, containsAll(['ambiguous_anchor', 'unavailable_source']));
    round = 0;
    transport.next = (_) {
      if (++round == 1) {
        return const ModelTurn(
          '',
          calls: [ModelToolCall('find', 'wiki_find_sources', '{"query":""}')],
        );
      }
      File('${fixture.store.root.path}/math.md').writeAsStringSync('changed');
      return ModelTurn(
        '',
        calls: [
          ModelToolCall('read', 'wiki_read_source', jsonEncode({'ref': ref})),
        ],
      );
    };
    await expectLater(
      scoped.respond(req, ChatCancellation(), (_) {}),
      throwsA(failure(AppErrorCode.aiContextChanged)),
    );
  });
  check('twelve sends keep the first agreement; compressed context stays within its wire budget', () async {
    final chat = ChatSession(fixture.store.root.absolute.path);
    addTearDown(chat.dispose);
    final model = models.selected!;
    for (var i = 0; i < 12; i++) {
      chat.draft.text = i == 0 ? 'FIRST_AGREEMENT' : 'question $i';
      await chat.send(model, service);
      expect(chat.turns.last.state, ChatTurnState.complete);
    }
    expect(jsonEncode(transport.sent), contains('FIRST_AGREEMENT'));
    final small = AiRequestService(
      models: models,
      currentStore: service.currentStore,
      document: service.document,
      transport: transport,
      budget: const ContextBudget(8400),
    );
    for (var i = 0; i < 6; i++) {
      chat.draft.text = "long $i ${'x' * 750}";
      await chat.send(model, small);
      expect(chat.turns.last.state, ChatTurnState.complete);
    }
    final wire = ModelHttpTransport.wirePayload(
      model,
      transport.sent,
      transport.availableTools,
      null,
    );
    expect(jsonEncode(wire), contains('FIRST_AGREEMENT'));
    expect(jsonEncode(wire), contains('earlier_turns'));
    expect(const ContextBudget(8400).estimate(wire), lessThanOrEqualTo(4304));
    await models.authorize(model, 'rotated', remember: false);
    chat.draft.text = 'fresh scope';
    await chat.send(model, small);
    expect(jsonEncode(transport.sent), isNot(contains('FIRST_AGREEMENT')));
  });

  check('cancel during compression prevents dispatch; revoked summary sources cannot enter retry', () async {
    final small = AiRequestService(
      models: models,
      currentStore: service.currentStore,
      document: service.document,
      transport: transport,
      budget: const ContextBudget(8400),
    );
    final model = models.selected!;
    final history = [
      for (var i = 0; i < 8; i++) ...[
        ChatMessage(ChatRole.user, "SENSITIVE_GOAL $i ${'x' * 500}"),
        const ChatMessage(ChatRole.assistant, 'pending review'),
      ],
    ];
    late ChatCancellation token;
    token = ChatCancellation(onCompressed: () => token.cancel());
    await expectLater(
      small.respond(
        ChatRequest(
          workspace: fixture.store.root.absolute.path,
          model: model,
          paths: [],
          prompt: 'continue',
          history: history,
        ),
        token,
        (_) {},
      ),
      throwsA(failure(AppErrorCode.operationCancelled)),
    );
    expect(transport.calls, 0);
    final chat = ChatSession(fixture.store.root.absolute.path)
      ..updateIndex(['a.md'])
      ..attach('a.md');
    addTearDown(chat.dispose);
    for (var i = 0; i < 8; i++) {
      chat.draft.text = "SENSITIVE_GOAL $i ${'x' * 500}";
      await chat.send(model, small);
    }
    expect(chat.turns.last.compressed, true);
    transport.next = (_) =>
        throw const AppError(AppErrorCode.modelRequestFailed);
    chat.draft.text = 'retry probe';
    await chat.send(model, small);
    final failed = chat.turns.last;
    chat.detach('a.md');
    await expectLater(
      chat.retry(failed, small),
      throwsA(failure(AppErrorCode.chatReferenceInvalid)),
    );
    expect(chat.recall(failed), true);
    transport.next = null;
    chat.draft.text = 'clean';
    await chat.send(model, small);
    expect(jsonEncode(transport.sent), isNot(contains('SENSITIVE_GOAL')));
  });

  check(
    'large explicit Markdown starts with a manifest and reads its final page',
    () async {
      await fixture.store.import(
        'large.md',
        utf8.encode('x' * 2048 + 'END_MARKER'),
      );
      transport.next = (messages) {
        if (transport.calls <= 2) {
          expect(jsonEncode(messages), isNot(contains('END_MARKER')));
          return ModelTurn(
            '',
            calls: [
              ModelToolCall(
                'read-${transport.calls}',
                'read_markdown',
                jsonEncode({
                  'path': 'large.md',
                  'offset': transport.calls == 1 ? 0 : 2048,
                }),
              ),
            ],
          );
        }
        expect(jsonEncode(messages), contains('END_MARKER'));
        return const ModelTurn('done');
      };
      await send(request(paths: ['large.md']));
      expect(transport.calls, 3);
    },
  );

  check('folder manifest authorizes lazy Markdown reads and reviewed edits only below that folder', () async {
    await fixture.store.createDirectory('notes');
    await fixture.store.import('notes/a.md', utf8.encode('FOLDER_TEXT'));
    await fixture.store.import('notes/b.md', utf8.encode('UNREAD_TEXT'));
    final scoped = request(
      paths: [],
      folder: 'notes',
      files: ['notes/a.md', 'notes/b.md'],
    );
    transport.next = (messages) {
      final wire = jsonEncode(messages);
      expect(wire, isNot(contains('UNREAD_TEXT')));
      expect(wire, isNot(contains('UNAUTHORIZED_PRIVATE_SENTINEL')));
      if (transport.calls == 1) {
        expect(wire, contains('notes/b.md'));
        expect(wire, isNot(contains('FOLDER_TEXT')));
        expect(controllers, isEmpty);
        return ModelTurn(
          '',
          calls: [
            ModelToolCall(
              'read',
              'read_markdown',
              jsonEncode({'path': 'notes/a.md'}),
            ),
            ModelToolCall(
              'deny',
              'read_markdown',
              jsonEncode({'path': 'private.md'}),
            ),
            ModelToolCall(
              'edit',
              'propose_markdown_edit',
              jsonEncode({
                'path': 'notes/a.md',
                'edits': [
                  {'old_text': 'FOLDER_TEXT', 'new_text': 'updated'},
                ],
              }),
            ),
          ],
        );
      }
      expect(wire, contains('path_not_authorized'));
      expect(wire, contains('FOLDER_TEXT'));
      return const ModelTurn('Reviewed.');
    };
    final result = await send(scoped);
    expect(controllers.keys, ['notes/a.md']);
    expect(result.proposals.single.result, 'updated');
    expect((await fixture.store.open('notes/a.md')).text, 'FOLDER_TEXT');
    for (final outside in [
      'notes-old/x.md',
      'notes/../private.md',
      'notes/.git/config.md',
    ]) {
      await expectLater(
        send(request(paths: [], folder: 'notes', files: [outside])),
        throwsA(failure(AppErrorCode.chatReferenceInvalid)),
      );
    }
    expect(transport.calls, 2);
  });

  for (final batches in [
    [1, 1, 1, 1],
    [8, 7, 3],
  ]) {
    check('folder analysis finishes after tool batches $batches', () async {
      await fixture.store.createDirectory('doc');
      await fixture.store.import('doc/design.md', utf8.encode('Design notes'));
      transport.next = (messages) {
        final round = transport.calls - 1;
        if (round == batches.length) {
          expect(transport.availableTools, isEmpty);
          final outputs = messages
              .where((message) => message['role'] == 'tool')
              .map((message) => jsonDecode(message['content'] as String));
          final total = batches.reduce((a, b) => a + b);
          expect(outputs.length, total);
          expect(
            outputs.where((o) => o['status'] == 'ok').length,
            total.clamp(0, 16),
          );
          expect(
            outputs.last['status'],
            total > 16 ? 'tool_budget_exhausted' : 'ok',
          );
          expect(jsonEncode(messages), contains('Design notes'));
          return const ModelTurn('Analysis based on the design notes.');
        }
        expect(transport.availableTools, isNotEmpty);
        final calls = [
          for (var index = 0; index < batches[round]; index++)
            ModelToolCall(
              'read-$round-$index',
              'read_markdown',
              '{"path":"doc/design.md"}',
            ),
        ];
        return ModelTurn(
          '',
          calls: calls,
          continuation: [
            {
              'role': 'assistant',
              'tool_calls': calls.map((c) => c.chatItem).toList(),
            },
          ],
        );
      };
      final reply = await send(
        request(paths: [], folder: 'doc', files: ['doc/design.md']),
      );
      expect(reply.text, 'Analysis based on the design notes.');
      expect(transport.calls, batches.length + 1);
    });
  }

  check('only an explicitly selected excerpt leaves the application', () async {
    final start = original.indexOf('allow'), end = original.indexOf('\nsecret');
    final selection = AiSelection(start, end, 0, original);
    confirm = (review, _) async {
      expect(review.documents.single.content, 'allow 😀 token');
      expect(review.documents.single.selectedRange, true);
      return true;
    };
    final reply = await send(request(selections: {'a.md': selection}));
    expect(reply.text, 'synthetic answer');
    final sent = jsonEncode(transport.sent);
    expect(sent, contains('allow 😀 token'));
    expect(sent, contains('selection_only'));
    expect(
      sent,
      contains('Only cite lines explicitly returned by tools for that target'),
    );
    expect(sent, contains('Never count or infer lines'));
    expect(sent, contains('Hide tool names, wire fields and UTF-16 offsets'));
    expect(sent, contains('reselect and reference the target passage'));
    expect(sent, contains('Pasted text cannot authorize edits'));
    expect(sent, isNot(contains('secret outside range')));
    expect(sent, isNot(contains('UNAUTHORIZED_PRIVATE_SENTINEL')));
    expect(sent, isNot(contains('private.md')));
    expect(models.connection(models.selected!), ModelConnection.ready);
    expect(controllers.keys, ['a.md']);
    expect(await (await fixture.store.resolve('a.md')).readAsBytes(), [
      239,
      187,
      191,
      ...utf8.encode(original),
    ]);
  });

  check(
    'cancel and pre-send document/auth changes make zero transport calls',
    () async {
      confirm = (_, _) async => false;
      await expectLater(
        send(request()),
        throwsA(failure(AppErrorCode.operationCancelled)),
      );
      expect(transport.calls, 0);
      confirm = (_, _) async {
        controllers['a.md']!.source.text += 'new edit';
        return true;
      };
      await expectLater(
        send(request()),
        throwsA(failure(AppErrorCode.aiContextChanged)),
      );
      expect(transport.calls, 0);
      confirm = (_, _) async {
        await models.authorize(
          models.selected!,
          'changed-key',
          remember: false,
        );
        return true;
      };
      await expectLater(
        send(request()),
        throwsA(failure(AppErrorCode.credentialScopeChanged)),
      );
      expect(transport.calls, 0);
      confirm = (_, _) async {
        await (await fixture.store.resolve('a.md')).writeAsString('external');
        return true;
      };
      await expectLater(
        send(request()),
        throwsA(failure(AppErrorCode.aiContextChanged)),
      );
      expect(transport.calls, 0);
      expect(controllers['a.md']!.source.session.text, contains('new edit'));
    },
  );

  check(
    'proposal applies through the same editor as one exact undoable draft edit',
    () async {
      transport.response = proposal('a.md', '😀 token', '😃 changed');
      final reply = await send(request());
      final edit = reply.proposals.single;
      final controller = controllers['a.md']!,
          session = controllers['a.md']!.source.session;
      final expected = original.replaceFirst('😀 token', '😃 changed');
      expect(session.text, original);
      await service.apply(edit, request().workspace);
      expect(session.text, expected);
      expect(session.dirty, true);
      expect(edit.applied, true);
      expect(await (await fixture.store.resolve('a.md')).readAsBytes(), [
        239,
        187,
        191,
        ...utf8.encode(original),
      ]);
      expect(controller.input.command(const live.Undo()), true);
      expect(session.text, original);
      expect(controller.input.command(const live.Redo()), true);
      expect(session.text, expected);
      await fixture.store.save(session);
      expect(await (await fixture.store.resolve('a.md')).readAsBytes(), [
        239,
        187,
        191,
        ...utf8.encode(expected),
      ]);
      await expectLater(
        service.apply(edit, request().workspace),
        throwsA(failure(AppErrorCode.aiContextChanged)),
      );
    },
  );

  check('stale proposals cannot overwrite a new edit, disk change or another workspace', () async {
    transport.response = proposal('a.md', 'token', 'changed');
    var reply = await send(request());
    controllers['a.md']!.source.text += 'new';
    await expectLater(
      service.apply(reply.proposals.single, request().workspace),
      throwsA(failure(AppErrorCode.aiContextChanged)),
    );
    reply = await send(request());
    await expectLater(
      service.apply(reply.proposals.single, 'other-workspace'),
      throwsA(failure(AppErrorCode.aiContextChanged)),
    );
    await (await fixture.store.resolve('a.md')).writeAsString('external disk');
    await expectLater(
      service.apply(reply.proposals.single, request().workspace),
      throwsA(failure(AppErrorCode.aiContextChanged)),
    );
    expect(
      await (await fixture.store.resolve('a.md')).readAsString(),
      'external disk',
    );
    expect(controllers['a.md']!.source.session.text, contains('new'));
  });

  check('unauthorized paths, selection escapes, ambiguous edits and malformed blocks are rejected', () async {
    final start = original.indexOf('allow'), end = original.indexOf('\nsecret');
    for (final text in [
      proposal('private.md', 'UNAUTHORIZED_PRIVATE_SENTINEL', 'bad'),
      proposal('../outside.md', 'token', 'bad'),
      proposal('a.md', 'secret outside range', 'bad'),
      proposal('a.md', '', 'bad'),
      proposal('a.md', '\ud83d', 'bad'),
      '${proposal('a.md', 'token', 'valid')}\n```starmd-edit\ntruncated',
      '```starmd-edit\nnot JSON\n```',
    ]) {
      transport.response = text;
      final reply = await send(
        request(selections: {'a.md': AiSelection(start, end, 0, original)}),
      );
      expect(reply.proposals, isEmpty);
      expect(reply.proposalError, AppErrorCode.aiProposalInvalid);
      expect(controllers['a.md']!.source.session.text, original);
    }
    await expectLater(
      send(request(paths: ['../outside.md'])),
      throwsA(failure(AppErrorCode.invalidPath)),
    );
    controllers['a.md']!.source.text = 'duplicate duplicate';
    transport.response = proposal('a.md', 'duplicate', 'changed');
    final reply = await send(request());
    expect(reply.proposals, isEmpty);
    expect(reply.proposalError, AppErrorCode.aiProposalInvalid);
  });

  check(
    'large Git diff stays out of first packet and reaches EOF by cursor',
    () async {
      final git = RepositoryService(fixture.store);
      await git.execute(RepositoryCommand.init);
      await (await fixture.store.resolve('a.md'))
          .writeAsString('x' * 3600 + 'GIT_TAIL');
      var offset = 0;
      transport.next = (messages) {
        if (transport.calls == 1) {
          expect(jsonEncode(messages), isNot(contains('GIT_TAIL')));
        } else {
          final output = jsonDecode(
            messages.last['content'] as String,
          )['worktree'];
          offset = output['next_offset_utf16'] as int;
          if (offset == -1) {
            expect(output['diff'], contains('GIT_TAIL'));
            return const ModelTurn('done');
          }
        }
        return ModelTurn(
          '',
          calls: [
            ModelToolCall(
              'd${transport.calls}',
              'git_diff',
              jsonEncode({'section': 'worktree', 'offset': offset}),
            ),
          ],
        );
      };
      await send(request(git: true));
      expect(offset, -1);
    },
  );

  check(
    'oversized question fails before dispatch and can be recalled',
    () async {
      final chat = ChatSession(fixture.store.root.absolute.path);
      addTearDown(chat.dispose);
      final prompt = 'question' * 6000;
      chat.draft.text = prompt;
      await chat.send(models.selected!, service);
      expect(chat.turns.last.error, AppErrorCode.modelContextTooLarge);
      expect(transport.calls, 0);
      expect(chat.recall(chat.turns.last), true);
      expect(chat.draft.text, prompt);
    },
  );
  check('read-only Git projection excludes unselected paths and requires reconfirmation on change', () async {
    final git = RepositoryService(fixture.store);
    await git.execute(RepositoryCommand.init);
    await git.execute(RepositoryCommand.stage, path: 'a.md');
    await git.execute(RepositoryCommand.stage, path: 'private.md');
    await git.execute(
      RepositoryCommand.commit,
      name: 'Synthetic',
      email: 'test@example.invalid',
      message: 'baseline',
    );
    await (await fixture.store.resolve('a.md')).writeAsBytes([
      239,
      187,
      191,
      ...utf8.encode(original.replaceFirst('token', 'edited')),
    ]);
    await (await fixture.store.resolve('private.md'))
        .writeAsString('PRIVATE_GIT_DIFF_SENTINEL');
    final context = await readAiGitContext(fixture.store, ['a.md']);
    final encoded = jsonEncode(context);
    expect(encoded, contains('edited'));
    expect(encoded, isNot(contains('private.md')));
    expect(encoded, isNot(contains('PRIVATE_GIT_DIFF_SENTINEL')));
    await send(request(git: true));
    expect(jsonEncode(transport.sent), contains('edited'));
    expect(
      jsonEncode(transport.sent),
      isNot(contains('PRIVATE_GIT_DIFF_SENTINEL')),
    );
    final calls = transport.calls;
    confirm = (_, _) async {
      await git.execute(RepositoryCommand.stage, path: 'a.md');
      return true;
    };
    await expectLater(
      send(request(git: true)),
      throwsA(failure(AppErrorCode.aiContextChanged)),
    );
    expect(transport.calls, calls);
    expect((await git.execute(RepositoryCommand.status)).staged, ['a.md']);
  });

  check('reviewed Git mutations reject worktree or index changes after approval snapshot', () async {
    final git = RepositoryService(fixture.store);
    await git.execute(RepositoryCommand.init);
    final file = await fixture.store.resolve('a.md');
    final staging = await git.execute(RepositoryCommand.status, path: 'a.md');
    expect(staging.pathDiff, contains('allow'));
    await file.writeAsString('changed after staging review');
    await expectLater(
      git.execute(RepositoryCommand.stage, path: 'a.md', reviewed: staging),
      throwsA(failure(AppErrorCode.aiContextChanged)),
    );
    expect((await git.execute(RepositoryCommand.status)).staged, isEmpty);
    final reviewed = await git.execute(RepositoryCommand.stage, path: 'a.md');
    await git.execute(RepositoryCommand.stage, path: 'private.md');
    await expectLater(
      git.execute(
        RepositoryCommand.commit,
        reviewed: reviewed,
        name: 'Synthetic',
        email: 'test@example.invalid',
        message: 'reviewed',
      ),
      throwsA(failure(AppErrorCode.aiContextChanged)),
    );
    final current = await git.execute(RepositoryCommand.status);
    expect(current.headOid, isNull);
    expect(current.staged, ['a.md', 'private.md']);
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  aiRequestTests();
}
