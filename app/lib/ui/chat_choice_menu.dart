import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import 'prototype_widgets.dart';

/// A single clarification. Selection alone never sends a message.
class ChatChoiceMenu extends StatefulWidget {
  const ChatChoiceMenu({
    super.key,
    required this.options,
    required this.strings,
    required this.onSubmit,
  });

  final List<String> options;
  final Strings strings;
  final ValueChanged<String> onSubmit;

  @override
  State<ChatChoiceMenu> createState() => _ChatChoiceMenuState();
}

class _ChatChoiceMenuState extends State<ChatChoiceMenu>
    with AutomaticKeepAliveClientMixin {
  int selected = 0;
  final custom = TextEditingController();

  // Preserve an unsubmitted choice while the user reads earlier messages.
  @override
  bool get wantKeepAlive => true;

  @override
  void dispose() {
    custom.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final s = widget.strings;
    final options = widget.options;
    final other = selected == options.length;
    return RadioGroup<int>(
      groupValue: selected,
      onChanged: (value) {
        if (value != null) setState(() => selected = value);
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 4,
        children: [
          for (var i = 0; i <= options.length; i++)
            Material(
              color: selected == i ? context.panelColor : context.surfaceColor,
              borderRadius: BorderRadius.circular(10),
              clipBehavior: Clip.antiAlias,
              child: RadioListTile<int>(
                key: ValueKey(
                  i == options.length ? 'chatChoiceOther' : 'chatChoice-$i',
                ),
                value: i,
                controlAffinity: ListTileControlAffinity.trailing,
                contentPadding: const EdgeInsets.only(left: 12, right: 4),
                title: Text(
                  i == options.length ? s.get('chatChoiceOther') : options[i],
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ),
            ),
          if (other)
            TextField(
              key: const ValueKey('chatChoiceCustom'),
              controller: custom,
              autofocus: true,
              minLines: 1,
              maxLines: 4,
              decoration: InputDecoration(hintText: s.get('chatChoiceCustom')),
            ),
          Align(
            alignment: Alignment.centerRight,
            child: ValueListenableBuilder<TextEditingValue>(
              valueListenable: custom,
              builder: (_, value, _) {
                final answer = other ? value.text.trim() : options[selected];
                return FilledButton(
                  key: const ValueKey('chatChoiceSubmit'),
                  onPressed:
                      answer.isEmpty || other && !value.composing.isCollapsed
                      ? null
                      : () => widget.onSubmit(answer),
                  child: Text(s.get('chatChoiceSubmit')),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
