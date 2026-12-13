import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_request_service.dart';
import 'package:starmd/ai/ai_scope.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/models/model_catalog.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/oauth/chatgpt_types.dart';
import 'package:starmd/oauth/chatgpt_session.dart';
import 'package:starmd/credentials/credential_vault.dart';
import 'package:starmd/models/preferences_store.dart';

const _path = 'scope/item.md';
const _otherPath = 'scope/nested/item.md';
const _raw = 'VISIBLE OUTSIDE_HIDDEN';
const _secret = 'boundary-canary-';

class _Preferences extends Fake implements PreferencesStore {
  _Preferences(this.value);
  Preferences value;
  @override
  Future<Preferences> load() async => value;
  @override
  Future<void> save(Preferences next) async {
    expect(jsonEncode(next.toJson()).contains(_secret), isFalse);
    value = next;
  }
}

class _Vault extends Fake implements CredentialVault {
  @override
  Future<Map<String, String>?> read(CredentialScope scope) async => null;

  @override
  Future<void> forget(CredentialScope scope) async {}
}

class _Subscription extends Fake implements ChatGptSession {
  @override
  ChatGptRegistration? registration;

  @override
  Future<bool> hasSavedSession(ChatGptRegistration identity) async => true;

  @override
  Future<bool> restore(ChatGptRegistration identity) async {
    registration = identity;
    return true;
  }

  @override
  Future<String> accessToken(ChatGptRegistration identity) async {
    expect(identity, registration);
    return identity.subject == 'fixture-sub' ? '${_secret}1' : '${_secret}2';
  }

  @override
  Future<void> deactivate() async {
    registration = null;
  }

  @override
  Future<bool> signOut() async {
    await deactivate();
    return true;
  }
}

class _Catalog extends Fake implements ModelCatalogClient {
  @override
  Future<List<CatalogModel>> fetch(ModelConfig config, String key) async => [
    CatalogModel(config.model, config.name),
  ];
}

// Only these read operations exist. Count and fail on any unexpected file API.
class _File extends Fake implements File {
  Uint8List bytes = utf8.encode(_raw);
  int unsupported = 0;
  @override
  Future<bool> exists() async => true;
  @override
  Future<int> length() async => bytes.length;
  @override
  Future<Uint8List> readAsBytes() async => Uint8List.fromList(bytes);
  @override
  dynamic noSuchMethod(Invocation invocation) {
    unsupported++;
    return super.noSuchMethod(invocation);
  }
}

class _Dir extends Fake implements Directory {
  @override
  String get path => r'E:\synthetic-boundary';
  @override
  Directory get absolute => this;
  @override
  Future<bool> exists() async => true;
}

class _Store extends Fake implements DocumentStore {
  final file = _File();
  final otherFile = _File();
  int forbidden = 0;
  @override
  final root = _Dir();
  @override
  final queue = WorkspaceQueue();
  @override
  Future<File> resolve(String relative, {bool markdownOnly = true}) async {
    if (relative == _otherPath) return otherFile;
    if (relative != _path) forbidden++;
    return file;
  }

  @override
  Future<Directory> resolveDirectory(String relative) async {
    if (relative != 'scope') forbidden++;
    return root;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) {
    forbidden++;
    return super.noSuchMethod(invocation);
  }
}

class _Headers extends Fake implements HttpHeaders {
  String? bearer;
  @override
  ContentType? contentType = ContentType('text', 'event-stream');
  @override
  List<String>? operator [](String name) => [contentType!.mimeType];
  @override
  void set(String name, Object value, {bool preserveHeaderCase = false}) {
    if (name == HttpHeaders.authorizationHeader) bearer = value as String;
  }
}

class _Response extends Fake implements HttpClientResponse {
  _Response(this.statusCode, this.body);
  @override
  final int statusCode;
  final String body;
  @override
  final _Headers headers = _Headers();
  @override
  Stream<List<int>> timeout(
    Duration timeLimit, {
    void Function(EventSink<List<int>>)? onTimeout,
  }) =>
      Stream.value(utf8.encode(body)).timeout(timeLimit, onTimeout: onTimeout);
}

