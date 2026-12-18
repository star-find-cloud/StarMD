import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

import '../core/errors/app_error.dart';
import '../files/workspace_references.dart';
import '../l10n/strings.dart';
import '../ui/offline_html_page.dart';
import '../ui/prototype_widgets.dart';

/// A reference owns its approval and runtime, not the Markdown document.
class InlineHtmlReference extends StatefulWidget {
  const InlineHtmlReference({
    super.key,
    required this.references,
    required this.document,
    required this.reference,
    required this.current,
    required this.visible,
    required this.clip,
    required this.onRunning,
    this.onReplace,
    this.onRemove,
  });

  final WorkspaceReferences references;
  final String document;
  final String reference;
  final bool Function() current;
  final bool visible;
  final Rect clip;
  final ValueChanged<bool> onRunning;
  final VoidCallback? onReplace;
  final VoidCallback? onRemove;

  @override
  State<InlineHtmlReference> createState() => _InlineHtmlReferenceState();
}

class _InlineHtmlReferenceState extends State<InlineHtmlReference> {
  ({String path, HtmlInspection inspection})? _seen;
  String? _problem;
  bool _busy = false;
  bool _running = false;

  @override
  void initState() {
    super.initState();
    if (widget.onReplace != null) _checkMissing();
  }

  Future<void> _checkMissing() async {
    final resolved = await widget.references.resolve(
      widget.document,
      widget.reference,
      kind: WorkspaceResourceKind.html,
    );
    if (_current &&
        !_busy &&
        _seen == null &&
        resolved.status == ReferenceStatus.missing) {
      setState(() => _problem = 'projectReferenceMissing');
    }
  }

  bool get _current => mounted && widget.current();

  Future<({String path, HtmlInspection inspection})?> _inspect() async {
    final refs = widget.references;
    final resolved = await refs.resolve(
      widget.document,
      widget.reference,
      kind: WorkspaceResourceKind.html,
    );
    if (!_current) return null;
    final path = resolved.path;
    if (path == null) {
      setState(() => _problem = _referenceIssue(resolved.status));
      return null;
    }
    try {
      final inspection = await refs.inspectHtml(path);
      if (!_current) return null;
      return (path: path, inspection: inspection);
    } on AppError catch (error) {
      if (_current) {
        setState(
          () => _problem = switch (error.code) {
            AppErrorCode.htmlDependenciesUnparseable =>
              'error_htmlDependenciesUnparseable',
            AppErrorCode.linkUnavailable => 'projectReferenceOutside',
            _ => 'projectReferenceUnreadable',
          },
        );
      }
      return null;
    }
  }

  bool _matches(HtmlInspection a, HtmlInspection b) =>
      listEquals(a.bytes, b.bytes) &&
      listEquals(
        a.links.map((item) => (item.status, item.path, item.label)).toList(),
        b.links.map((item) => (item.status, item.path, item.label)).toList(),
      );

