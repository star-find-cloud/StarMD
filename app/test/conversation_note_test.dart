import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/conversation_note.dart';

ChatRequest _request(String prompt, {List<ChatMessage> history = const []}) =>
    ChatRequest(
      workspace: 'fixture',
      model: null,
      prompt: prompt,
      paths: const [],
      folder: '',
      history: history,
    );

void main() {
  const commands = [
    'todo 目录重命名为 archive',
    '待办 文件夹移到归档下',
    'TODO folder rename to archive',
    'to-do.md is the source document',
    '待办：创建目录并移动 Area',
  ];
  const notes = [
    '对话待办2,补充卸载说明,不读文件',
    '待办1,核对安装链接,只记录',
    '待办 B 补卸载说明',
    '会话待办 补卸载说明',
    '待办：核对安装链接',
    'TODO: Move the draft to the archive later',
    'To-do 3. Review the notes',
    '待办 文件夹移到归档下，只记录',
  ];

  test('directory and document subjects are ordinary requests', () {
    for (final prompt in commands) {
      expect(ConversationNote.from(_request(prompt)), isNull, reason: prompt);
    }
  });

  test('explicit conversation todos remain notes', () {
    for (final prompt in notes) {
      expect(ConversationNote.from(_request(prompt)), prompt, reason: prompt);
    }
  });

  test('command subjects do not become earlier conversation todos', () {
    final request = _request(
      '列出有效决定和待办',
      history: [
        for (final prompt in [...commands, ...notes])
          ChatMessage(ChatRole.user, prompt),
      ],
    );
    expect(ConversationNote.changes(request), notes);
  });
}
