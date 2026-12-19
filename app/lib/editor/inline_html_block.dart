import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

import '../core/errors/app_error.dart';
import '../files/workspace_references.dart';
import '../l10n/strings.dart';
import '../ui/offline_html_page.dart';
import '../ui/offline_html_viewport.dart';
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
    required this.onDesktopViewport,
    required this.onExpanded,
    required this.captureReturnFocus,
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
  final ValueChanged<OfflineHtmlViewport> onDesktopViewport;
  final ValueChanged<VoidCallback?> onExpanded;
  final VoidCallback Function() captureReturnFocus;
  final VoidCallback? onReplace;
  final VoidCallback? onRemove;

  /// Height of the reference actions in logical pixels, excluding the margin.
  static const toolbarHeight = 48.0;

  /// One toolbar row and the card's bottom margin.
  static const cardChromeHeight = toolbarHeight + 8;

  @override
  State<InlineHtmlReference> createState() => _InlineHtmlReferenceState();
}

class _InlineHtmlReferenceState extends State<InlineHtmlReference> {
  ({String path, HtmlInspection inspection})? _seen;
  String? _problem;
  bool _busy = false;
  bool _running = false;
  OverlayEntry? _preview;
  bool get _expanded => _preview != null;
  final _runtime = GlobalKey();
  // TooltipVisibility inserts or removes RawTooltip. Keep the controls
  // below those wrappers mounted as the toolbar crosses the viewport.
  final _actionKey = GlobalKey();
  final _moreKey = GlobalKey();
  final _expandFocus = FocusNode(debugLabel: 'Expand HTML preview');
  final _previewFocus = FocusScopeNode(debugLabel: 'Expanded HTML preview');
  OfflineHtmlViewport? _desktopViewport;
  LocalHistoryEntry? _expandedHistory;
  VoidCallback? _returnFocus;
  bool _disposing = false;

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

  bool _desktopAndroid(BuildContext context) =>
      _desktopViewport != null &&
      Theme.of(context).platform == TargetPlatform.android;

  void _setDesktopViewport(OfflineHtmlViewport viewport) {
    // Fix the CSS size for this run. Measuring the fitted native view
    // again must not recursively enlarge a page that uses viewport units.
    if (!_current || !_running || _expanded || _desktopViewport != null) {
      return;
    }
    setState(() => _desktopViewport = viewport);
    widget.onDesktopViewport(viewport);
  }

