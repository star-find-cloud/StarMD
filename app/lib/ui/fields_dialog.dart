import 'package:flutter/material.dart';

/// Owns input controllers until the route's closing animation is removed.
class FieldsDialog extends StatefulWidget {
  const FieldsDialog({
    super.key,
    required this.labels,
    required this.cancel,
    required this.confirm,
    this.initial,
  });
  final List<String> labels;
  final List<String>? initial;
  final String cancel;
  final String confirm;

  @override
  State<FieldsDialog> createState() => _FieldsDialogState();
}

class _FieldsDialogState extends State<FieldsDialog> {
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
    content: SingleChildScrollView(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < fields.length; i++)
            TextField(
              controller: fields[i],
              decoration: InputDecoration(labelText: widget.labels[i]),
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
        onPressed: () =>
            Navigator.pop(context, fields.map((c) => c.text).toList()),
        child: Text(widget.confirm),
      ),
    ],
  );
}
