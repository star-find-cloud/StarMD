import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_history_store.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/main.dart';
import 'package:starmd/models/model_config.dart';
import 'package:starmd/ui/chat_page.dart';

import 'chat_session_test.dart' show ControlledChatResponder;
import 'support/isolated_workspace.dart';

class _FailingWrite extends ChatHistoryStore {
  _FailingWrite(super.directory, this.ioZone);
  final Zone ioZone;
  bool fail = false;

  @override
  Future<List<Map<String, dynamic>>> load() => ioZone.run(super.load);

  @override
  Future<void> save(List<Map<String, dynamic>> records) async {
    if (fail) throw const FileSystemException('synthetic save failure');
    await ioZone.run(() => super.save(records));
  }
}

void main() {
  testWidgets(
    'history drawer reopens saved chats and drafts and deletes only the selected conversation',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final fixture = (await tester.runAsync(IsolatedWorkspace.create))!;
      addTearDown(fixture.dispose);
      final folder = Directory('${fixture.container.path}/private-history');
      final service = ControlledChatResponder();
      final ioZone = (await tester.runAsync(() async => Zone.current))!;
      final store = _FailingWrite(folder, ioZone);
      final model = modelPreset(ModelProvider.deepseek);

      Future<void> io(Future<void> Function() action) async {
        await tester.runAsync(() async {
          await action();
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 170));
          await tester.pump(const Duration(milliseconds: 500));
          await Future<void>.delayed(const Duration(milliseconds: 170));
          await tester.pump(const Duration(milliseconds: 500));
        });
      }

      Future<void> tap(Finder finder) async {
        expect(finder, findsWidgets);
        await io(() => tester.tap(finder.last));
      }

      Future<void> start(ChatHistoryStore store) async {
        await io(
          () => tester.pumpWidget(
            StarMdApp(
              store: fixture.store,
              chatHistoryStore: store,
              chatResponder: service,
            ),
          ),
        );
        await tap(find.text('AI'));
      }

      ChatSession chat() =>
          tester.widget<ChatPage>(find.byType(ChatPage)).session;
      Future<void> turn(String question, String answer) async {
        chat().draft.text = question;
        final sent = chat().send(model, service);
        service.responses.last.complete(ChatReply(answer));
        await sent;
        await io(() async {});
      }

      final drawer = find.byTooltip('Conversation history');
      final newChat = find.widgetWithText(OutlinedButton, 'New conversation');

      await start(store);
      await turn('First question', 'First complete answer');
      await turn('Second question', 'Second complete answer');
      final firstId = chat().historyId;
      chat().draft.text = 'Unsent after two answers';
      await tap(drawer);
      await tap(newChat);
      await turn('Disposable question', 'Disposable answer');
      final deleteId = chat().historyId;
      await tap(drawer);
      await tap(newChat);
      chat().draft.text = 'Draft without turns';
      await io(() async {});
      await io(() => tester.pumpWidget(const SizedBox.shrink()));

      final saved = (await tester.runAsync(
        () => ChatHistoryStore(folder).load(),
      ))!;
      expect(
        saved.map((r) => r['draft']),
        containsAll(['Draft without turns', 'Unsent after two answers']),
      );
      await start(_FailingWrite(folder, ioZone));
      expect(service.requests.length, 3);
      expect(chat().draft.text, 'Draft without turns');
      await tap(drawer);
      await tap(find.text('First question'));
      expect(chat().turns.map((t) => t.response), [
        'First complete answer',
        'Second complete answer',
      ]);
      expect(chat().historyId, firstId);
      expect(chat().draft.text, 'Unsent after two answers');
      expect(chat().turns.first.displayModelName, model.name);
      await tap(drawer);
      await tap(find.byTooltip('Unsent messages'));
      await tap(find.text('Draft without turns'));
      expect(chat().draft.text, 'Draft without turns');
      await tap(drawer);
      await tap(find.byKey(ValueKey('delete-chat-$deleteId')));
      await tap(find.text('Confirm'));
      await io(() => tester.pumpWidget(const SizedBox.shrink()));
      final thirdStore = _FailingWrite(folder, ioZone);
      await start(thirdStore);
      await tap(drawer);
      expect(find.text('Disposable question'), findsNothing);
      await tap(find.text('First question'));
      expect(chat().historyId, firstId);
      expect(service.requests.length, 3);

      thirdStore.fail = true;
      chat().draft.text = 'Retry my unsaved draft';
      await io(() async {});
      await tap(drawer);
      expect(
        find.textContaining('Conversation history could not be saved'),
        findsWidgets,
      );
      thirdStore.fail = false;
      await tap(find.byTooltip('Retry save'));
      expect(chat().draft.text, 'Retry my unsaved draft');
      await io(() => tester.pumpWidget(const SizedBox.shrink()));
      final records = (await tester.runAsync(
        () => ChatHistoryStore(folder).load(),
      ))!;
      expect(records.length, 2);
      expect(
        records.singleWhere((r) => r['id'] == firstId)['draft'],
        'Retry my unsaved draft',
      );
    },
  );
}
