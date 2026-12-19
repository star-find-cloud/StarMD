import 'dart:async';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import '../editor/html_reference_edit.dart';
import '../files/workspace_browser.dart';
import '../files/workspace_references.dart';
import '../l10n/strings.dart';
import 'prototype_widgets.dart';

/// Selects a workspace HTML path without opening the file or executing it.
DialogRoute<String> htmlReferencePickerRoute(
  BuildContext context, {
  required WorkspaceBrowser browser,
  required String document,
  String? original,
  String initialDirectory = '',
  String? initialSelection,
}) {
  final theme = workspaceFloatingTheme(context);
  return DialogRoute<String>(
    context: context,
    builder: (context) => Theme(
      data: theme,
      child: _HtmlReferencePicker(
        browser: browser,
        document: document,
        original: original,
        initialDirectory: initialDirectory,
        initialSelection: initialSelection,
      ),
    ),
  );
}

class _HtmlReferencePicker extends StatefulWidget {
  const _HtmlReferencePicker({
    required this.browser,
    required this.document,
    required this.original,
    required this.initialDirectory,
    required this.initialSelection,
  });

  final WorkspaceBrowser browser;
  final String document;
  final String? original;
  final String initialDirectory;
  final String? initialSelection;

  @override
  State<_HtmlReferencePicker> createState() => _HtmlReferencePickerState();
}

class _HtmlReferencePickerState extends State<_HtmlReferencePicker> {
  final _search = TextEditingController();
  final _expanded = <String>{''};
  String _directory = '';
  String? _selection;
  String _query = '';
  bool _opening = true;
  bool _searching = false;
  bool _searchedProject = false;
  int _indexedRevision = -1;
  List<String> _htmlPaths = [];
  WorkspaceBrowser get _browser => widget.browser;

  @override
  void initState() {
    super.initState();
    _browser.addListener(_reconcileDirectory);
    unawaited(_open());
  }

  Future<void> _load(String path, {bool refresh = false}) async {
    try {
      await _browser.load(path, refresh: refresh);
    } on AppError {
      // The index exposes the affected directory's status to this picker.
    }
  }

  Future<void> _open() async {
    await _load('', refresh: true);
    if (!mounted || !_opening) return;
    var nearest = '';
    for (final segment in widget.initialDirectory.split('/')) {
      if (segment.isEmpty) continue;
      final path = nearest.isEmpty ? segment : '$nearest/$segment';
      final page = _browser.page(nearest);
      if (!(page?.directories.contains(path) ?? false)) break;
      _expanded.add(nearest);
      nearest = path;
      await _load(path, refresh: true);
      if (!mounted || !_opening) return;
    }
    nearest = _existingDirectory(nearest);
    setState(() {
      _directory = nearest;
      _expanded.add(nearest);
      _opening = false;
      final initial = widget.initialSelection;
      if (_browser.page(nearest)?.resourceFiles.contains(initial) == true) {
        _selection = initial;
      }
    });
  }

  @override
  void dispose() {
    _browser.removeListener(_reconcileDirectory);
    _search.dispose();
    super.dispose();
  }

  String _existingDirectory(String path) {
    while (path.isNotEmpty && !_browser.directories.contains(path)) {
      path = _parent(path);
    }
    return path;
  }

  void _reconcileDirectory() {
    final directory = _existingDirectory(_directory);
    if (directory == _directory) return;
    setState(() {
      _directory = directory;
      _expanded.add(directory);
      if (_query.isEmpty) _selection = null;
    });
    if (_query.isEmpty) unawaited(_load(directory));
  }

  void _browse(String path) {
    path = _existingDirectory(path);
    _search.clear();
    setState(() {
      _opening = false;
      _directory = path;
      _query = '';
      _selection = null;
      _expanded.add(path);
    });
    unawaited(_load(path, refresh: true));
  }

