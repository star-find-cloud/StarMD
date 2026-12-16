import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/l10n/strings.dart';
import 'package:starmd/ui/chat_reply_view.dart';

void main() {
  for (final zh in [true, false]) {
    testWidgets('render the original Markdown and keep images offline (zh=$zh)', (
      tester,
    ) async {
      const status = '已核对完成，文件已读到末尾（next_offset_utf16: -1），没有遗漏未读部分。';
      const text =
          '$status\n\n> $status\n\n```md\n$status\n```\n\n'
          '![alt](file:///private.png)\n\n![](https://example.invalid/image.png)';
      await tester.pumpWidget(
        MaterialApp(
          theme: zh ? ThemeData.dark() : ThemeData.light(),
          home: Scaffold(
            body: ChatReplyView(text: text, strings: Strings(zh)),
          ),
        ),
      );
      final body = tester.widget<MarkdownBody>(find.byType(MarkdownBody));
      expect(body.data, text);
      expect(body.selectable, isTrue);
      expect(find.text('alt'), findsOneWidget);
      expect(
        find.text(Strings(zh).get('chatImagePlaceholder')),
        findsOneWidget,
      );
      expect(find.byType(Image), findsNothing);
    });
  }
}
