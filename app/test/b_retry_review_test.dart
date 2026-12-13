import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_request_service.dart';
import 'package:starmd/ai/ai_scope.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/model_http_transport.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
import 'package:starmd/editor/auto_save.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/l10n/strings.dart';
import 'package:starmd/models/model_catalog.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/models/model_registry.dart';
import 'package:starmd/oauth/chatgpt_evidence.dart';
import 'package:starmd/oauth/chatgpt_types.dart';
import 'package:starmd/ui/ai_review_dialogs.dart';
import 'package:starmd/ui/prototype_widgets.dart';

const path = 'review.md';
const raw = 'VISIBLE 隐藏😀  \r\n';

class _Registry extends Fake with ChangeNotifier implements ModelRegistry {
  @override
  String? historyIdentityFor(ModelConfig config) => null;
  @override
  CatalogModel metadata(ModelConfig config) =>
      CatalogModel(config.model, config.name);
  @override
  ModelConfig resolve(ModelConfig expected) => expected;
  @override
  String? keyFor(ModelConfig config) =>
      config.chatGptSubscription ? null : 'fake';
  @override
  bool isAuthorized(ModelConfig config) => true;
  @override
  int authorizationEpoch(String configId) => 1;
  @override
  Future<String> requestKey(ModelConfig config) async => 'fake';
  @override
  void recordResult(
    ModelConfig expected,
    String usedKey, {
    required bool success,
    int? epoch,
  }) {}
}

class _Transport extends ModelHttpTransport {
  int calls = 0;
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
    expect(jsonEncode(messages), isNot(contains('隐藏')));
    if (++calls == 2) {
      expect(jsonEncode(messages), contains('queued_for_review'));
      return const ModelTurn('Review ready');
    }
    expect(calls, 1);
    return ModelTurn(
      '',
      calls: [
        ModelToolCall(
          'request-1',
          'propose_markdown_edit',
          jsonEncode({
            'path': path,
            'edits': [
              {'old_text': 'VISIBLE', 'new_text': 'REVISED'},
            ],
          }),
        ),
      ],
    );
  }
}

void main() {
  for (final subscription in [false, true]) {
    for (final enabled in [false, true]) {
      testWidgets(
        '${subscription ? "subscription" : "key"} B1-05/06 cancel and apply, auto-save $enabled',
        (tester) async {
          final model = ModelConfig(
            id: ModelConfig.newId(),
            provider: ModelProvider.openai,
            name: 'Synthetic',
            model: 'fixture',
            endpoint: 'https://api.openai.com/v1',
            protocol: subscription
                ? ModelProtocol.responses
                : ModelProtocol.chatCompletions,
            chatGptSubscription: subscription,
            registration: subscription
                ? const ChatGptRegistration(
                    issuer: 'https://auth.openai.com',
                    subject: 'fixture',
                    clientId: 'fixture',
                    hostId: 'urn:uuid:00000000-0000-4000-8000-000000000001',
                  )
                : null,
          );
          final transport = _Transport();
          late AiRequestService service;
          late File file;
          late DocumentStore store;
          late LiveDocumentController controller;
          late ChatSession chat;
          await tester.runAsync(() async {
            final dir = await Directory.systemTemp.createTemp('b-retry-');
            file = File('${dir.path}/$path');
            await file.writeAsBytes(utf8.encode(raw));
            addTearDown(() async {
              await file.delete();
              await dir.delete();
            });
            store = DocumentStore(dir.absolute, WorkspaceQueue());
            final source = SourceTextController(await store.open(path));
            controller = await LiveDocumentController.create(source);
            chat = ChatSession(store.root.path)
              ..updateIndex([path])
              ..attachSelection(path, const AiSelection(0, 7, 0, raw));
            addTearDown(() {
              chat.dispose();
              controller.dispose();
              source.dispose();
              source.session.dispose();
            });
            service = AiRequestService(
              currentStore: () => store,
              models: _Registry(),
              document: (_) async => controller,
              transport: transport,
              evidenceSink: (_, _, _, _) {},
            );
            chat.draft.text = 'Replace selected word';
            await chat.send(model, service);
          });
          expect(tester.takeException(), isNull);
          expect(transport.calls, 2);
          final proposal = chat.turns.single.reply!.proposals.single;
          final doc = controller.source.session;
          expect(doc.revision, 0);
          expect(proposal.applied, isFalse);
          expect(proposal.result, raw.replaceFirst('VISIBLE', 'REVISED'));
          var writes = 0;
          final autoSave = AutoSave(
            session: doc,
            enabled: () => enabled,
            composing: () => false,
            blocked: () => false,
            save: () async {
              writes++;
              await store.save(doc);
            },
          );
          addTearDown(autoSave.dispose);
          var applyCalls = 0;
          final applied = Completer<void>();
          bool? result;
          await tester.pumpWidget(
            MaterialApp(
              theme: subscription ? ThemeData.dark() : ThemeData.light(),
              home: Scaffold(
                body: Builder(
                  builder: (context) => TextButton(
                    onPressed: () async {
                      result = await showPanelDialog<bool>(
                        context: context,
                        barrierDismissible: false,
                        builder: (_) => AiPatchReviewDialog(
                          proposal: proposal,
                          reject: () => fail('closing must not reject'),
                          apply: () async {
                            applyCalls++;
                            await applied.future;
                          },
                        ),
                      );
                    },
                    child: const Text('Open'),
                  ),
                ),
              ),
            ),
          );
          Future<void> open() async {
            await tester.tap(find.text('Open'));
            await tester.pumpAndSettle();
            expect(find.byType(AiPatchReviewDialog), findsOneWidget);
            expect(find.text(path), findsOneWidget);
            expect(find.text('- VISIBLE\n+ REVISED'), findsOneWidget);
          }

          await open();
          await tester.tap(find.text(Strings(false).get('aiReviewClose')));
          await tester.pumpAndSettle();
          expect(result, isFalse);
          expect(applyCalls, 0);
          expect(proposal.applied, isFalse);
          expect(doc.revision, 0);
          expect(doc.text, raw);
          expect(await tester.runAsync(file.readAsBytes), utf8.encode(raw));

          await open();
          final button = find.text(Strings(false).get('aiApplyDraft'));
          await tester.tap(button);
          await tester.pump();
          await tester.tap(button);
          expect(applyCalls, 1);
          await tester.runAsync(() async {
            await service.apply(proposal, chat.workspace);
            autoSave.holdDraft();
          });
          applied.complete();
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(result, isTrue);
          expect(find.byType(AiPatchReviewDialog), findsNothing);
          expect(transport.calls, 2);
          expect(applyCalls, 1);
          expect(proposal.applied, isTrue);
          expect(doc.revision, 1);
          expect(controller.engine.history.checkpoint().undo, hasLength(1));
          expect(doc.dirty, isTrue);
          expect(doc.text, proposal.result);
          await tester.pump(const Duration(seconds: 2));
          await tester.runAsync(autoSave.flush);
          expect(writes, 0);
          expect(doc.baselineBytes, utf8.encode(raw));
          expect(await tester.runAsync(file.readAsBytes), utf8.encode(raw));
          await tester.runAsync(() => store.save(doc));
          expect(doc.dirty, isFalse);
          expect(
            await tester.runAsync(file.readAsBytes),
            utf8.encode(proposal.result),
          );
          await tester.runAsync(() async {
            doc.edit('user edit');
            await autoSave.flush();
          });
          expect(writes, enabled ? 1 : 0);
          expect(
            await tester.runAsync(file.readAsBytes),
            utf8.encode(enabled ? 'user edit' : proposal.result),
          );
        },
      );
    }
  }
}
