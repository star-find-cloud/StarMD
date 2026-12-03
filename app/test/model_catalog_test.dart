import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/l10n/strings.dart';
import 'package:starmd/models/model_catalog.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/models/preferences_store.dart';
import 'package:starmd/oauth/chatgpt_types.dart';
import 'package:starmd/ui/models_page.dart';

import 'model_http_transport_test.dart' show RealModelHttpOverrides;
import 'support/model_server.dart';

void main() => catalogTests();

void catalogTests() {
  test('subscription catalog preserves supported reasoning order, default and explicit lack of support', () {
    final config = ModelConfig(
      id: ModelConfig.newId(),
      name: 'fixture',
      model: 'fixture',
      endpoint: 'https://api.openai.com/v1',
      provider: ModelProvider.openai,
      protocol: ModelProtocol.responses,
      chatGptSubscription: true,
      registration: const ChatGptRegistration(
        issuer: 'https://auth.openai.com',
        subject: 'fixture',
        clientId: 'fixture',
        hostId: 'urn:uuid:00000000-0000-4000-8000-000000000001',
      ),
    );
    CatalogModel parse(Map<String, Object> metadata) =>
        ModelCatalogClient.parse(config, {
          'models': [
            {'slug': 'fixture', 'visibility': 'list', ...metadata},
          ],
        }).single;
    final legacy = {
      'effort': {
        'supported_levels': ['low', 'high'],
        'default_level': 'high',
      },
    };
    final listed = parse({
      'context_window': 48000,
      ...legacy,
      'supported_reasoning_levels': [
        {'effort': 'high', 'description': 'Do more reasoning'},
        {'effort': 'future-mode'},
        {'effort': 'high'},
        {'effort': ''},
        {'effort': '\u202eunsafe'},
        {'effort': 'bad value'},
        {'description': 'no effort'},
        {'effort': 'x' * 65},
        false,
        null,
        {'effort': 'low'},
      ],
      'default_reasoning_level': 'future-mode',
    });
    expect(listed.contextTokens, 48000);
    expect(listed.levels, ['high', 'future-mode', 'low']);
    expect(listed.defaultLevel, 'future-mode');
    expect(() => listed.levels.clear(), throwsUnsupportedError);

    final none = parse({
      ...legacy,
      'supported_reasoning_levels': [],
      'default_reasoning_level': 'high',
      'thinking': true,
    });
    expect(none.levels, isEmpty);
    expect(none.defaultLevel, isNull);
    expect(none.thinking, false);
    expect(parse({}).thinking, isNull);
    expect(
      parse({
        'supported_reasoning_levels': [42],
      }).thinking,
      isNull,
    );
    for (final fields in [
      legacy,
      {
        ...legacy,
        'supported_reasoning_levels': [{}],
        'default_reasoning_level': 'not-listed',
      },
    ]) {
      final compatible = parse(fields);
      expect(compatible.levels, ['low', 'high']);
      expect(compatible.defaultLevel, 'high');
    }
    final unknown = parse({'default_reasoning_level': 'medium'});
    expect(unknown.defaultLevel, 'medium');
    expect(unknown.thinking, isNull);
    final api = ModelCatalogClient.parse(modelPreset(ModelProvider.openai), {
      'data': [
        {'id': 'fixture', ...legacy, 'supported_reasoning_levels': []},
      ],
    }).single;
    expect(api.levels, ['low', 'high']);
    expect(api.defaultLevel, 'high');
    expect(api.thinking, isNull);
  });

  test(
    'provider metadata preserves wire IDs and distinguishes unknown thinking',
    () {
      final google = modelPreset(ModelProvider.gemini);
      expect(ModelCatalogClient.endpoint(google).path, '/v1beta/models');
      final gemini = ModelCatalogClient.parse(google, {
        'models': [
          {
            'name': 'models/fresh',
            'displayName': 'Fresh 2',
            'thinking': true,
            'supportedGenerationMethods': ['generateContent'],
          },
          {
            'name': 'models/embedding',
            'supportedGenerationMethods': ['embedContent'],
          },
        ],
      }).single;
      expect(
        [gemini.id, gemini.name, gemini.thinking],
        ['fresh', 'Fresh 2', true],
      );
      for (final provider in [ModelProvider.grok, ModelProvider.deepseek]) {
        final c = modelPreset(provider);
        final xai = provider == ModelProvider.grok;
        expect(
          ModelCatalogClient.endpoint(c).path,
          xai ? '/v1/language-models' : '/models',
        );
        final entry = ModelCatalogClient.parse(c, {
          (xai ? 'models' : 'data'): [
            {
              'id': 'fresh',
              if (xai)
                'capabilities': {
                  'reasoning_effort': ['low', 'high'],
                  'default_reasoning_effort': 'high',
                }
              else
                'effort': {
                  'supported_levels': ['low', 'high'],
                  'default_level': 'high',
                },
            },
          ],
        }).single;
        expect(entry.levels, ['low', 'high']);
        expect(entry.defaultLevel, 'high');
      }
      final openai = modelPreset(ModelProvider.openai);
      expect(
        ModelCatalogClient.parse(openai, {
          'data': [
            {'id': 'new-id'},
          ],
        }).single.levels,
        isEmpty,
      );
    },
  );

  testWidgets(
    'management selects a catalog model and verifies its returned ID and fingerprint over TLS',
    (tester) async {
      final previous = HttpOverrides.current;
      HttpOverrides.global = RealModelHttpOverrides();
      addTearDown(() => HttpOverrides.global = previous);
      final server = (await tester.runAsync(ModelServer.create))!;
      addTearDown(server.close);
      final registry = (await tester.runAsync(() async {
        final r = ModelRegistry(
          PreferencesStore(File('${server.directory.path}/prefs.json')),
          catalogClient: ModelCatalogClient(clientFactory: server.client),
          transport: ModelHttpTransport(clientFactory: server.client),
        );
        await r.load();
        final c = ModelConfig(
          id: ModelConfig.newId(),
          provider: ModelProvider.custom,
          name: 'Test account',
          model: 'original',
          endpoint: server.endpoint,
          protocol: ModelProtocol.chatCompletions,
        );
        await r.put(c);
        await r.authorize(c, 'fixture-catalog-key', remember: false);
        return r;
      }))!;
      addTearDown(registry.dispose);
      server.handler = (r) async {
        r.response.write(
          jsonEncode({
            'data': [
              {'id': 'new-id', 'name': 'New version'},
            ],
          }),
        );
      };
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ModelsPage(registry: registry)),
        ),
      );
      final refresh = find.text('Refresh models');
      expect(find.text('Custom'), findsOneWidget);
      expect(find.text('Test account'), findsOneWidget);
      expect(refresh, findsNothing);
      await tester.tap(find.text('Test account'));
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(refresh);
        for (
          var i = 0;
          i < 100 && registry.catalogFor(registry.selected!).isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      await tester.pumpAndSettle();
      expect(server.paths, ['/v1/models']);
      expect(server.authorizations, ['Bearer fixture-catalog-key']);
      final discovered = registry.availableModels.singleWhere(
        (m) => m.model == 'new-id',
      );
      expect(registry.resolve(discovered)?.fingerprint, discovered.fingerprint);
      expect(registry.keyFor(discovered), 'fixture-catalog-key');
      expect(registry.selected!.model, 'original');
      await tester.runAsync(
        () => tester.tap(find.byType(DropdownButton<String>)),
      );
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(find.text('New version · new-id').last);
        await tester.pump();
        for (var i = 0; i < 100 && registry.selected!.model != 'new-id'; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      await tester.pumpAndSettle();
      expect(registry.selected!.model, 'new-id');
      expect(
        registry.connection(registry.selected!),
        ModelConnection.needsVerification,
      );
      server.handler = (r) async {
        r.response.statusCode = 302;
        r.response.headers.set('location', '/redirect-target');
      };
      await tester.runAsync(() async {
        await expectLater(
          registry.refreshCatalog(registry.selected!),
          throwsA(
            isA<AppError>().having(
              (e) => e.code,
              'code',
              AppErrorCode.modelRedirectRejected,
            ),
          ),
        );
      });
      expect(server.paths, ['/v1/models', '/v1/models']);
      expect(registry.catalogFor(registry.selected!).single.id, 'new-id');
      final config = registry.selected!;
      String? returnedId = config.model, fingerprint = 'fp_one';
      server.handler = (r) async {
        startModelSse(r.response);
        r.response.write(
          'data: ${jsonEncode({'model': returnedId, 'system_fingerprint': fingerprint, 'choices': []})}\n\n',
        );
        writeChatDelta(r.response, 'OK');
        finishChatSse(r.response);
      };
      Future<void> verify(String status) async {
        final before = server.bodies.length;
        final button = find.text('Verify');
        await tester.ensureVisible(button);
        await tester.runAsync(() async {
          await tester.tap(button);
          for (var i = 0; i < 120; i++) {
            if (server.bodies.length > before &&
                registry.verification(config)?.pending == false) {
              break;
            }
            await Future<void>.delayed(const Duration(milliseconds: 25));
          }
        });
        await tester.pumpAndSettle();
        expect(server.bodies.length, before + 1);
        expect(find.textContaining(status), findsOneWidget);
      }

      await verify('First reported fingerprint · fp_one');
      expect(registry.connection(config), ModelConnection.ready);
      expect(server.bodies.last['model'], config.model);
      expect(server.bodies.last['messages'], [
        {'role': 'user', 'content': 'Reply with OK.'},
      ]);
      expect(server.bodies.last.containsKey('tools'), false);
      await verify('Fingerprint matches the previous check');
      fingerprint = 'fp_two';
      await verify('Backend fingerprint changed · fp_one → fp_two');
      fingerprint = null;
      await verify('The provider did not supply a backend fingerprint');
      returnedId = 'different';
      await verify('Requested new-id, received different');
      expect(registry.connection(config), ModelConnection.failed);
      returnedId = null;
      await verify('Model ID unavailable');
      server.handler = (r) async {
        r.response.statusCode = 401;
      };
      await verify(
        const Strings(false).error(AppErrorCode.modelAuthenticationFailed),
      );
      await tester.runAsync(
        () => registry.authorize(config, 'replacement', remember: false),
      );
      await tester.pumpAndSettle();
      expect(registry.verification(config), isNull);
      expect(registry.connection(config), ModelConnection.needsVerification);
      await tester.tap(find.text('Custom'));
      await tester.pumpAndSettle();
      expect(find.text('New version'), findsOneWidget);
      expect(find.textContaining('new-id'), findsNothing);
      expect(find.text(server.endpoint), findsNothing);
      expect(refresh, findsNothing);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
