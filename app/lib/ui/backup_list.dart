import 'package:flutter/material.dart';

import '../files/document_backups.dart';
import '../files/document_store.dart';
import '../l10n/strings.dart';
import 'prototype_widgets.dart';

/// The active locator identifies the actual destination. Do not show URI
/// credentials, query parameters or the opaque internal document key.
String backupPath(DocumentBackup entry, LinkedDocument? link) {
  if (link == null) {
    return entry.path.startsWith(LinkedDocument.keyPrefix)
        ? entry.name
        : entry.path;
  }
  if (!link.isContentUri) return link.source;
  final uri = Uri.parse(link.source);
  return '${link.name}\n${uri.host}/${uri.pathSegments.join('/')}';
}

String _timestamp(BuildContext context, DocumentBackup entry) {
  final local = entry.editedAt.toLocal();
  final format = MaterialLocalizations.of(context);
  final time = format.formatTimeOfDay(
    TimeOfDay.fromDateTime(local),
    alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
  );
  return '${format.formatFullDate(local)}  $time';
}

String _kind(Strings s, BackupKind kind) => s.get(switch (kind) {
  BackupKind.previous => 'backupPrevious',
  BackupKind.editing => 'backupEditing',
  BackupKind.recovery => 'backupRecovery',
});

class BackupListPage extends StatelessWidget {
  const BackupListPage({
    super.key,
    required this.entries,
    required this.project,
    this.links = const {},
  });
  final Map<String, LinkedDocument> links;
  final List<DocumentBackup> entries;
  final String project;

  @override
  Widget build(BuildContext context) {
    final s = Strings(Localizations.localeOf(context).languageCode == 'zh');
    final theme = Theme.of(context);
    final seen = <String>{};
    final keys = [
      for (final entry in entries)
        if (seen.add('${entry.path}-${entry.kind.name}'))
          ValueKey('backup-${entry.path}-${entry.kind.name}')
        else
          ValueKey('backup-${entry.id}'),
    ];
    return Scaffold(
      appBar: AppBar(title: Text(s.get('backupTitle'))),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
              itemCount: entries.length + 1,
              itemBuilder: (context, index) {
                if (index == 0) {
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 18),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(project, style: theme.textTheme.titleMedium),
                        const SizedBox(height: 6),
                        Text(
                          s.get(entries.isEmpty ? 'backupEmpty' : 'backupHint'),
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: context.secondaryText,
                          ),
                        ),
                      ],
                    ),
                  );
                }
                final entry = entries[index - 1];
                return Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Material(
                    key: keys[index - 1],
                    color: context.panelColor,
                    borderRadius: BorderRadius.circular(12),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => Navigator.pop(context, entry),
                      child: Padding(
                        padding: const EdgeInsets.all(16),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    backupPath(entry, links[entry.path]),
                                    style: theme.textTheme.titleSmall,
                                  ),
                                  const SizedBox(height: 6),
                                  Wrap(
                                    spacing: 12,
                                    runSpacing: 4,
                                    children: [
                                      Text(_kind(s, entry.kind)),
                                      Text(
                                        _timestamp(context, entry),
                                        style: TextStyle(
                                          color: context.secondaryText,
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Icon(
                              Icons.chevron_right,
                              color: context.secondaryText,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// Plain, read-only previews never enter document sessions, AI or export.
class BackupPreviewPage extends StatelessWidget {
  const BackupPreviewPage({
    super.key,
    required this.entry,
    required this.target,
    required this.project,
    required this.body,
    required this.current,
    required this.blocked,
  });
  final DocumentBackup entry;
  final String target;
  final String project;
  final String body;
  final String? current;
  final String? blocked;

  @override
  Widget build(BuildContext context) {
    final s = Strings(Localizations.localeOf(context).languageCode == 'zh');
    final theme = Theme.of(context);
    Widget version(String label, String value) => Padding(
      padding: const EdgeInsets.only(top: 20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(label, style: theme.textTheme.titleSmall),
          const SizedBox(height: 8),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: context.panelColor,
              borderRadius: BorderRadius.circular(12),
            ),
            child: value.isEmpty
                ? Text(
                    s.get('backupEmptyFile'),
                    style: TextStyle(color: context.secondaryText),
                  )
                : SelectableText(value),
          ),
        ],
      ),
    );
    return Scaffold(
      appBar: AppBar(title: Text(s.get('backupPreview'))),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 920),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.all(18),
                    children: [
                      Text(
                        project,
                        style: TextStyle(color: context.secondaryText),
                      ),
                      Text(target, style: theme.textTheme.titleLarge),
                      const SizedBox(height: 6),
                      Text(
                        '${_kind(s, entry.kind)} · ${_timestamp(context, entry)}',
                        style: TextStyle(color: context.secondaryText),
                      ),
                      version(s.get('backupBody'), body),
                      if (current != null)
                        version(s.get('diskVersion'), current!)
                      else if (blocked == null)
                        Padding(
                          padding: const EdgeInsets.only(top: 16),
                          child: Text(s.get('backupRecreate')),
                        ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (blocked != null) ...[
                        Text(blocked!),
                        const SizedBox(height: 12),
                      ],
                      FilledButton.icon(
                        key: const ValueKey('backup-restore'),
                        onPressed: blocked != null
                            ? null
                            : () => Navigator.pop(context, true),
                        icon: const Icon(Icons.restore),
                        label: Text(s.get('backupRestore')),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
