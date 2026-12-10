import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/l10n/strings.dart';
import 'package:starmd/ui/chat_reply_view.dart';

void main() {
  const status = '已核对完成，文件已读到末尾（next_offset_utf16: -1），没有遗漏未读部分。';
  const prose = '已核对完成，文件已读到末尾，没有遗漏未读部分。';
  test('B3-01 leave quotes, code, partial pages and user-requested diagnostics intact', () {
    for (final text in [
      '> $status',
      '```md\n$status\n```',
      '    $status',
      '示例「$status」',
      '引用原文：$status',
      status.replaceFirst('-1', '2048'),
      'next_offset_utf16: -1',
      'UTF-16 19–28',
    ]) {
      expect(ChatReplyView.display(text, '列出待办'), text);
    }
    expect(ChatReplyView.display(status, '请说明偏移字段'), status);
    expect(ChatReplyView.display('正文\n$status', '读完了吗'), '正文\n$prose');
  });
  test(
    'B3-01 later quotes do not turn a prior diagnostic into quoted material',
    () {
      const after = '\n\n**决定**\n\n> “原句”\n> $status';
      expect(
        ChatReplyView.display('检查\n\n$status$after', '列出决定和原句'),
        '检查\n\n$prose$after',
      );
      for (final prefix in ['> 引文\n', '原话是“\n', '「\n', '~~~\n']) {
        expect(
          ChatReplyView.display('$prefix$status', '列出待办'),
          '$prefix$status',
        );
      }
    },
  );
  testWidgets(
    'B3-01 the complete original remains available without a request',
    (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ChatReplyView(
              text: status,
              prompt: '列出决定',
              enabled: true,
              strings: const Strings(true),
              render: (text) => SelectableText(text),
            ),
          ),
        ),
      );
      expect(find.text(prose), findsOneWidget);
      await tester.tap(find.text('查看含读取位置的原回答'));
      await tester.pumpAndSettle();
      expect(find.text(status), findsOneWidget);
      await tester.tap(find.text('收起读取位置'));
      await tester.pumpAndSettle();
      expect(find.text(prose), findsOneWidget);
    },
  );
}
