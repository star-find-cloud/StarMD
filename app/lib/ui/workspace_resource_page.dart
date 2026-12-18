import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import '../core/errors/app_error.dart';
import '../files/workspace_references.dart';
import '../l10n/strings.dart';
import 'offline_html_page.dart';

/// Displays only plain text and verified links to other read-only inspectors.
class WorkspaceResourcePage extends StatefulWidget {
  const WorkspaceResourcePage({
    super.key,
    required this.references,
    required this.path,
    required this.current,
    this.markdownSource,
    this.displayPath,
  });

  final WorkspaceReferences references;
  final String path;
  final bool Function() current;
  final String? markdownSource;
  final String? displayPath;

  @override
  State<WorkspaceResourcePage> createState() => _WorkspaceResourcePageState();
}

class _WorkspaceResourcePageState extends State<WorkspaceResourcePage> {
  WorkspaceResourceKind? get kind => WorkspaceResourceKind.of(widget.path);

  late Future<HtmlInspection> inspection = widget.references.inspectHtml(
    widget.path,
  );
  late final Future<List<WorkspaceReference>> markdownLinks = widget.references
      .markdownReferences(widget.path, widget.markdownSource!);
  bool running = false;
  late final Future<String> source = widget.references.readSource(widget.path);
  Future<ScriptUsers>? users;

