import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/models/model_config.dart';

import 'chat_session_test.dart' show ControlledChatResponder;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // The proposal decision flow retired. This covers the retained behavior:
  // old receipts are display-only and v1 applied flags remain readable.
  test(
    'old rejected receipts stay read-only and v1 applied flags migrate',
    () async {
      final chat = ChatSession('workspace')..draft.text = '设计';
      addTearDown(chat.dispose);
      final responder = ControlledChatResponder();
      final sent = chat.send(modelPreset(ModelProvider.deepseek), responder);
      responder.responses.single.complete(const ChatReply('旧版审阅记录'));
      await sent;
      final record = chat.toHistoryJson();
      final turn = (record['turns'] as List).single as Map;
      final receipt = <String, Object?>{
        'kind': 'markdown',
        'path': 'a.md',
        'state': 'rejected',
      };
      turn['proposals'] = [receipt];
      final restored = ChatSession.fromHistoryJson(record);
      expect(restored.turns.single.historyProposals.single.rejected, isTrue);
      expect(restored.turns.single.reply, isNull);
      restored.dispose();
      receipt['state'] = 'future_state';
      expect(() => ChatSession.fromHistoryJson(record), throwsFormatException);
      record['version'] = 1;
      receipt.remove('state');
      for (final applied in [false, true]) {
        receipt['applied'] = applied;
        final old = ChatSession.fromHistoryJson(record);
        final display = old.turns.single.historyProposals.single;
        expect(display.applied, applied);
        expect(display.rejected, isFalse);
        expect(old.toHistoryJson()['version'], 2);
        old.dispose();
      }
    },
  );
}
