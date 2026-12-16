import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/conversation_note.dart';

void main() {
  test(
    'conversation-note evidence stays ordered and excludes response text',
    () {
      final request = ChatRequest(
        workspace: 'test',
        model: null,
        prompt: '当前有效的决定和待办',
        paths: const [],
        history: const [
          ChatMessage(ChatRole.user, '约定用英文'),
          ChatMessage(ChatRole.user, '决定改用简体中文'),
          ChatMessage(ChatRole.assistant, '决定改用法语'),
          ChatMessage(ChatRole.user, '待办 A：检查链接'),
          ChatMessage(ChatRole.user, '待办 B：补目录'),
          ChatMessage(ChatRole.user, '举例：蓝色，仅供参考'),
          ChatMessage(ChatRole.user, '待办 A 已完成'),
        ],
      );
      expect(ConversationNote.needsHistory(request.prompt), isTrue);
      expect(ConversationNote.changes(request), [
        '约定用英文',
        '决定改用简体中文',
        '待办 A：检查链接',
        '待办 B：补目录',
        '待办 A 已完成',
      ]);
    },
  );
}