  void open(String path) {
    if (!widget.current()) return;
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => WorkspaceResourcePage(
          references: widget.references,
          path: path,
          current: widget.current,
        ),
      ),
    );
  }

  Future<bool> _stillMatches(Strings strings, HtmlInspection seen) async {
    final refreshed = widget.references.inspectHtml(widget.path);
    try {
      final latest = await refreshed;
      if (!mounted || !widget.current()) return false;
      if (listEquals(seen.bytes, latest.bytes) &&
          listEquals(
            seen.links.map((r) => (r.status, r.path, r.label)).toList(),
            latest.links.map((r) => (r.status, r.path, r.label)).toList(),
          )) {
        return true;
      }
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(strings.get('offlineHtmlDependenciesChanged')),
          ),
        );
    } on AppError {
      if (!mounted || !widget.current()) return false;
    }
    setState(() {
      inspection = refreshed;
    });
    return false;
  }

  Future<void> runHtml(Strings s, HtmlInspection seen) async {
    if (running || !widget.current()) return;
    running = true;
    try {
      if (!await _stillMatches(s, seen) || !mounted) return;
      final approved = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(s.get('offlineHtmlRun')),
          content: Text('${widget.path}\n\n${s.get('offlineHtmlTrustPrompt')}'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(s.get('cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(s.get('offlineHtmlRun')),
            ),
          ],
        ),
      );
      if (approved != true || !mounted || !widget.current()) return;
      if (!await _stillMatches(s, seen) || !mounted) return;
      await Navigator.of(context).push<void>(
        PageRouteBuilder(
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (_, _, _) => OfflineHtmlPage(
            references: widget.references,
            path: widget.path,
            current: widget.current,
            approvedBytes: seen.bytes,
            blockedDependencies: seen.links.any(
              (dep) =>
                  dep.status == ReferenceStatus.external ||
                  dep.status == ReferenceStatus.outsideProject,
            ),
          ),
        ),
      );
    } finally {
      running = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings(Localizations.localeOf(context).languageCode == 'zh');
    final title = s.get(switch (kind) {
      WorkspaceResourceKind.html => 'projectHtmlDependencies',
      WorkspaceResourceKind.script => 'projectReadOnlySource',
      null => 'projectHtmlReferences',
    });
    return Scaffold(
      appBar: AppBar(
        title: Text(title),
        actions: [
          if (kind == WorkspaceResourceKind.html)
            FutureBuilder<HtmlInspection>(
              future: inspection,
              builder: (context, snapshot) => TextButton(
                onPressed:
                    snapshot.connectionState == ConnectionState.done &&
                        snapshot.hasData &&
                        widget.current()
                    ? () => runHtml(s, snapshot.data!)
                    : null,
                child: Text(s.get('offlineHtmlRun')),
              ),
            ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 900),
            child: !widget.current()
                ? Text(s.error(AppErrorCode.linkUnavailable))
                : kind == WorkspaceResourceKind.script
                ? script(s)
                : kind == WorkspaceResourceKind.html
                ? FutureBuilder<HtmlInspection>(
                    future: inspection,
                    builder: (_, snapshot) => result(
                      s,
                      snapshot,
                      (page) => referenceList(s, page.links),
                    ),
                  )
                : FutureBuilder<List<WorkspaceReference>>(
                    future: markdownLinks,
                    builder: (_, snapshot) =>
                        result(s, snapshot, (refs) => referenceList(s, refs)),
                  ),
          ),
        ),
      ),
    );
  }

  Widget referenceList(Strings s, List<WorkspaceReference> refs) =>
      ListView.builder(
        padding: const EdgeInsets.all(16),
        itemCount: 1 + (refs.isEmpty ? 1 : refs.length),
        itemBuilder: (_, index) => index == 0
            ? pathHeader()
            : refs.isEmpty
            ? Text(s.get('projectNoReferences'))
            : referenceTile(s, refs[index - 1]),
      );

  Widget pathHeader() => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: SelectableText(
      widget.displayPath ?? widget.path,
      key: const ValueKey('project-resource-path'),
      style: Theme.of(context).textTheme.titleMedium,
    ),
  );

  Widget result<T>(
    Strings s,
    AsyncSnapshot<T> snapshot,
    Widget Function(T) content,
  ) {
    if (snapshot.error case final error?) {
      return Center(
        child: Text(
          s.error(error is AppError ? error.code : AppErrorCode.storageFailed),
        ),
      );
    }
    final value = snapshot.data;
    return value == null
        ? const Center(child: CircularProgressIndicator())
        : content(value);
  }

  Widget referenceTile(Strings s, WorkspaceReference reference) {
    final path = reference.path;
    final status = reference.status;
    final opening = path != null && WorkspaceResourceKind.of(path) != null;
    final message = switch (status) {
      ReferenceStatus.local => null,
      ReferenceStatus.missing => s.get('projectReferenceMissing'),
      ReferenceStatus.outsideProject => s.get('projectReferenceOutside'),
      ReferenceStatus.external => s.get('projectReferenceExternal'),
      ReferenceStatus.unreadable => s.get('projectReferenceUnreadable'),
    };
    return ListTile(
      leading: Icon(
        status == ReferenceStatus.local ? Icons.link : Icons.link_off,
      ),
      title: Text(path ?? reference.label ?? message!),
      subtitle: path == null && reference.label != null ? Text(message!) : null,
      trailing: opening ? const Icon(Icons.chevron_right) : null,
      onTap: opening ? () => open(path) : null,
    );
  }

  Widget script(Strings s) => FutureBuilder<String>(
    future: source,
    builder: (context, snapshot) => result(
      s,
      snapshot,
      (code) => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          pathHeader(),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(s.get('projectScriptUsers')),
            onExpansionChanged: (open) {
              if (!open || users != null || !widget.current()) return;
              setState(() {
                users = widget.references.scriptUsers(
                  widget.path,
                  current: () => mounted && widget.current(),
                );
              });
            },
            children: [
              if (users != null)
                FutureBuilder<ScriptUsers>(
                  future: users,
                  builder: (context, snapshot) => result(
                    s,
                    snapshot,
                    (data) => Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (data.incomplete) ...[
                          Text(s.get('projectScriptLookupIncomplete')),
                          for (final path in data.unreadableDirectories)
                            Text(
                              path.isEmpty ? s.get('workspaceRoot') : '$path/',
                            ),
                          for (final path in data.unreadablePages) Text(path),
                          if (data.unparseablePages.isNotEmpty) ...[
                            Text(s.get('projectUnparseableHtmlPages')),
                            for (final path in data.unparseablePages)
                              Text(path),
                          ],
                        ],
                        if (!data.incomplete && data.pages.isEmpty)
                          Text(s.get('projectNoReferences')),
                        for (final path in data.pages)
                          referenceTile(
                            s,
                            WorkspaceReference(
                              ReferenceStatus.local,
                              path: path,
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
          const Divider(),
          _ScriptSource(source: code, strings: s),
        ],
      ),
    ),
  );
}

class _ScriptSource extends StatefulWidget {
  const _ScriptSource({required this.source, required this.strings});
  final String source;
  final Strings strings;

  @override
  State<_ScriptSource> createState() => _ScriptSourceState();
}

class _ScriptSourceState extends State<_ScriptSource> {
  static const _chunkSize = 12000;
  late final edges = _split(widget.source);
  int index = 0;

  static List<int> _split(String source) {
    final offsets = [0];
    while (offsets.last + _chunkSize < source.length) {
      final split = offsets.last + _chunkSize;
      final unit = source.codeUnitAt(split);
      offsets.add(unit >= 0xdc00 && unit <= 0xdfff ? split - 1 : split);
    }
    return [...offsets, source.length];
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (edges.length > 2)
        Row(
          children: [
            IconButton(
              tooltip: widget.strings.get('previousSourcePage'),
              onPressed: index == 0 ? null : () => setState(() => index--),
              icon: const Icon(Icons.chevron_left),
            ),
            Expanded(
              child: Text(
                widget.strings.sourcePage(index + 1, edges.length - 1),
              ),
            ),
            IconButton(
              tooltip: widget.strings.get('nextSourcePage'),
              onPressed: index + 2 == edges.length
                  ? null
                  : () => setState(() => index++),
              icon: const Icon(Icons.chevron_right),
            ),
          ],
        ),
      SelectableText(
        widget.source.substring(edges[index], edges[index + 1]),
        key: ValueKey(('project-script-source', index)),
        style: const TextStyle(fontFamily: 'monospace'),
      ),
    ],
  );
}
