import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import '../files/workspace_references.dart';
import '../l10n/strings.dart';
import 'offline_html_page.dart';
import 'prototype_widgets.dart';
import 'workspace_resource_source.dart';
import 'workspace_resource_tree.dart';

/// Read-only source, dependency, and reverse-reference views for one project.
class WorkspaceResourcePage extends StatefulWidget {
  const WorkspaceResourcePage({
    super.key,
    required this.references,
    required this.path,
    required this.current,
    this.markdownSource,
    this.displayPath,
    this.onMarkdown,
    this.onInsertHtml,
  });

  final WorkspaceReferences references;
  final String path;
  final bool Function() current;
  final String? markdownSource;
  final String? displayPath;
  final ValueChanged<String>? onMarkdown;
  final Future<void> Function(String)? onInsertHtml;

  @override
  State<WorkspaceResourcePage> createState() => _WorkspaceResourcePageState();
}

class _WorkspaceResourcePageState extends State<WorkspaceResourcePage> {
  WorkspaceResourceKind? get kind => WorkspaceResourceKind.of(widget.path);
  bool get active => mounted && widget.current();

  late final Future<List<WorkspaceReference>> _markdownLinks = widget.references
      .markdownReferences(widget.path, widget.markdownSource!);
  late var _entry = widget.references.readHtmlSource(widget.path);
  late Future<String> _source = kind == WorkspaceResourceKind.html
      ? _entry.then((entry) => entry.text)
      : widget.references.readSource(widget.path);
  late bool _panel = kind == WorkspaceResourceKind.html;
  bool _tree = true;
  Object? _runCheck;
  final _changedPage = ValueNotifier<String?>(null);
  final _inspections = <String, ValueNotifier<Future<HtmlInspection>>>{};
  final _users = ValueNotifier<Future<ScriptUsers>?>(null);
  final _details = ValueNotifier<String?>(null);
  final _panelStorage = PageStorageBucket();

  @override
  void dispose() {
    for (final inspection in _inspections.values) {
      inspection.dispose();
    }
    _users.dispose();
    _details.dispose();
    _changedPage.dispose();
    super.dispose();
  }

  ValueNotifier<Future<HtmlInspection>> _inspect(String path) =>
      _inspections.putIfAbsent(
        path,
        () => ValueNotifier(
          path == widget.path && kind == WorkspaceResourceKind.html
              ? _entry.then(
                  (entry) => widget.references.inspectHtml(path, source: entry),
                )
              : widget.references.inspectHtml(path),
        ),
      );

  void _cancelRunCheck() {
    _runCheck = null;
    _changedPage.value = null;
  }

  void _selectDetail(String? path) {
    _cancelRunCheck();
    _details.value = path;
  }

