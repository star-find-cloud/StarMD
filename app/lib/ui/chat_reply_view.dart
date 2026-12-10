import 'package:flutter/material.dart';

import '../l10n/strings.dart';

/// Fold only a parenthesized pagination value in an explicit end-of-file
/// status sentence. Never infer coverage or rewrite the underlying response.
class ChatReplyView extends StatefulWidget {
  const ChatReplyView({
    super.key,
    required this.text,
    required this.prompt,
    required this.enabled,
    required this.strings,
    required this.render,
  });

  final String text, prompt;
  final bool enabled;
  final Strings strings;
  final Widget Function(String) render;

  static final _status = RegExp(
    r'^(?:已核对完成[，,] *)?(?:文件|文档|全文)(?:已读到|已读至|已读取至)(?:文件)?末尾'
    r'([（(] *`?next_offset_utf16`? *[:：=] *-1`? *[）)])'
    r'(?:[，,] *(?:没有遗漏未读部分|没有未读部分|已全部读取))?[。.]?\r?$',
    multiLine: true,
  );

  static String display(String text, String prompt) {
    if (!text.contains('next_offset_utf16') ||
        RegExp(
          r'next_offset|UTF-?16|偏移|字段|参数|逐字|照抄|原样输出|verbatim',
          caseSensitive: false,
        ).hasMatch(prompt) ||
        RegExp(
          r'`{3}|~{3}|^\s*>|<[^>]*>|《|「|“',
          multiLine: true,
        ).hasMatch(text)) {
      return text;
    }
    return text.replaceAllMapped(
      _status,
      (match) => match[0]!.replaceFirst(match[1]!, ''),
    );
  }

  @override
  State<ChatReplyView> createState() => _ChatReplyViewState();
}

class _ChatReplyViewState extends State<ChatReplyView> {
  bool _original = false;

  @override
  Widget build(BuildContext context) {
    final text = widget.text;
    final display = widget.enabled
        ? ChatReplyView.display(text, widget.prompt)
        : text;
    if (display == text) return widget.render(text);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        widget.render(_original ? text : display),
        TextButton(
          onPressed: () => setState(() => _original = !_original),
          child: Text(
            widget.strings.get(_original ? 'hideReadOffset' : 'showReadOffset'),
          ),
        ),
      ],
    );
  }
}
