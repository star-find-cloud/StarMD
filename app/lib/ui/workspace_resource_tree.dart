import 'dart:async';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import '../files/workspace_browser.dart';
import '../files/workspace_references.dart';
import '../l10n/strings.dart';
import 'prototype_widgets.dart';

/// Read-only navigation for the resource workspace. This uses the existing
/// project-owned index and does not read files or open an editor itself.
class WorkspaceResourceTree extends StatefulWidget {
  const WorkspaceResourceTree({
    super.key,
    required this.browser,
    required this.selected,
    required this.strings,
    required this.open,
  });

  final WorkspaceBrowser browser;
  final String selected;
  final Strings strings;
  final ValueChanged<String> open;

  @override
  State<WorkspaceResourceTree> createState() => _WorkspaceResourceTreeState();
}

class _WorkspaceResourceTreeState extends State<WorkspaceResourceTree> {
  final _expanded = <String>{};
  String _query = '';
  bool _search = false;

  @override
  void initState() {
    super.initState();
    unawaited(_revealSelected());
  }

  Future<void> _revealSelected() async {
    try {
      await widget.browser.load('');
      var parent = '';
      for (final segment in widget.selected.split('/')..removeLast()) {
        if (!mounted) return;
        parent = parent.isEmpty ? segment : '$parent/$segment';
        _expanded.add(parent);
        await widget.browser.load(parent);
      }
      if (mounted) setState(() {});
    } on AppError {
      // The browser exposes the same incomplete/error state it uses at Home.
      if (mounted) setState(() {});
    }
  }

  Future<void> _discover() async {
    try {
      await widget.browser.discover();
    } on AppError {
      // Display partial results already indexed by the project browser.
    }
  }

  @override
  Widget build(BuildContext context) => Material(
    color: context.panelColor,
    child: Column(
      children: [
        Padding(
          padding: const EdgeInsetsDirectional.only(start: 12),
          child: Row(
            children: [
              Expanded(child: Text(widget.strings.get('documentFiles'))),
              IconButton(
                tooltip: widget.strings.get(_search ? 'closeSearch' : 'search'),
                icon: Icon(_search ? Icons.close : Icons.search),
                onPressed: () => setState(() {
                  _search = !_search;
                  if (!_search) _query = '';
                }),
              ),
            ],
          ),
        ),
        if (_search)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: TextField(
              autofocus: true,
              decoration: InputDecoration(
                hintText: widget.strings.get('search'),
              ),
              onChanged: (query) {
                if (_query.isEmpty && query.trim().isNotEmpty) {
                  unawaited(_discover());
                }
                setState(() => _query = query.trim().toLowerCase());
              },
            ),
          ),
        Expanded(
          child: AnimatedBuilder(
            animation: widget.browser,
            builder: (_, _) {
              final rows = <({String path, int depth, bool directory})>[];
              void walk(String path, int depth) {
                final page = widget.browser.page(path);
                if (page == null) return;
                for (final dir in page.directories) {
                  rows.add((path: dir, depth: depth, directory: true));
                  if (_expanded.contains(dir)) walk(dir, depth + 1);
                }
                for (final file in page.browsableFiles) {
                  rows.add((path: file, depth: depth, directory: false));
                }
              }

              if (_query.isEmpty) {
                walk('', 0);
              } else {
                final matches =
                    widget.browser.browsableFiles
                        .where((path) => path.toLowerCase().contains(_query))
                        .toList()
                      ..sort();
                for (final file in matches) {
                  rows.add((path: file, depth: 0, directory: false));
                }
              }
              return ListView.builder(
                key: const PageStorageKey('project-resource-tree'),
                itemCount: rows.length,
                itemBuilder: (context, index) {
                  final row = rows[index];
                  return ListTile(
                    key: ValueKey(('resource-tree', row.path)),
                    dense: true,
                    contentPadding: EdgeInsetsDirectional.only(
                      start: 10 + row.depth * 12.0,
                      end: 4,
                    ),
                    selected: row.path == widget.selected,
                    leading: Icon(
                      row.directory
                          ? _expanded.contains(row.path)
                                ? Icons.folder_open
                                : Icons.folder_outlined
                          : WorkspaceResourceKind.of(row.path) ==
                                WorkspaceResourceKind.html
                          ? Icons.web_outlined
                          : Icons.description_outlined,
                      size: 18,
                    ),
                    title: Text(
                      p.posix.basename(row.path),
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: _query.isEmpty ? null : Text(row.path),
                    onTap: row.directory
                        ? () {
                            final expand = !_expanded.contains(row.path);
                            setState(() {
                              if (expand) {
                                _expanded.add(row.path);
                              } else {
                                _expanded.remove(row.path);
                              }
                            });
                            if (expand) {
                              unawaited(widget.browser.load(row.path));
                            }
                          }
                        : () => widget.open(row.path),
                  );
                },
              );
            },
          ),
        ),
      ],
    ),
  );
}
