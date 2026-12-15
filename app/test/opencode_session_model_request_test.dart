import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/session/session_model_protocol.dart';
import 'package:starmd/ai/session/session_model_request.dart';
import 'package:starmd/ai/session/session_store.dart';
import 'package:starmd/models/model_config.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // packages/ai/src/protocols/open-responses.ts:695–707.
  test(
    'Responses replay combines ordered summaries for the same reasoning ID',
    () async {
      final folder = await Directory.systemTemp.createTemp(
        'model-request-replay-',
      );
      addTearDown(() => folder.delete(recursive: true));
      final store = await OpenCodeSessionStore.open(
        File('${folder.path}/chat.sqlite'),
      );
      addTearDown(store.close);
      const session = 'session';
      store.create(sessionId: session, workspaceId: 'test');
      final config = ModelConfig(
        id: ModelConfig.newId(),
        provider: ModelProvider.openai,
        name: 'test render',
        model: 'synthetic',
        endpoint: 'https://models.example.test/v1',
        protocol: ModelProtocol.responses,
      );
      Map<String, Object?>? body;
      final runner = SessionRunCoordinator(
        store,
        reportLifecycleFailure: (failure, _) => fail('$failure'),
        drain: (context) {
          body = sessionModelPayload(
            config,
            SessionRunnerRequest(
              sessionId: session,
              assistantMessageId: 'next',
              agent: 'build',
              cancellation: context.cancellation,
              model: const SessionModelRef(
                providerId: 'openai',
                id: 'synthetic',
              ),
              tools: const [],
              messages: const [
                SessionModelMessage(
                  role: 'assistant',
                  content: [
                    {
                      'type': 'reasoning',
                      'text': 'first summary',
                      'native': {
                        'openai': {'itemId': 'rs_1'},
                      },
                    },
                    {
                      'type': 'reasoning',
                      'text': 'second summary',
                      'native': {
                        'openai': {
                          'itemId': 'rs_1',
                          'reasoningEncryptedContent': 'opaque-checkpoint',
                        },
                      },
                    },
                    {
                      'type': 'reasoning',
                      'text': 'separate item',
                      'native': {
                        'openai': {'itemId': 'rs_2'},
                      },
                    },
                  ],
                ),
              ],
            ),
          );
        },
      );
      addTearDown(runner.close);
      await runner.run(session);
      final input = (body!['input'] as List).whereType<Map>().toList();
      expect(input.map((item) => item['id']), ['rs_1', 'rs_2']);
      expect(input.first, {
        'type': 'reasoning',
        'id': 'rs_1',
        'encrypted_content': 'opaque-checkpoint',
        'summary': [
          {'type': 'summary_text', 'text': 'first summary'},
          {'type': 'summary_text', 'text': 'second summary'},
        ],
      });
    },
  );
}
