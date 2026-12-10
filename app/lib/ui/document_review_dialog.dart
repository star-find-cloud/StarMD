import 'package:flutter/material.dart';

import '../l10n/strings.dart';

enum DocumentReviewChoice {
  keepDraft,
  useDisk,
  discardMissing,
  overwrite,
  saveCopy,
}

/// Comparison is read-only. The caller rechecks identity before applying a choice.
class DocumentReviewDialog extends StatelessWidget {
  const DocumentReviewDialog({
    super.key,
    required this.path,
    required this.draft,
    required this.disk,
    required this.stale,
    required this.recovering,
  });
  final String path;
  final String draft;
  final String? disk;
  final bool stale;
  final bool recovering;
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
                  s.get(
                    recovering
                        ? 'draftStale'
                        : disk == null
                        ? 'externalMissing'
                        : 'externalConflict',
                  ),
                ),
              ),
            Expanded(
              child: LayoutBuilder(
                builder: (_, constraints) {
                  final versions = [
                    Expanded(child: version(s.get('draftVersion'), draft)),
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
        if (disk == null && recovering)
          TextButton(
            onPressed: () =>
                Navigator.pop(context, DocumentReviewChoice.discardMissing),
            child: Text(s.get('discardMissing')),
          )
        else
          TextButton(
            onPressed: disk == null
                ? null
                : () => Navigator.pop(context, DocumentReviewChoice.useDisk),
            child: Text(s.get('useDisk')),
          ),
        if (!recovering && stale)
          TextButton(
            onPressed: () =>
                Navigator.pop(context, DocumentReviewChoice.saveCopy),
            child: Text(s.get('saveDraftCopy')),
          ),
        if (!recovering && stale && disk != null)
          FilledButton(
            onPressed: () =>
                Navigator.pop(context, DocumentReviewChoice.overwrite),
            child: Text(s.get('externalOverwrite')),
          )
        else
          FilledButton(
            onPressed: () =>
                Navigator.pop(context, DocumentReviewChoice.keepDraft),
            child: Text(s.get(recovering ? 'restoreDraft' : 'keepDraft')),
          ),
      ],
    );
  }
}
