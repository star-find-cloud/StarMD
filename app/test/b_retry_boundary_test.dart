import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';

import 'support/chat_runtime_fixture.dart';
import 'support/isolated_workspace.dart';
import 'support/model_server.dart';

class _LocalHttp extends HttpOverrides {}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final rotateCredential in [false, true]) {
    test(
      rotateCredential
          ? 'retry of an old credential never reaches native transport'
          : 'manual retry uses the failed request once and leaves the new draft alone',
      () async {
        final prior = HttpOverrides.current;
        HttpOverrides.global = _LocalHttp();
        addTearDown(() => HttpOverrides.global = prior);
        final fixture = await IsolatedWorkspace.create();
        addTearDown(fixture.dispose);
        final server = await ModelServer.create();
        addTearDown(server.close);
        final models = ModelRegistry(
          PreferencesStore(File('${fixture.container.path}/settings.json')),
        );
        addTearDown(models.dispose);
        await models.load();
        final model = ModelConfig(
          id: ModelConfig.newId(),
          provider: ModelProvider.custom,
          name: 'Retry',
          model: 'fixture',
          endpoint: server.endpoint,
          protocol: ModelProtocol.chatCompletions,
        );
        await models.put(model);
        await models.authorize(model, 'first', remember: false);
        final service = fixtureChatService(
          models: models,
          currentStore: () => fixture.store,
          document: (_) => throw StateError('No file requested'),
          transport: ModelHttpTransport(clientFactory: server.client),
        );
        final chat = ChatSession(
          fixture.store.root.absolute.path,
          restoreTurn: (owner, turn) async =>
              (await service.recall(owner, turn)).complete,
        );
        addTearDown(chat.dispose);
        final retryReached = Completer<void>();
        final finishRetry = Completer<void>();
        addTearDown(() {
          if (!finishRetry.isCompleted) finishRetry.complete();
        });
        server.handler = (request) async {
          if (server.bodies.length == 1) {
            request.response.statusCode = 400;
            request.response.headers.contentType = ContentType.json;
            request.response.write(
              '{"error":{"code":"invalid_request","message":"test"}}',
            );
            return;
          }
          if (server.bodies.length == 2 && !rotateCredential) {
            retryReached.complete();
            await finishRetry.future;
          }
          startModelSse(request.response);
          writeChatDelta(request.response, 'Succeeded');
          finishChatSse(request.response);
        };
        const original = 'Original question';
        const draft = 'A different draft';
        chat.draft.text = original;
        await chat.send(model, service);
        final first = chat.turns.single;
        expect(first.state, ChatTurnState.failed);
        expect(first.appliedPaths, isEmpty);
        expect(chat.canRetry(first, service), isTrue);
        chat.draft.text = draft;

        if (rotateCredential) {
          await models.authorize(model, 'second', remember: false);
          expect(chat.canRetry(first, service), isFalse);
          await expectLater(
            chat.retry(first, service),
            throwsA(
              isA<AppError>().having(
                (e) => e.code,
                'code',
                AppErrorCode.chatReferenceInvalid,
              ),
            ),
          );
          expect(server.bodies, hasLength(1));
          expect(chat.draft.text, draft);
          await chat.send(model, service);
          expect(server.authorizations.last, 'Bearer second');
          expect(chat.turns.last.response, 'Succeeded');
          return;
        }
        final pending = chat.retry(first, service);
        await retryReached.future;
        await chat.retry(first, service);
        expect(server.bodies, hasLength(2));
        finishRetry.complete();
        await pending;
        final retried = chat.turns.last;
        expect(retried.request.submissionId, same(first.request.submissionId));
        expect(retried.request.prompt, original);
        expect(retried.response, 'Succeeded');
        expect(chat.draft.text, draft);
        expect(chat.canRetry(first, service), isFalse);
        await chat.retry(first, service);
        expect(server.bodies, hasLength(2));

        await chat.send(model, service);
        expect(server.bodies, hasLength(3));
        expect(
          chat.turns.last.request.submissionId,
          isNot(same(first.request.submissionId)),
        );
        expect(chat.turns.last.request.prompt, draft);
      },
    );
  }
}