  Future<void> _searchProject() async {
    _searchedProject = true;
    setState(() => _searching = true);
    try {
      await _browser.refreshIndex(current: () => mounted);
      if (mounted) await _browser.discover();
    } on AppError {
      // Report partial or unreadable results tracked by the shared index.
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  void _filter(String text) {
    final query = text.trim().toLowerCase().replaceAll('\\', '/');
    if (query == _query) return;
    if (query.isEmpty) {
      _browse(_directory);
      return;
    }
    setState(() {
      _opening = false;
      _query = query;
      _selection = null;
    });
    if (!_searchedProject) unawaited(_searchProject());
  }

  String _parent(String path) {
    final parent = p.posix.dirname(path);
    return parent == '.' ? '' : parent;
  }

  Iterable<String> _crumbs() sync* {
    yield '';
    var path = '';
    for (final name in _directory.split('/')) {
      if (name.isEmpty) continue;
      path = path.isEmpty ? name : '$path/$name';
      yield path;
    }
  }

  Iterable<({String path, int depth})> _tree(String path, int depth) sync* {
    yield (path: path, depth: depth);
    if (!_expanded.contains(path)) return;
    for (final child in _browser.page(path)?.directories ?? const <String>[]) {
      yield* _tree(child, depth + 1);
    }
  }

  List<String> _matches() {
    if (_indexedRevision != _browser.indexRevision) {
      _indexedRevision = _browser.indexRevision;
      _htmlPaths =
          _browser.resourceFiles
              .where(
                (path) =>
                    WorkspaceResourceKind.of(path) ==
                    WorkspaceResourceKind.html,
              )
              .toList()
            ..sort();
    }
    return _htmlPaths
        .where((path) => path.toLowerCase().contains(_query))
        .toList();
  }

  Widget _directoryTree(Strings s) {
    final rows = _tree('', 0).toList();
    return ListView.builder(
      key: const PageStorageKey('html-reference-tree'),
      itemCount: rows.length,
      itemBuilder: (_, index) {
        final (:path, :depth) = rows[index];
        final expanded = _expanded.contains(path);
        final page = _browser.page(path);
        return ListTile(
          key: ValueKey('html-reference-tree:$path'),
          dense: true,
          selected: _directory == path && _query.isEmpty,
          contentPadding: EdgeInsetsDirectional.only(
            start: 4 + depth * 12.0,
            end: 4,
          ),
          minLeadingWidth: 20,
          leading: IconButton(
            icon: Icon(
              expanded ? Icons.expand_more : Icons.chevron_right,
              size: 18,
            ),
            tooltip: s.get(
              expanded
                  ? 'htmlReferenceCollapseFolder'
                  : 'htmlReferenceExpandFolder',
            ),
            onPressed: page?.directories.isEmpty == true
                ? null
                : () {
                    setState(() {
                      if (expanded) {
                        _expanded.remove(path);
                      } else {
                        _expanded.add(path);
                      }
                    });
                    if (!expanded) unawaited(_load(path));
                  },
          ),
          title: Text(
            path.isEmpty ? s.get('workspaceRoot') : p.posix.basename(path),
            overflow: TextOverflow.ellipsis,
          ),
          onTap: () => _browse(path),
        );
      },
    );
  }

  Widget _fileList(
    Strings s,
    List<String> dirs,
    List<String> files, {
    required bool compact,
  }) {
    final searching = _query.isNotEmpty;
    final incomplete = searching && _browser.indexIncomplete;
    final loading =
        _opening ||
        (searching
            ? _searching || _browser.discovering
            : _browser.page(_directory) == null &&
                  !_browser.unreadable(_directory));
    return Column(
      children: [
        if (loading) const LinearProgressIndicator(),
        if (incomplete)
          Padding(
            padding: const EdgeInsets.all(8),
            child: Text(s.get('htmlReferenceSearchIncomplete')),
          ),
        Expanded(
          child: dirs.isEmpty && files.isEmpty
              ? Center(
                  child: loading
                      ? null
                      : Text(
                          s.get(
                            _browser.unreadable(_directory) && !searching
                                ? 'projectReferenceUnreadable'
                                : 'htmlReferenceEmpty',
                          ),
                        ),
                )
              : ListView.builder(
                  key: ValueKey(('html-reference-list', _directory, _query)),
                  itemCount: dirs.length + files.length,
                  itemBuilder: (_, index) {
                    if (index < dirs.length) {
                      final path = dirs[index];
                      return ListTile(
                        key: ValueKey('html-reference-directory:$path'),
                        dense: compact,
                        leading: const Icon(Icons.folder_outlined),
                        title: Text(p.posix.basename(path)),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => _browse(path),
                      );
                    }
                    final path = files[index - dirs.length];
                    return ListTile(
                      key: ValueKey('html-reference-file:$path'),
                      dense: compact,
                      selected: _selection == path,
                      leading: Icon(
                        _selection == path
                            ? Icons.check_circle_outline
                            : Icons.web_outlined,
                      ),
                      title: Text(p.posix.basename(path)),
                      subtitle: searching ? Text(path) : null,
                      onTap: () => setState(() {
                        _opening = false;
                        _selection = path;
                      }),
                    );
                  },
                ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = Strings(Localizations.localeOf(context).languageCode == 'zh');
    return LayoutBuilder(
      builder: (context, bounds) {
        final wide =
            Theme.of(context).platform == TargetPlatform.windows &&
            bounds.maxWidth >= 800;
        final keyboardHeight = MediaQuery.viewInsetsOf(context).bottom;
        // Keep the list usable above the search keyboard. The normal header,
        // path bar and footer together otherwise take most of a short sheet.
        final compact = bounds.maxHeight - keyboardHeight < 420;
        final actionDensity = compact ? VisualDensity.compact : null;
        return Dialog(
          alignment: wide ? Alignment.center : Alignment.bottomCenter,
          insetPadding: wide ? const EdgeInsets.all(24) : EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: wide
                ? BorderRadius.circular(16)
                : const BorderRadius.vertical(top: Radius.circular(20)),
          ),
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            width: wide ? 820 : bounds.maxWidth,
            height: wide ? 660 : bounds.maxHeight * .90,
            child: ListenableBuilder(
              listenable: _browser,
              builder: (context, _) {
                final page = _browser.page(_directory);
                final dirs = _query.isEmpty
                    ? page?.directories ?? const <String>[]
                    : const <String>[];
                final files = _query.isNotEmpty
                    ? _matches()
                    : (page?.resourceFiles ?? const <String>[])
                          .where(
                            (path) =>
                                WorkspaceResourceKind.of(path) ==
                                WorkspaceResourceKind.html,
                          )
                          .toList();
                final selected = files.contains(_selection) ? _selection : null;
                final relative = selected == null
                    ? null
                    : htmlReferencePath(widget.document, selected);
                final crumbs = _crumbs().toList();
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!wide && !compact)
                      Center(
                        child: Container(
                          width: 30,
                          height: 4,
                          margin: const EdgeInsets.only(top: 8),
                          decoration: BoxDecoration(
                            color: Theme.of(context).colorScheme.outlineVariant,
                            borderRadius: BorderRadius.circular(2),
                          ),
                        ),
                      ),
                    ListTile(
                      dense: !wide || compact,
                      visualDensity: actionDensity,
                      title: Text(
                        s.get('htmlReferenceTitle'),
                        style: Theme.of(context).textTheme.titleLarge,
                      ),
                      subtitle: Text(
                        s
                            .get('htmlReferenceCurrentDocument')
                            .replaceFirst('{path}', widget.document),
                        maxLines: compact ? 1 : 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: IconButton(
                        tooltip: MaterialLocalizations.of(context)
                            .closeButtonTooltip,
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.pop(context),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: TextField(
                        key: const ValueKey('html-reference-search'),
                        controller: _search,
                        onChanged: _filter,
                        decoration: InputDecoration(
                          isDense: true,
                          contentPadding: compact
                              ? const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 6,
                                )
                              : null,
                          prefixIconConstraints: compact
                              ? const BoxConstraints.tightFor(
                                  width: 40,
                                  height: 40,
                                )
                              : null,
                          suffixIconConstraints: compact
                              ? const BoxConstraints.tightFor(
                                  width: 40,
                                  height: 40,
                                )
                              : null,
                          border: const OutlineInputBorder(),
                          labelText: s.get('htmlReferenceSearch'),
                          prefixIcon: const Icon(Icons.search),
                          suffixIcon: _query.isEmpty
                              ? null
                              : IconButton(
                                  tooltip: s.get('htmlReferenceClearSearch'),
                                  onPressed: () {
                                    _search.clear();
                                    _filter('');
                                  },
                                  icon: const Icon(Icons.close),
                                ),
                        ),
                      ),
                    ),
                    const Divider(height: 1),
                    Expanded(
                      child: Row(
                        children: [
                          if (wide) ...[
                            SizedBox(width: 224, child: _directoryTree(s)),
                            const VerticalDivider(width: 1),
                          ],
                          Expanded(
                            child: Column(
                              children: [
                                Row(
                                  children: [
                                    IconButton(
                                      tooltip: s.get('htmlReferenceParent'),
                                      visualDensity: actionDensity,
                                      onPressed: _directory.isEmpty || _opening
                                          ? null
                                          : () => _browse(_parent(_directory)),
                                      icon: const Icon(Icons.arrow_upward),
                                    ),
                                    Expanded(
                                      child: SingleChildScrollView(
                                        scrollDirection: Axis.horizontal,
                                        child: Row(
                                          children: [
                                            for (final path in crumbs) ...[
                                              if (path.isNotEmpty)
                                                const Icon(
                                                  Icons.chevron_right,
                                                  size: 16,
                                                ),
                                              TextButton(
                                                key: ValueKey(
                                                  'html-reference-crumb:$path',
                                                ),
                                                style: TextButton.styleFrom(
                                                  visualDensity: actionDensity,
                                                ),
                                                onPressed:
                                                    path == _directory &&
                                                        _query.isEmpty
                                                    ? null
                                                    : () => _browse(path),
                                                child: Text(
                                                  path.isEmpty
                                                      ? s.get('workspaceRoot')
                                                      : p.posix.basename(path),
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                Expanded(
                                  child: _fileList(
                                    s,
                                    dirs,
                                    files,
                                    compact: compact,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    Padding(
                      padding: EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: compact ? 3 : 8,
                      ),
                      child: Semantics(
                        liveRegion: true,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (!compact)
                              Text(
                                s.get('htmlReferencePreviewLabel'),
                                style: Theme.of(context).textTheme.labelMedium,
                              ),
                            if (!compact) const SizedBox(height: 2),
                            Text(
                              relative != null
                                  ? '![[$relative]]'
                                  : widget.original != null
                                  ? '![[${widget.original}]]'
                                  : s.get('htmlReferenceSelect'),
                              key: const ValueKey('html-reference-preview'),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: relative == null
                                  ? null
                                  : const TextStyle(fontFamily: 'monospace'),
                            ),
                          ],
                        ),
                      ),
                    ),
                    Padding(
                      padding: EdgeInsets.fromLTRB(12, 0, 16, compact ? 0 : 8),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [
                          TextButton(
                            style: TextButton.styleFrom(
                              visualDensity: actionDensity,
                            ),
                            onPressed: () => Navigator.pop(context),
                            child: Text(s.get('cancel')),
                          ),
                          const SizedBox(width: 8),
                          FilledButton(
                            key: const ValueKey('html-reference-apply'),
                            style: FilledButton.styleFrom(
                              visualDensity: actionDensity,
                            ),
                            onPressed: selected == null
                                ? null
                                : () => Navigator.pop(context, selected),
                            child: Text(
                              s.get(
                                widget.original == null
                                    ? 'htmlReferenceInsert'
                                    : 'htmlReferenceReplace',
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        );
      },
    );
  }
}