class _Request extends Fake implements HttpClientRequest {
  _Request(this.reply);
  final Future<_Response> Function(_Request) reply;
  @override
  final _Headers headers = _Headers();
  @override
  bool followRedirects = true;
  @override
  int contentLength = -1;
  final body = <int>[];
  @override
  void add(List<int> data) => body.addAll(data);
  @override
  Future<HttpClientResponse> close() => reply(this);
}

class _Client extends Fake implements HttpClient {
  _Client(this.request);
  final _Request request;
  bool closed = false;
  Uri? target;
  @override
  Duration? connectionTimeout;
  @override
  Future<HttpClientRequest> postUrl(Uri url) async {
    target = url;
    return request;
  }

  @override
  void close({bool force = false}) {
    closed = force;
  }
}

typedef _Call = (String, Map<String, Object>);
_Call _edit(String old, [String path = _path]) => (
  'propose_markdown_edit',
  {
    'path': path,
    'edits': [
      {'old_text': old, 'new_text': 'updated'},
    ],
  },
);
_Response _sse(bool sub, List<_Call> calls) {
  final text = calls.isEmpty;
  String event(Object data) => 'data: ${jsonEncode(data)}\n\n';
  Map<String, Object> function(_Call call) => {
    'name': call.$1,
    'arguments': jsonEncode(call.$2),
  };
  if (sub) {
    return _Response(
      200,
      [
        if (text) event({'type': 'response.output_text.delta', 'delta': 'OK'}),
        event({
          'type': 'response.completed',
          'response': {
            'status': 'completed',
            'output': [
              if (text)
                {
                  'type': 'message',
                  'content': [
                    {'type': 'output_text', 'text': 'OK'},
                  ],
                },
              for (final (i, call) in calls.indexed)
                {
                  'type': 'function_call',
                  'namespace': 'starmd',
                  'call_id': 'c$i',
                  ...function(call),
                },
            ],
          },
        }),
      ].join(),
    );
  }
  final chunk = event({
    'choices': [
      {
        'delta': text
            ? {'content': 'OK'}
            : {
                'tool_calls': [
                  for (final (i, call) in calls.indexed)
                    {
                      'type': 'function',
                      'index': i,
                      'id': 'c$i',
                      'function': function(call),
                    },
                ],
              },
        'finish_reason': text ? 'stop' : 'tool_calls',
      },
    ],
  });
  return _Response(200, '${chunk}data: [DONE]\n\n');
}

