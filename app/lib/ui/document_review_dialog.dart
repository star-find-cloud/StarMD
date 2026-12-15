import 'package:flutter/material.dart';

import '../l10n/strings.dart';

enum DocumentReviewChoice { keepEditing, useDisk, overwrite, saveCopy }

/// Comparison is read-only. The caller rechecks identity before applying a choice.
class DocumentReviewDialog extends StatelessWidget {
  const DocumentReviewDialog({
    super.key,
    required this.path,
    required this.editing,
    required this.disk,
    required this.stale,
  });
  final String path;
  final String editing;
  final String? disk;
  final bool stale;
  @override
  Widget build(BuildContext context) {
    final s = Strings(Localizations.localeOf(context).languageCode == 'zh');
    Widget version(String label, String content) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(label, style: const TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        Expanded(child: SingleChildScrollView(child: SelectableText(content))),
      ],
    );
    return AlertDialog(
      title: Text(path),
      content: SizedBox(
        width: 840,
        height: 430,
        child: Column(
          children: [
            if (stale)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  s.get(disk == null ? 'externalMissing' : 'externalConflict'),
                ),
              ),
            Expanded(
              child: LayoutBuilder(
                builder: (_, constraints) {
                  final versions = [
                    Expanded(child: version(s.get('editingVersion'), editing)),
                    const SizedBox(width: 20, height: 20),
                    Expanded(
                      child: version(
                        s.get('diskVersion'),
                        disk ?? s.get('diskMissing'),
                      ),
                    ),
                  ];
                  return constraints.maxWidth >= 650
                      ? Row(children: versions)
                      : Column(children: versions);
                },
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s.get('cancel')),
        ),
        TextButton(
          onPressed: disk == null
              ? null
              : () => Navigator.pop(context, DocumentReviewChoice.useDisk),
          child: Text(s.get('useDisk')),
        ),
        if (stale)
          TextButton(
            onPressed: () =>
                Navigator.pop(context, DocumentReviewChoice.saveCopy),
            child: Text(s.get('saveDocumentCopy')),
          ),
        if (stale && disk != null)
          FilledButton(
            onPressed: () =>
                Navigator.pop(context, DocumentReviewChoice.overwrite),
            child: Text(s.get('externalOverwrite')),
          )
        else
          FilledButton(
            onPressed: () =>
                Navigator.pop(context, DocumentReviewChoice.keepEditing),
            child: Text(s.get('keepEditing')),
          ),
      ],
    );
  }
}
