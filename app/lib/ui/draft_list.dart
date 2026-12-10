import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../files/document_drafts.dart';
import '../l10n/strings.dart';
import 'prototype_widgets.dart';

/// Displays a journal snapshot. Returns the selected draft to the caller,
/// which rechecks the workspace and disk before opening or previewing it.
class DraftListPage extends StatelessWidget {
  const DraftListPage({
    super.key,
    required this.drafts,
    required this.workspaceLabel,
    required this.canOpen,
  });

  final List<DocumentDraft> drafts;
  final String Function(DocumentDraft) workspaceLabel;
  final bool Function(DocumentDraft) canOpen;

  @override
  Widget build(BuildContext context) {
    final s = Strings(Localizations.localeOf(context).languageCode == 'zh');
    return Scaffold(
      appBar: AppBar(title: Text(s.get('draftListTitle'))),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: drafts.isEmpty
                ? Text(s.get('draftListEmpty'))
                : ListView.builder(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    scrollCacheExtent: const ScrollCacheExtent.pixels(0),
                    itemCount: drafts.length,
                    itemBuilder: (context, index) {
                      final draft = drafts[index];
                      return _DraftRow(
                        key: ValueKey('draft-row:${draft.key}'),
                        draft: draft,
                        workspace: workspaceLabel(draft),
                        accessible: canOpen(draft),
                        strings: s,
                      );
                    },
                  ),
          ),
        ),
      ),
    );
  }
}

class _DraftRow extends StatefulWidget {
  const _DraftRow({
    required super.key,
    required this.draft,
    required this.workspace,
    required this.accessible,
    required this.strings,
  });
  final DocumentDraft draft;
  final String workspace;
  final bool accessible;
  final Strings strings;

  @override
  State<_DraftRow> createState() => _DraftRowState();
}

class _DraftRowState extends State<_DraftRow> {
  Future<DraftAccess>? _inspection;

  @override
  void initState() {
    super.initState();
    _inspect();
  }

  @override
  void didUpdateWidget(_DraftRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.draft != widget.draft ||
        oldWidget.accessible != widget.accessible) {
      _inspect();
    }
  }

  void _inspect() {
    _inspection = widget.accessible ? widget.draft.inspect() : null;
  }

  String _editedAt(BuildContext context) {
    final edited = widget.draft.editedAt?.toLocal();
    if (edited == null) return widget.strings.get('draftUnknownTime');
    final local = MaterialLocalizations.of(context);
    final time = local.formatTimeOfDay(
      TimeOfDay.fromDateTime(edited),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
    return widget.strings
        .get('draftEditedAt')
        .replaceAll('{date}', local.formatCompactDate(edited))
        .replaceAll('{time}', time);
  }

  Widget _status(BuildContext context, AsyncSnapshot<DraftAccess> snapshot) {
    final access = snapshot.connectionState == ConnectionState.done
        ? snapshot.data ?? DraftAccess.unavailable
        : null;
    final (label, icon, warning) = switch (access) {
      DraftAccess.unchanged => (
        'draftUnchanged',
        Icons.check_circle_outline,
        false,
      ),
      DraftAccess.changed => ('draftChanged', Icons.difference_outlined, true),
      DraftAccess.identical => ('draftIdentical', Icons.done_all, false),
      DraftAccess.missing => (
        'draftMissing',
        Icons.file_present_outlined,
        true,
      ),
      DraftAccess.unavailable => ('draftUnavailable', Icons.lock_outline, true),
      null when !widget.accessible => (
        'draftDetached',
        Icons.folder_off_outlined,
        true,
      ),
      null => ('draftChecking', Icons.schedule, false),
    };
    final theme = Theme.of(context);
    final color = warning ? theme.colorScheme.error : context.secondaryText;
    return Row(
      children: [
        Icon(icon, color: color, size: 16),
        const SizedBox(width: 6),
        Expanded(
          child: Text(
            widget.strings.get(label),
            style: theme.textTheme.bodySmall?.copyWith(color: color),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final draft = widget.draft;
    final location = draft.localPath;
    final title = location == null
        ? widget.strings.get('draftVersion')
        : p.basename(location);
    final theme = Theme.of(context).textTheme;
    final secondary = theme.bodySmall?.copyWith(color: context.secondaryText);
    return Semantics(
      button: true,
      child: InkWell(
        onTap: () => Navigator.pop(context, draft),
        child: DecoratedBox(
          decoration: BoxDecoration(
            border: Border(bottom: BorderSide(color: context.ruleColor)),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.titleMedium,
                      ),
                    ),
                    Icon(
                      Icons.chevron_right,
                      color: context.secondaryText,
                      size: 20,
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  widget.workspace,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.bodyMedium,
                ),
                Tooltip(
                  message: location ?? draft.root,
                  child: Text(
                    location == null ? draft.root : p.dirname(location),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: secondary,
                  ),
                ),
                const SizedBox(height: 8),
                Text(_editedAt(context), style: secondary),
                const SizedBox(height: 4),
                FutureBuilder<DraftAccess>(
                  future: _inspection,
                  builder: _status,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