  void _expand() {
    if (!_current || !_running || !widget.visible || _expanded) return;
    final route = ModalRoute.of(context);
    _returnFocus = widget.captureReturnFocus();
    if (route != null) {
      _expandedHistory = LocalHistoryEntry(onRemove: _returnToDocument);
      route.addLocalHistoryEntry(_expandedHistory!);
    }
    // A portal would attach the preview's traversal subtree to the card,
    // which the modal barrier must exclude along with the document.
    final entry = OverlayEntry(builder: _expandedPreview);
    setState(() => _preview = entry);
    Overlay.of(context, rootOverlay: true).insert(entry);
    widget.onExpanded(_collapse);
    // Let the overlay attach and the editor's ExcludeFocus take effect
    // before moving focus. Otherwise the editor's blur can win this frame.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_current && _expanded) _previewFocus.requestFocus();
    });
  }

  void _collapse() {
    final history = _expandedHistory;
    if (history == null) {
      _returnToDocument();
    } else {
      history.remove();
    }
  }

  void _returnToDocument() {
    _expandedHistory = null;
    if (!mounted || _disposing || !_expanded) return;
    setState(_removePreview);
    widget.onExpanded(null);
    final previous = _returnFocus;
    _returnFocus = null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_current && !_expanded) previous?.call();
    });
  }

  void _removePreview() {
    _preview?.remove();
    _preview?.dispose();
    _preview = null;
  }

  @override
  void dispose() {
    _disposing = true;
    _removePreview();
    _expandedHistory?.remove();
    _expandFocus.dispose();
    _previewFocus.dispose();
    super.dispose();
  }

  Widget _surface(BuildContext context, {required bool expanded}) {
    final seen = _seen!;
    return OfflineHtmlSurface(
      key: _runtime,
      references: widget.references,
      path: seen.path,
      current: widget.current,
      globalClip: expanded ? null : widget.clip,
      visible: widget.visible,
      desktopViewport: _desktopAndroid(context) ? _desktopViewport : null,
      onDesktopViewport: Theme.of(context).platform == TargetPlatform.android
          ? _setDesktopViewport
          : null,
      approvedBytes: seen.inspection.bytes,
      blockedDependencies: seen.inspection.links.any(
        (link) =>
            link.status == ReferenceStatus.external ||
            link.status == ReferenceStatus.outsideProject,
      ),
    );
  }

  Widget _expandedPreview(BuildContext context) {
    final s = Strings(Localizations.localeOf(context).languageCode == 'zh');
    final back = s.get('inlineHtmlReturn');
    return Stack(
      fit: StackFit.expand,
      children: [
        ModalBarrier(
          color: Theme.of(context).colorScheme.scrim,
          onDismiss: _collapse,
          semanticsLabel: back,
        ),
        Semantics(
          container: true,
          scopesRoute: true,
          explicitChildNodes: true,
          child: SafeArea(
            child: RotatedBox(
              // Rotate this presentation only, never the reader underneath.
              quarterTurns:
                  _desktopAndroid(context) &&
                      MediaQuery.orientationOf(context) == Orientation.portrait
                  ? 1
                  : 0,
              child: FocusScope(
                node: _previewFocus,
                onKeyEvent: (_, event) {
                  if (event is KeyDownEvent &&
                      event.logicalKey == LogicalKeyboardKey.escape) {
                    _collapse();
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                },
                child: Material(
                  color: Theme.of(context).colorScheme.surface,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        children: [
                          TextButton.icon(
                            onPressed: _collapse,
                            icon: const Icon(Icons.arrow_back),
                            label: Text(back),
                          ),
                          Expanded(
                            child: Text(
                              _seen!.path,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                      Expanded(child: _surface(context, expanded: true)),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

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

  // The control supplies its own name. Give the tooltip portal a separate
  // traversal parent so its overlay stays reachable while hovering.
  Widget _toolbarHint({required String message, required Widget child}) =>
      Semantics(
        container: true,
        child: Tooltip(
          message: message,
          excludeFromSemantics: true,
          child: child,
        ),
      );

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
    final expand = s.get('inlineHtmlExpand');
    final more = s.get('more');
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
          SizedBox(
            height: InlineHtmlReference.toolbarHeight,
            child: Row(
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: widget.onReplace == null
                        ? Text(
                            path,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          )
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
                  child: _toolbarHint(
                    message: action,
                    child: TextButton(
                      key: _actionKey,
                      onPressed: _busy
                          ? null
                          : missing && widget.onReplace != null
                          ? widget.onReplace
                          : _running
                          ? () {
                              setState(() {
                                _running = false;
                                _desktopViewport = null;
                              });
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
                if (_running && _desktopAndroid(context))
                  TextButton(
                    focusNode: _expandFocus,
                    onPressed: widget.visible && !_expanded ? _expand : null,
                    child: Text(s.get('inlineHtmlLandscape')),
                  )
                else if (_running)
                  IconButton(
                    focusNode: _expandFocus,
                    onPressed: widget.visible && !_expanded ? _expand : null,
                    tooltip: expand,
                    icon: Icon(
                      Icons.open_in_full,
                      semanticLabel: TooltipVisibility.of(context)
                          ? null
                          : expand,
                    ),
                  ),
                if (widget.onRemove != null)
                  _toolbarHint(
                    message: more,
                    child: PopupMenuButton<bool>(
                      key: _moreKey,
                      // Keep the tooltip outside the menu button's focus subtree.
                      tooltip: '',
                      icon: Icon(Icons.adaptive.more, semanticLabel: more),
                      iconColor: context.secondaryText,
                      color: workspaceFloatingTheme(context)
                          .colorScheme
                          .surface,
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
                  ),
              ],
            ),
          ),
          if (_running && seen != null)
            Expanded(
              child: _expanded
                  ? const SizedBox.expand()
                  : _surface(context, expanded: false),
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