  void _open(String path) {
    if (!active || path == widget.path) return;
    _cancelRunCheck();
    if (WorkspaceResourceKind.of(path) == null) {
      widget.onMarkdown?.call(path);
      return;
    }
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => WorkspaceResourcePage(
          references: widget.references,
          path: path,
          current: widget.current,
          onMarkdown: widget.onMarkdown,
          onInsertHtml: widget.onInsertHtml,
        ),
      ),
    );
  }

  void _lookup() {
    if (!active) return;
    final refreshIndex = _users.value != null;
    _cancelRunCheck();
    // The published list and any re-opened detail belong to this lookup.
    for (final inspection in _inspections.values) {
      inspection.dispose();
    }
    _inspections.clear();
    late final Future<ScriptUsers> search;
    bool current() => active && identical(_users.value, search);
    search = Future<void>.value().then((_) async {
      if (refreshIndex) {
        await widget.references.browser.refreshIndex(current: current);
      }
      return widget.references.scriptUsers(widget.path, current: current);
    });
    _users.value = search;
  }

  Future<bool> _stillMatches(
    String path,
    HtmlInspection seen,
    ValueNotifier<Future<HtmlInspection>> inspection,
    bool Function() current,
  ) async {
    final entry = widget.references.readHtmlSource(path);
    final refreshed = entry.then(
      (source) => widget.references.inspectHtml(path, source: source),
    );
    try {
      final latest = await refreshed;
      if (!current()) return false;
      if (listEquals(seen.bytes, latest.bytes) &&
          listEquals(
            seen.links.map((r) => (r.status, r.path, r.label)).toList(),
            latest.links.map((r) => (r.status, r.path, r.label)).toList(),
          )) {
        return true;
      }
      if (path == widget.path && !listEquals(seen.bytes, latest.bytes)) {
        setState(() {
          _entry = entry;
          _source = entry.then((source) => source.text);
        });
      }
      _changedPage.value = path;
    } on AppError {
      if (!current()) return false;
    }
    inspection.value = refreshed;
    return false;
  }

  Future<void> _runHtml(
    Strings strings,
    String path,
    HtmlInspection seen,
    BuildContext panelContext,
    Future<HtmlInspection> inspected,
  ) async {
    if (_runCheck != null || !active) return;
    final inspection = _inspections[path];
    if (inspection == null || !identical(inspection.value, inspected)) return;
    final panelRoute = ModalRoute.of(panelContext);
    final check = _runCheck = Object();
    _changedPage.value = null;
    bool current() =>
        active &&
        identical(_runCheck, check) &&
        identical(_inspections[path], inspection) &&
        identical(inspection.value, inspected) &&
        panelContext.mounted &&
        (panelRoute?.isCurrent ?? true);

    try {
      if (!current()) return;
      final ready = await _stillMatches(path, seen, inspection, current);
      if (!mounted || !ready || !current()) return;
      final floatingTheme = workspaceFloatingTheme(context);
      final approved = await showDialog<bool>(
        context: context,
        builder: (context) => Theme(
          data: floatingTheme,
          child: AlertDialog(
            title: Text(strings.get('offlineHtmlRun')),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(path),
                const SizedBox(height: 12),
                Text(strings.get('offlineHtmlTrustPrompt')),
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(strings.get('cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(strings.get('offlineHtmlRunOnce')),
              ),
            ],
          ),
        ),
      );
      if (approved != true || !current()) return;
      final confirmed = await _stillMatches(path, seen, inspection, current);
      if (!mounted || !confirmed || !current()) return;
      await Navigator.of(context).push<void>(
        PageRouteBuilder(
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (_, _, _) => OfflineHtmlPage(
            references: widget.references,
            path: path,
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
      if (identical(_runCheck, check)) _runCheck = null;
    }
  }

  void _showPanel(Strings strings, bool desktop) {
    if (!active) return;
    if (kind == WorkspaceResourceKind.script) {
      _selectDetail(null);
      _lookup();
    }
    if (desktop) {
      setState(() => _panel = !_panel);
      return;
    }
    final floatingTheme = workspaceFloatingTheme(context);
    unawaited(
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        showDragHandle: true,
        backgroundColor: floatingTheme.colorScheme.surface,
        useSafeArea: true,
        builder: (sheetContext) => SizedBox(
          height: MediaQuery.sizeOf(sheetContext).height * .68,
          child: Theme(
            data: floatingTheme,
            child: PopScope(
              canPop: false,
              onPopInvokedWithResult: (popped, _) {
                if (popped) return;
                if (_details.value != null) {
                  _selectDetail(null);
                } else {
                  Navigator.pop(sheetContext);
                }
              },
              child: _rightPanel(strings, () {
                _selectDetail(null);
                Navigator.pop(sheetContext);
              }),
            ),
          ),
        ),
      ).whenComplete(() {
        if (mounted) _selectDetail(null);
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final strings = Strings(
      Localizations.localeOf(context).languageCode == 'zh',
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        final desktop =
            Theme.of(context).platform == TargetPlatform.windows &&
            constraints.maxWidth >= 820;
        return Scaffold(
          appBar: AppBar(
            title: Text(
              kind == null
                  ? strings.get('projectHtmlReferences')
                  : p.posix.basename(widget.path),
            ),
            actions: [
              if (kind != null && widget.current()) ...[
                if (desktop)
                  IconButton(
                    tooltip: strings.get(
                      _tree ? 'closeDocumentFiles' : 'documentFiles',
                    ),
                    onPressed: () => setState(() => _tree = !_tree),
                    icon: const Icon(Icons.folder_open_outlined),
                  ),
                if (!desktop || !_panel)
                  TextButton.icon(
                    onPressed: widget.current()
                        ? () => _showPanel(strings, desktop)
                        : null,
                    icon: const Icon(Icons.link),
                    label: Text(
                      strings.get(
                        kind == WorkspaceResourceKind.html
                            ? 'projectHtmlDependencies'
                            : 'projectScriptLookup',
                      ),
                    ),
                  ),
                if (kind == WorkspaceResourceKind.html &&
                    widget.onInsertHtml != null)
                  IconButton(
                    key: const ValueKey('html-reference-insert-from-source'),
                    tooltip: strings.get('htmlReferenceInsert'),
                    onPressed: () => widget.onInsertHtml!(widget.path),
                    icon: const Icon(Icons.add),
                  ),
                FutureBuilder<String>(
                  future: _source,
                  builder: (_, snapshot) => IconButton(
                    tooltip: strings.get('projectCopySource'),
                    onPressed: snapshot.hasData && widget.current()
                        ? () => copyWorkspaceResourceSource(snapshot.data!)
                        : null,
                    icon: const Icon(Icons.copy_outlined),
                  ),
                ),
              ],
            ],
          ),
          body: SafeArea(
            child: !widget.current()
                ? Center(
                    child: Text(strings.error(AppErrorCode.linkUnavailable)),
                  )
                : kind == null
                ? _markdown(strings)
                : Row(
                    children: [
                      if (desktop)
                        Offstage(
                          offstage: !_tree,
                          child: SizedBox(
                            width: 208,
                            child: WorkspaceResourceTree(
                              browser: widget.references.browser,
                              selected: widget.path,
                              strings: strings,
                              open: _open,
                            ),
                          ),
                        ),
                      Expanded(
                        key: const ValueKey('project-resource-source-pane'),
                        child: _sourcePane(strings),
                      ),
                      if (desktop)
                        Offstage(
                          offstage: !_panel,
                          child: SizedBox(
                            width: constraints.maxWidth >= 1100 ? 340 : 290,
                            child:
                                _panel ||
                                    _users.value != null ||
                                    _inspections.containsKey(widget.path)
                                ? DecoratedBox(
                                    decoration: BoxDecoration(
                                      border: Border(
                                        left: BorderSide(
                                          color: context.ruleColor,
                                        ),
                                      ),
                                    ),
                                    child: _rightPanel(strings, () {
                                      _selectDetail(null);
                                      setState(() => _panel = false);
                                    }),
                                  )
                                : const SizedBox.shrink(),
                          ),
                        ),
                    ],
                  ),
          ),
        );
      },
    );
  }

  Widget _sourcePane(Strings strings) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 6, 16, 10),
        child: Row(
          children: [
            Expanded(
              child: SelectableText(
                widget.displayPath ?? widget.path,
                key: const ValueKey('project-resource-path'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            const SizedBox(width: 8),
            Text(
              strings.get('projectReadOnlySource'),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ],
        ),
      ),
      const Divider(height: 1),
      Expanded(
        child: FutureBuilder<String>(
          future: _source,
          builder: (_, snapshot) => _result(strings, snapshot, (code) {
            return WorkspaceResourceSource(
              key: ValueKey(code),
              source: code,
              language: kind == WorkspaceResourceKind.html
                  ? 'html'
                  : 'javascript',
              strings: strings,
            );
          }),
        ),
      ),
    ],
  );

  Widget _markdown(Strings strings) => FutureBuilder<List<WorkspaceReference>>(
    future: _markdownLinks,
    builder: (_, snapshot) => _result(strings, snapshot, (links) {
      return ListView(
        padding: const EdgeInsets.all(16),
        children: [
          SelectableText(widget.displayPath ?? widget.path),
          if (links.isEmpty) Text(strings.get('projectNoReferences')),
          for (final link in links) _reference(strings, link),
        ],
      );
    }),
  );

  Widget _rightPanel(Strings strings, VoidCallback close) => PageStorage(
    bucket: _panelStorage,
    child: ValueListenableBuilder<String?>(
      valueListenable: _details,
      builder: (context, details, _) => Column(
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 10, end: 6),
            child: Row(
              children: [
                if (details != null)
                  BackButton(onPressed: () => _selectDetail(null)),
                Expanded(
                  child: Text(
                    strings.get(
                      kind == WorkspaceResourceKind.html || details != null
                          ? 'projectHtmlDependencies'
                          : 'projectScriptUsers',
                    ),
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                if (kind == WorkspaceResourceKind.script && details == null)
                  IconButton(
                    tooltip: strings.get('refresh'),
                    icon: const Icon(Icons.refresh),
                    onPressed: () => _lookup(),
                  ),
                CloseButton(onPressed: close),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: kind == WorkspaceResourceKind.html
                ? _dependencies(strings, widget.path)
                : IndexedStack(
                    index: details == null ? 0 : 1,
                    children: [
                      _scriptUsers(strings),
                      if (details != null)
                        _dependencies(strings, details, backlink: widget.path)
                      else
                        const SizedBox.shrink(),
                    ],
                  ),
          ),
        ],
      ),
    ),
  );

  Widget _scriptUsers(Strings strings) =>
      ValueListenableBuilder<Future<ScriptUsers>?>(
        valueListenable: _users,
        builder: (context, future, _) => FutureBuilder<ScriptUsers>(
          future: future,
          builder: (_, snapshot) => _result(strings, snapshot, (data) {
            final missing = [
              for (final directory in data.unreadableDirectories)
                (
                  directory.isEmpty
                      ? strings.get('workspaceRoot')
                      : '$directory/',
                  strings.get('projectReferenceUnreadable'),
                ),
              for (final path in data.unreadablePages)
                (path, strings.get('projectReferenceUnreadable')),
              for (final path in data.unparseablePages)
                (path, strings.get('error_htmlDependenciesUnparseable')),
            ];
            return ListView.builder(
              key: const PageStorageKey('project-script-users'),
              padding: const EdgeInsets.all(8),
              itemCount: 1 + missing.length + data.pages.length,
              itemBuilder: (_, index) {
                if (index == 0) {
                  if (data.incomplete) {
                    return ListTile(
                      leading: const Icon(Icons.warning_amber_outlined),
                      title: Text(strings.get('projectScriptLookupIncomplete')),
                      subtitle: data.unparseablePages.isEmpty
                          ? null
                          : Text(strings.get('projectUnparseableHtmlPages')),
                      trailing: _retryLookup(strings),
                    );
                  }
                  return data.pages.isEmpty
                      ? ListTile(
                          title: Text(strings.get('projectNoReferences')),
                          trailing: _retryLookup(strings),
                        )
                      : ListTile(
                          title: Text(
                            strings.projectReferenceCount(data.pages.length),
                          ),
                        );
                }
                final row = index - 1;
                if (row < missing.length) {
                  return ListTile(
                    title: Text(missing[row].$1),
                    subtitle: Text(missing[row].$2),
                  );
                }
                final path = data.pages[row - missing.length];
                return ListTile(
                  leading: const Icon(Icons.web_outlined),
                  title: Text(p.posix.basename(path)),
                  subtitle: Text(path),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: active ? () => _selectDetail(path) : null,
                );
              },
            );
          }),
        ),
      );

  Widget _retryLookup(Strings strings) => TextButton(
    onPressed: () => _lookup(),
    child: Text(strings.get('projectScriptLookupAgain')),
  );

  Widget _dependencies(
    Strings strings,
    String path, {
    String? backlink,
  }) => ValueListenableBuilder<Future<HtmlInspection>>(
    valueListenable: _inspect(path),
    builder: (_, future, _) => FutureBuilder<HtmlInspection>(
      future: future,
      builder: (context, snapshot) => _result(strings, snapshot, (data) {
        final groups = <String, List<WorkspaceReference>>{};
        for (final reference in data.links) {
          final ext = p.posix
              .extension(reference.path ?? reference.label ?? '')
              .toLowerCase();
          final group = switch (ext) {
            '.js' || '.mjs' => 'projectDependencyScripts',
            '.css' => 'projectDependencyStyles',
            '.png' ||
            '.apng' ||
            '.jpg' ||
            '.jpeg' ||
            '.gif' ||
            '.svg' ||
            '.webp' ||
            '.avif' ||
            '.bmp' ||
            '.ico' => 'projectDependencyImages',
            _ => 'projectDependencyOther',
          };
          (groups[group] ??= []).add(reference);
        }
        return Column(
          children: [
            if (backlink != null)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: Text(
                    path,
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ),
              ),
            Wrap(
              spacing: 8,
              children: [
                if (backlink != null)
                  TextButton.icon(
                    onPressed: active ? () => _open(path) : null,
                    icon: const Icon(Icons.code),
                    label: Text(strings.get('projectViewSource')),
                  ),
                TextButton.icon(
                  onPressed: active
                      ? () => _runHtml(strings, path, data, context, future)
                      : null,
                  icon: const Icon(Icons.play_arrow_outlined),
                  label: Text(strings.get('offlineHtmlRun')),
                ),
              ],
            ),
            ValueListenableBuilder<String?>(
              valueListenable: _changedPage,
              builder: (context, changed, _) => changed == path
                  ? Padding(
                      padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          strings.get('offlineHtmlDependenciesChanged'),
                        ),
                      ),
                    )
                  : const SizedBox.shrink(),
            ),
            Expanded(
              child: ListView(
                key: PageStorageKey(('project-html-deps', path)),
                padding: const EdgeInsets.all(8),
                children: [
                  if (groups.isEmpty)
                    ListTile(title: Text(strings.get('projectNoReferences'))),
                  for (final group in const [
                    'projectDependencyScripts',
                    'projectDependencyStyles',
                    'projectDependencyImages',
                    'projectDependencyOther',
                  ])
                    if (groups[group] case final references?) ...[
                      Padding(
                        padding: const EdgeInsetsDirectional.only(
                          start: 12,
                          top: 12,
                        ),
                        child: Text(
                          strings.get(group),
                          style: Theme.of(context).textTheme.titleSmall,
                        ),
                      ),
                      for (final link in references)
                        _reference(
                          strings,
                          link,
                          selected:
                              link.path != null &&
                              backlink != null &&
                              (link.path == backlink ||
                                  Theme.of(context).platform ==
                                          TargetPlatform.windows &&
                                      p.windows.equals(link.path!, backlink)),
                        ),
                    ],
                ],
              ),
            ),
          ],
        );
      }),
    ),
  );

  Widget _result<T>(
    Strings strings,
    AsyncSnapshot<T> snapshot,
    Widget Function(T) content,
  ) {
    if (snapshot.connectionState != ConnectionState.done) {
      return const Center(child: CircularProgressIndicator());
    }
    if (snapshot.error case final error?) {
      return Center(
        child: Text(
          strings.error(
            error is AppError ? error.code : AppErrorCode.storageFailed,
          ),
        ),
      );
    }
    final data = snapshot.data;
    return data == null ? const SizedBox.shrink() : content(data);
  }

  Widget _reference(
    Strings strings,
    WorkspaceReference reference, {
    bool selected = false,
  }) {
    final path = reference.path;
    final opening =
        !selected && path != null && WorkspaceResourceKind.of(path) != null;
    final message = switch (reference.status) {
      ReferenceStatus.local => null,
      ReferenceStatus.missing => strings.get('projectReferenceMissing'),
      ReferenceStatus.outsideProject => strings.get('projectReferenceOutside'),
      ReferenceStatus.external => strings.get('projectReferenceExternal'),
      ReferenceStatus.unreadable => strings.get('projectReferenceUnreadable'),
    };
    return ListTile(
      selected: selected,
      selectedColor: context.foreground,
      selectedTileColor: context.panelColor,
      leading: Icon(
        reference.status == ReferenceStatus.local ? Icons.link : Icons.link_off,
      ),
      title: Text(path ?? reference.label ?? message!),
      subtitle: selected
          ? Text(strings.get('projectCurrentScript'))
          : path == null && reference.label != null
          ? Text(message!)
          : null,
      trailing: opening ? const Icon(Icons.chevron_right) : null,
      onTap: opening && active ? () => _open(path) : null,
    );
  }
}