  Future<void> _run(Strings s) async {
    if (_busy || !_current) return;
    setState(() {
      _busy = true;
      _problem = null;
    });
    final route = ModalRoute.of(context);
    bool isOnDocument() =>
        _current && widget.visible && (route?.isCurrent ?? true);
    try {
      final seen = _seen;
      final candidate = await _inspect();
      if (candidate == null || !isOnDocument()) return;
      setState(() => _seen = candidate);
      if (seen == null) return;
      if (seen.path != candidate.path ||
          !_matches(seen.inspection, candidate.inspection)) {
        setState(() => _problem = 'offlineHtmlDependenciesChanged');
        return;
      }
      if (!mounted) return;
      final floatingTheme = workspaceFloatingTheme(context);
      final approved = await showDialog<bool>(
        context: context,
        builder: (context) => Theme(
          data: floatingTheme,
          child: AlertDialog(
            title: Text(s.get('offlineHtmlRun')),
            content: Text(
              '${candidate.path}\n\n${s.get('offlineHtmlTrustPrompt')}',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(s.get('cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(s.get('offlineHtmlRunOnce')),
              ),
            ],
          ),
        ),
      );
      if (approved != true || !isOnDocument()) return;
      final fresh = await _inspect();
      if (fresh == null || !isOnDocument()) return;
      if (fresh.path != candidate.path ||
          !_matches(fresh.inspection, candidate.inspection)) {
        setState(() {
          _seen = fresh;
          _problem = 'offlineHtmlDependenciesChanged';
        });
        return;
      }
      setState(() => _running = true);
      widget.onRunning(true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  static String _referenceIssue(ReferenceStatus status) => switch (status) {
    ReferenceStatus.external => 'offlineHtmlBlocked',
    ReferenceStatus.outsideProject => 'projectReferenceOutside',
    ReferenceStatus.missing => 'projectReferenceMissing',
    ReferenceStatus.unreadable => 'projectReferenceUnreadable',
    ReferenceStatus.local => '',
  };

  @override
  Widget build(BuildContext context) {
    final s = Strings(Localizations.localeOf(context).languageCode == 'zh');
    final seen = _seen;
    final missing = _problem == 'projectReferenceMissing';
    final path = seen?.path ?? widget.reference;
    final action = missing && widget.onReplace != null
        ? s.get('htmlReferenceReselect')
        : _running
        ? MaterialLocalizations.of(context).closeButtonLabel
        : s.get(seen == null ? 'inlineHtmlInspect' : 'offlineHtmlRun');
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.hardEdge,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: widget.onReplace == null
                      ? Text(path, maxLines: 1, overflow: TextOverflow.ellipsis)
                      : Align(
                          alignment: AlignmentDirectional.centerStart,
                          child: TextButton(
                            onPressed: _busy ? null : widget.onReplace,
                            child: Text(
                              path,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                ),
              ),
              Flexible(
                flex: 2,
                child: Tooltip(
                  message: action,
                  child: TextButton(
                    onPressed: _busy
                        ? null
                        : missing && widget.onReplace != null
                        ? widget.onReplace
                        : _running
                        ? () {
                            setState(() => _running = false);
                            widget.onRunning(false);
                          }
                        : () => _run(s),
                    child: Text(
                      action,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
              ),
              if (widget.onRemove != null)
                PopupMenuButton<bool>(
                  tooltip: s.get('more'),
                  color: workspaceFloatingTheme(context).colorScheme.surface,
                  enabled: !_busy,
                  onSelected: (remove) {
                    if (remove) {
                      widget.onRemove?.call();
                    } else {
                      widget.onReplace?.call();
                    }
                  },
                  itemBuilder: (context) {
                    final color = workspaceFloatingTheme(context)
                        .colorScheme
                        .onSurface;
                    return [
                      PopupMenuItem(
                        value: false,
                        child: Text(
                          s.get('htmlReferenceReplace'),
                          style: TextStyle(color: color),
                        ),
                      ),
                      PopupMenuItem(
                        value: true,
                        child: Text(
                          s.get('htmlReferenceRemove'),
                          style: TextStyle(color: color),
                        ),
                      ),
                    ];
                  },
                ),
            ],
          ),
          if (_running && seen != null)
            Expanded(
              child: OfflineHtmlSurface(
                references: widget.references,
                path: seen.path,
                current: widget.current,
                globalClip: widget.clip,
                visible: widget.visible,
                approvedBytes: seen.inspection.bytes,
                blockedDependencies: seen.inspection.links.any(
                  (link) =>
                      link.status == ReferenceStatus.external ||
                      link.status == ReferenceStatus.outsideProject,
                ),
              ),
            )
          else
            Expanded(
              child: ListView(
                primary: false,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                children: [
                  if (_problem case final issue?)
                    Semantics(liveRegion: true, child: Text(s.get(issue))),
                  if (seen == null)
                    Text(s.get('offlineHtmlTrustPrompt'))
                  else
                    for (final link in seen.inspection.links)
                      Text(
                        [
                          if (link.status != ReferenceStatus.local)
                            s.get(_referenceIssue(link.status)),
                          ?(link.path ?? link.label),
                        ].join('  '),
                      ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Render inert Markdown fragments in Flutter, not as executable pages.
class InlineHtmlFragment extends StatelessWidget {
  const InlineHtmlFragment({super.key, required this.source});
  final String source;

  @override
  Widget build(BuildContext context) {
    final fragment = html.parseFragment(source);
    for (final node in fragment.querySelectorAll(
      'script,style,link,iframe,object,embed,template,base',
    )) {
      node.remove();
    }
    return ListView(
      primary: false,
      padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 8),
      children: [
        for (final node in fragment.nodes)
          if (node case dom.Text(:final data) when data.trim().isNotEmpty)
            Padding(padding: const EdgeInsets.all(8), child: Text(data.trim()))
          else if (node case final dom.Element element
              when element.localName == 'details')
            ExpansionTile(
              title: Text(element.querySelector('summary')?.text ?? ''),
              children: [
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(() {
                    element.querySelector('summary')?.remove();
                    return element.text.trim();
                  }()),
                ),
              ],
            )
          else if (node case final dom.Element element)
            Padding(
              padding: const EdgeInsets.all(8),
              child: Text(element.text.trim()),
            ),
      ],
    );
  }
}
