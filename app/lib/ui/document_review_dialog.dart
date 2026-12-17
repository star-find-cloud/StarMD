import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../l10n/strings.dart';
import 'prototype_widgets.dart';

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
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, viewport) {
      final s = Strings(Localizations.localeOf(context).languageCode == 'zh');
      final desktop =
          Theme.of(context).platform == TargetPlatform.windows &&
          viewport.maxWidth >= 860 &&
          viewport.maxHeight >= 360;
      return AlertDialog(
        key: desktop ? const ValueKey('document-review-desktop') : null,
        insetPadding: desktop ? const EdgeInsets.all(24) : null,
        title: desktop
            ? Tooltip(
                message: path,
                child: Text(path, maxLines: 1, overflow: TextOverflow.ellipsis),
              )
            : Text(path),
        content: SizedBox(
          // Account for the two outer insets and the dialog content padding.
          width: desktop ? math.min(1240, viewport.maxWidth - 96) : 840,
          height: desktop ? math.min(700, viewport.maxHeight * .66) : 430,
          child: Column(
            children: [
              if (stale)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(
                    s.get(
                      disk == null ? 'externalMissing' : 'externalConflict',
                    ),
                  ),
                ),
              Expanded(
                child: LayoutBuilder(
                  builder: (_, constraints) => Flex(
                    direction: desktop || constraints.maxWidth >= 650
                        ? Axis.horizontal
                        : Axis.vertical,
                    children: [
                      Expanded(
                        child: _version(
                          context,
                          s.get('editingVersion'),
                          editing,
                          desktop: desktop,
                        ),
                      ),
                      const SizedBox(width: 20, height: 20),
                      Expanded(
                        child: _version(
                          context,
                          s.get('diskVersion'),
                          disk ?? s.get('diskMissing'),
                          desktop: desktop,
                        ),
                      ),
                    ],
                  ),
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
    },
  );

  Widget _version(
    BuildContext context,
    String label,
    String content, {
    required bool desktop,
  }) {
    final title = Text(
      label,
      style: const TextStyle(fontWeight: FontWeight.bold),
    );
    final text = SelectableText(content);
    if (!desktop) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          title,
          const SizedBox(height: 8),
          Expanded(child: SingleChildScrollView(child: text)),
        ],
      );
    }
    return DecoratedBox(
      decoration: BoxDecoration(
        color: context.surfaceColor,
        border: Border.all(color: context.ruleColor),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(padding: const EdgeInsets.all(12), child: title),
          Divider(height: 1, color: context.ruleColor),
          Expanded(
            child: SingleChildScrollView(
              primary: false,
              padding: const EdgeInsets.all(12),
              child: text,
            ),
          ),
        ],
      ),
    );
  }
}
