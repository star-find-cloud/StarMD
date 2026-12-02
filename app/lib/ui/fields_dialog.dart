import 'package:flutter/material.dart';

/// Owns input controllers until the route's closing animation is removed.
class FieldsDialog extends StatefulWidget {
  const FieldsDialog({
    super.key,
    required this.labels,
    required this.cancel,
    required this.confirm,
    this.prompt,
    this.initial,
    this.validate,
  });
  final List<String> labels;
  final List<String>? initial;
  final String cancel;
  final String confirm;
  final String? prompt;
  final String? Function(List<String>)? validate;

  @override
  State<FieldsDialog> createState() => _FieldsDialogState();
}

class _FieldsDialogState extends State<FieldsDialog> {
  String? error;
  bool submitted = false;
  late final fields = [
    for (var i = 0; i < widget.labels.length; i++)
      TextEditingController(text: widget.initial?[i]),
  ];

  @override
  void dispose() {
    for (final field in fields) {
      field.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    backgroundColor: Theme.of(context).scaffoldBackgroundColor,
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.prompt case final prompt?)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(prompt),
            ),
          for (var i = 0; i < fields.length; i++)
            TextField(
              controller: fields[i],
              decoration: InputDecoration(labelText: widget.labels[i]),
            ),
          if (error != null)
            Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(widget.cancel),
      ),
      FilledButton(
        onPressed: () {
          if (submitted) return;
          final values = fields.map((c) => c.text).toList();
          final invalid = widget.validate?.call(values);
          if (invalid != null) {
            setState(() => error = invalid);
            return;
          }
          submitted = true;
          Navigator.pop(context, values);
        },
        child: Text(widget.confirm),
      ),
    ],
  );
}