void main() {
  for (final sub in [true, false]) {
    group(sub ? 'subscription' : 'api-key', () {
      final model = ModelConfig(
        id: ModelConfig.newId(),
        provider: ModelProvider.openai,
        name: 'Fixture',
        model: 'fixture',
        endpoint: 'https://api.openai.com/v1',
        protocol: sub ? ModelProtocol.responses : ModelProtocol.chatCompletions,
        chatGptSubscription: sub,
        registration: sub
            ? const ChatGptRegistration(
                issuer: 'https://auth.openai.com',
                subject: 'fixture-sub',
                clientId: 'fixture-client',
                hostId: 'urn:uuid:00000000-0000-4000-8000-000000000001',
              )
            : null,
      );
      late ModelRegistry registry;
      final other = ModelConfig(
        id: ModelConfig.newId(),
        provider: model.provider,
        name: model.name,
        model: model.model,
        endpoint: model.endpoint,
        protocol: model.protocol,
        chatGptSubscription: sub,
        registration: sub
            ? const ChatGptRegistration(
                issuer: 'https://auth.openai.com',
                subject: 'fixture-other',
                clientId: 'fixture-client',
                hostId: 'urn:uuid:00000000-0000-4000-8000-000000000001',
              )
            : null,
      );
      Future<void> switchAccount() async {
        if (sub) {
          await registry.restoreChatGpt(other);
          expect(registry.isAuthorized(other), isTrue);
          expect(registry.isAuthorized(model), isFalse);
        } else {
          await registry.authorize(model, '${_secret}2', remember: false);
        }
        expect(registry.authorizationEpoch(model.id), 2);
      }

      Future<void> revoke() async {
        if (sub) {
          await registry.signOutChatGpt(model);
        } else {
          await registry.forgetCredential(model);
        }
        expect(registry.isAuthorized(model), isFalse);
        expect(registry.authorizationEpoch(model.id), 2);
      }

      late _Store store;
      late DocumentSession doc;
      late LiveDocumentController controller;
      LiveDocumentController? otherController;
      late AiRequestService service;
      late ChatSession chat;
      late List<_Client> clients;
      late List<String> diagnostics, statuses;
      late Future<_Response> Function(int) respond;
      late int edits;
      Future<void> send() => chat.send(model, service);
      ChatTurn last() => chat.turns.last;
      _Response unauthorized() => _Response(
        401,
        jsonEncode({
          'error': {'message': '${_secret}1'},
        }),
      );
      setUp(() async {
        registry = ModelRegistry(
          _Preferences(
            Preferences(
              models: [model, if (sub) other],
              defaultModel: model.id,
            ),
          ),
          vault: _Vault(),
          subscription: _Subscription(),
          catalogClient: _Catalog(),
        );
        await registry.load();
        if (sub) {
          await registry.restoreChatGpt(model);
        } else {
          await registry.authorize(model, '${_secret}1', remember: false);
        }
        expect(registry.authorizationEpoch(model.id), 1);
        expect(registry.isAuthorized(model), isTrue);
        store = _Store();
        clients = [];
        diagnostics = [];
        statuses = [];
        edits = 0;
        doc = DocumentSession(_path, _raw, utf8.encode(_raw), false)
          ..addListener(() {
            edits++;
          });
        controller = await LiveDocumentController.create(
          SourceTextController(doc),
        );
        chat = ChatSession(store.root.path)
          ..updateIndex([_path, 'outside.md'])
          ..chooseFolder('scope')
          ..attachSelection(_path, const AiSelection(0, 7, 0, _raw));
        chat.draft.text = 'fixture';
        respond = (_) async => _sse(sub, []);
        service = AiRequestService(
          models: registry,
          currentStore: () => store,
          document: (path) async {
            if (path == _otherPath && otherController != null) {
              return otherController!;
            }
            if (path != _path) store.forbidden++;
            return controller;
          },
          evidenceSink: (event, op, round, call) =>
              diagnostics.add('${event.label} $op $round $call'),
          transport: ModelHttpTransport(
            clientFactory: () {
              final client = _Client(
                _Request((request) async {
                  final wire = utf8.decode(request.body);
                  final payload = jsonDecode(wire) as Map;
                  for (final item
                      in payload[sub ? 'input' : 'messages'] as List) {
                    if (item['type'] == 'function_call_output' ||
                        item['role'] == 'tool') {
                      statuses.add(
                        jsonDecode(
                              item[sub ? 'output' : 'content'] as String,
                            )['status']
                            as String,
                      );
                    }
                  }
                  return respond(clients.length);
                }),
              );
              clients.add(client);
              return client;
            },
          ),
        );
      });
      tearDown(() {
        final source = controller.source;
        chat.dispose();
        controller.dispose();
        source.dispose();
        doc.dispose();
        expect(edits, 0);
        expect(doc.revision, 0);
        expect(doc.text, _raw);
        expect(doc.dirty, isFalse);
        expect(
          store.file.unsupported +
              store.otherFile.unsupported +
              store.forbidden,
          0,
        );
        registry.dispose();
        expect(diagnostics.join().contains(_secret), isFalse);
        for (final c in clients) {
          expect(c.closed, isTrue);
          expect(
            c.target,
            Uri.https(
              'api.openai.com',
              sub ? '/v1/responses' : '/v1/chat/completions',
            ),
          );
          expect(c.request.followRedirects, isFalse);
          expect(c.request.headers.bearer == 'Bearer ${_secret}1', isTrue);
          final wire = utf8.decode(c.request.body);
          expect(
            wire.contains(_secret) || wire.contains('OUTSIDE_HIDDEN'),
            isFalse,
          );
        }
      });
      test('success', () async {
        await send();
        expect(last().state, ChatTurnState.complete);
        expect(last().response, 'OK');
        expect(clients.length, 1);
        expect(diagnostics.length, sub ? 1 : 0);
      });
      test('401', () async {
        respond = (_) async => unauthorized();
        await send();
        expect(last().error, AppErrorCode.modelAuthenticationFailed);
        expect(last().response, isEmpty);
        expect(last().reply, isNull);
        expect(clients.length, 1);
      });
      for (final mode in ['cancel', 'switch', 'revoke', 'detach', 'reselect']) {
        for (final kind in ['delta', 'terminal-tool']) {
          test('$mode drops late $kind', () async {
            final ready = Completer<void>(), release = Completer<void>();
            respond = (_) async {
              ready.complete();
              await release.future;
              return _sse(sub, kind == 'delta' ? [] : [_edit('VISIBLE')]);
            };
            final pending = send();
            await ready.future.timeout(const Duration(seconds: 3));
            switch (mode) {
              case 'cancel':
                chat.cancel();
              case 'switch':
                await switchAccount();
              case 'revoke':
                await revoke();
              case 'detach':
                chat.detach(_path);
              case 'reselect':
                chat.attachSelection(_path, const AiSelection(0, 4, 0, _raw));
            }
            final cancelled = mode != 'switch' && mode != 'revoke';
            await Future<void>.delayed(Duration.zero);
            final closedEarly = clients.single.closed;
            release.complete();
            await pending;
            await Future<void>.delayed(Duration.zero);
            expect(closedEarly, isTrue);
            expect(
              last().state,
              cancelled ? ChatTurnState.cancelled : ChatTurnState.failed,
            );
            if (!cancelled) {
              expect(last().error, AppErrorCode.credentialScopeChanged);
            }
            expect(last().response, isEmpty);
            expect(last().reply, isNull);
          });
        }
      }
      test(
        'authorization epoch change blocks retry before transport',
        () async {
          respond = (_) async => unauthorized();
          await send();
          expect(last().request.authorizationEpoch, 1);
          expect(last().error, AppErrorCode.modelAuthenticationFailed);
          await switchAccount();
          await expectLater(
            chat.retry(last(), service),
            throwsA(
              isA<AppError>().having(
                (e) => e.code,
                'code',
                AppErrorCode.chatReferenceInvalid,
              ),
            ),
          );
          expect(clients.length, 1);
          expect(chat.turns.length, 1);
        },
      );
      test('folder escape and selection escape', () async {
        respond = (n) async => _sse(
          sub,
          n == 1
              ? [
                  ('read_markdown', {'path': 'outside.md'}),
                  _edit('VISIBLE', 'scope/../outside.md'),
                  _edit('OUTSIDE'),
                  ('read_markdown', {'path': _path}),
                ]
              : [],
        );
        await send();
        expect(statuses, [
          'path_not_authorized',
          'path_not_authorized',
          'invalid_proposal',
          'ok',
        ]);
        expect(last().reply!.proposals, isEmpty);
        expect(clients.length, 2);
      });
      test(
        'B1-02 equal edits on distinct authorized paths both survive',
        () async {
          final second = DocumentSession(
            _otherPath,
            _raw,
            utf8.encode(_raw),
            false,
          );
          final source = SourceTextController(second);
          otherController = await LiveDocumentController.create(source);
          addTearDown(() {
            otherController!.dispose();
            otherController = null;
            source.dispose();
            second.dispose();
          });
          chat
            ..updateIndex([_path, _otherPath, 'outside.md'])
            ..attachSelection(_otherPath, const AiSelection(0, 7, 0, _raw));
          respond = (n) async => _sse(
            sub,
            n == 1
                ? [
                    _edit('VISIBLE'),
                    _edit('VISIBLE', _otherPath),
                    _edit('VISIBLE'),
                  ]
                : [],
          );
          await send();
          expect(statuses, [
            'queued_for_review',
            'queued_for_review',
            'proposal_already_queued',
          ]);
          final proposals = last().reply!.proposals;
          expect(
            proposals.map((p) => p.snapshot.path),
            unorderedEquals([_path, _otherPath]),
          );
          expect(
            proposals.map((p) => p.result),
            everyElement('updated OUTSIDE_HIDDEN'),
          );
          expect(second.revision, 0);
          expect(clients, hasLength(2));
        },
      );
      test(
        'B1-04 account change invalidates an open review before apply',
        () async {
          respond = (n) async => _sse(sub, n == 1 ? [_edit('VISIBLE')] : []);
          await send();
          final proposal = last().reply!.proposals.single;
          expect(chat.allowsReview(last(), service), isTrue);
          await switchAccount();
          expect(chat.allowsReview(last(), service), isFalse);
          await expectLater(
            service.apply(proposal, chat.workspace),
            throwsA(
              isA<AppError>().having(
                (e) => e.code,
                'code',
                AppErrorCode.credentialScopeChanged,
              ),
            ),
          );
          expect(proposal.applied, isFalse);
          expect(clients, hasLength(2));
        },
      );
      test('B1-04 reattaching cannot restore an old review', () async {
        respond = (n) async => _sse(sub, n == 1 ? [_edit('VISIBLE')] : []);
        await send();
        final turn = last();
        expect(chat.allowsReview(turn, service), isTrue);
        final selection = chat.selectionFor(_path)!;
        chat.detach(_path);
        chat.attachSelection(_path, selection);
        expect(chat.allowsReview(turn, service), isFalse);
      });
      test('stale snapshot before reviewed apply', () async {
        respond = (n) async => _sse(sub, n == 1 ? [_edit('VISIBLE')] : []);
        await send();
        final proposal = last().reply!.proposals.single;
        store.file.bytes = utf8.encode('external-change');
        await expectLater(
          service.apply(proposal, chat.workspace),
          throwsA(
            isA<AppError>().having(
              (e) => e.code,
              'code',
              AppErrorCode.aiContextChanged,
            ),
          ),
        );
        expect(proposal.applied, isFalse);
        expect(store.file.bytes, utf8.encode('external-change'));
      });
      test(
        'decline review by withholding apply; retry failed turn once',
        () async {
          respond = (n) async => n == 2
              ? unauthorized()
              : _sse(sub, n.isOdd ? [_edit('VISIBLE'), _edit('VISIBLE')] : []);
          await send();
          final failed = last();
          expect(failed.error, AppErrorCode.modelAuthenticationFailed);
          expect(failed.reply, isNull);
          await chat.retry(failed, service);
          expect(statuses, [
            'queued_for_review',
            'proposal_already_queued',
            'queued_for_review',
            'proposal_already_queued',
          ]);
          expect(
            chat.turns
                .expand((t) => t.reply?.proposals ?? <AiEditProposal>[])
                .single
                .applied,
            isFalse,
          );
          expect(clients.length, 4);
        },
      );
      test(
        'B1-02 repeated retry dispatches once, direct resend is independent',
        () async {
          respond = (n) async => n == 1
              ? unauthorized()
              : _sse(sub, n.isEven ? [_edit('VISIBLE')] : []);
          await send();
          final failed = last();
          final pending = chat.retry(failed, service);
          await chat.retry(failed, service);
          await pending;
          await chat.retry(failed, service);
          final reviews = chat.turns
              .expand((t) => t.reply?.proposals ?? <AiEditProposal>[])
              .toList();
          expect(reviews, hasLength(1));
          expect(reviews.any((p) => p.applied), isFalse);
          expect(clients.length, 3);
          expect(chat.canRetry(failed, service), isFalse);
          expect(chat.allowsReview(last(), service), isTrue);
          expect(
            last().request.submissionId,
            same(failed.request.submissionId),
          );
          chat.draft.text = failed.request.prompt;
          await send();
          expect(
            last().request.submissionId,
            isNot(same(failed.request.submissionId)),
          );
          expect(last().reply!.proposals.single.result, reviews.single.result);
          expect(clients.length, 5);
        },
      );
      test(
        'B1-01 only the latest failure retries and the draft survives',
        () async {
          respond = (n) async => n <= 2 ? unauthorized() : _sse(sub, []);
          await send();
          final failed = last();
          chat.draft.text = 'new question';
          await chat.retry(failed, service);
          final second = last();
          expect(chat.canRetry(failed, service), isFalse);
          expect(chat.canRetry(second, service), isTrue);
          await chat.retry(failed, service);
          expect(clients, hasLength(2));
          await chat.retry(second, service);
          expect(last().state, ChatTurnState.complete);
          expect(chat.turns.map((t) => t.attempt), [1, 2, 3]);
          expect(chat.draft.text, 'new question');
          expect(chat.recall(last()), isTrue);
          await chat.retry(second, service);
          expect(clients, hasLength(3));
        },
      );
    });
  }
}
