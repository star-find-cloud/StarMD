import 'package:flutter/material.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import '../l10n/strings.dart';
import 'prototype_widgets.dart';

/// Render the same Markdown during streaming and after the turn ends.
class ChatReplyView extends StatelessWidget {
  const ChatReplyView({super.key, required this.text, required this.strings});

  final String text;
  final Strings strings;

  @override
  Widget build(BuildContext context) => MarkdownBody(
    data: text,
    selectable: true,
    styleSheet: MarkdownStyleSheet(
      a: TextStyle(
        color: context.foreground,
        decoration: TextDecoration.underline,
      ),
      blockquoteDecoration: BoxDecoration(
        color: context.panelColor,
        border: Border(left: BorderSide(color: context.ruleColor, width: 3)),
      ),
      codeblockDecoration: BoxDecoration(
        color: context.panelColor,
        borderRadius: BorderRadius.all(Radius.circular(8)),
      ),
      tableCellsPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
    ),
    // Model output must not load a local file or make a request.
    imageBuilder: (_, _, alt) => Text(
      alt == null || alt.isEmpty ? strings.get('chatImagePlaceholder') : alt,
      style: TextStyle(color: context.secondaryText),
    ),
  );
}
