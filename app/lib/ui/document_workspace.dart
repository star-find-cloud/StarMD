part of '../main.dart';

/// Width bands for the document workspace, measured in logical pixels from
/// its available constraints. Android keeps the existing single-pane flow.
enum _DocumentWorkspaceLayout {
  compact,
  split,
  wide;

  static _DocumentWorkspaceLayout forWidth(
    double width, {
    required bool android,
  }) {
    if (android || width < 860) return compact;
    return width < 1200 ? split : wide;
  }

  bool get usesOutlineDrawer => this == compact;
}

enum _DesktopDocumentPane { files, outline }

/// The divider owns only its gesture state; the layout retains pane widths.
class _DesktopPaneDivider extends StatefulWidget {
  const _DesktopPaneDivider({
    super.key,
    required this.label,
    required this.width,
    required this.direction,
    required this.onResize,
  });

  final String label;
  final double width;
  final int direction;
  final ValueChanged<double?> onResize;

  @override
  State<_DesktopPaneDivider> createState() => _DesktopPaneDividerState();
}

class _DesktopPaneDividerState extends State<_DesktopPaneDivider> {
  double? _startX;
  double _startWidth = 0;
  bool _hovered = false;
  bool _focused = false;

  void adjust(double delta) => widget.onResize(widget.width + delta);

  void endDrag() => setState(() => _startX = null);

  @override
  Widget build(BuildContext context) => Semantics(
    label: widget.label,
    onIncrease: () => adjust(16),
    onDecrease: () => adjust(-16),
    child: Focus(
      onFocusChange: (focused) => setState(() => _focused = focused),
      onKeyEvent: (_, event) {
        if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
          return KeyEventResult.ignored;
        }
        final delta = switch (event.logicalKey) {
          LogicalKeyboardKey.arrowLeft => -16.0,
          LogicalKeyboardKey.arrowRight => 16.0,
          _ => 0.0,
        };
        if (delta == 0) return KeyEventResult.ignored;
        adjust(delta * widget.direction);
        return KeyEventResult.handled;
      },
      child: MouseRegion(
        cursor: SystemMouseCursors.resizeColumn,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onDoubleTap: () => widget.onResize(null),
          onHorizontalDragStart: (event) => setState(() {
            _startX = event.globalPosition.dx;
            _startWidth = widget.width;
          }),
          onHorizontalDragUpdate: (event) {
            final start = _startX;
            if (start != null) {
              widget.onResize(
                _startWidth +
                    (event.globalPosition.dx - start) * widget.direction,
              );
            }
          },
          onHorizontalDragEnd: (_) => endDrag(),
          onHorizontalDragCancel: endDrag,
          child: SizedBox(
            width: 9,
            child: Center(
              child: ColoredBox(
                color: _hovered || _focused || _startX != null
                    ? Theme.of(context).colorScheme.primary
                    : context.ruleColor,
                child: const SizedBox(width: 2, height: double.infinity),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// The document browser can be placed on a page or in a workspace pane.
class _DocumentBrowserPane extends StatelessWidget {
  const _DocumentBrowserPane({required this.header, required this.tree});

  final Widget header;
  final Widget tree;

  @override
  Widget build(BuildContext context) => Column(
    children: [
      header,
      const SizedBox(height: 4),
      Expanded(child: tree),
    ],
  );
}

class _WorkspaceFileTree extends StatelessWidget {
  const _WorkspaceFileTree({required this.browser, required this.buildList});

  final WorkspaceBrowser? browser;
  final Widget Function(double width, WorkspaceBrowser? browser) buildList;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final collection = browser;
      if (collection == null) return buildList(constraints.maxWidth, null);
      return ListenableBuilder(
        listenable: collection,
        builder: (context, _) => buildList(constraints.maxWidth, collection),
      );
    },
  );
}

/// Presentation only: Home continues to own the session, editor and actions.
class _DocumentEditorPane extends StatelessWidget {
  const _DocumentEditorPane({
    required this.editor,
    required this.actions,
    this.notices = const [],
  });

  final Widget editor;
  final Widget? actions;
  final List<Widget> notices;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ...notices,
      Expanded(key: const ValueKey('document-editor-body'), child: editor),
      if (actions case final footer?) ...[const SizedBox(height: 8), footer],
    ],
  );
}

extension _DesktopDocumentWorkspace on _HomeState {
  bool desktopFocusActive(_DocumentWorkspaceLayout layout) =>
      _desktopFocusMode &&
      !layout.usesOutlineDrawer &&
      sessions[selected] != null;

  bool desktopFilesShown(
    _DocumentWorkspaceLayout layout,
    LiveDocumentController? controller,
  ) =>
      !desktopFocusActive(layout) &&
      switch (layout) {
        _DocumentWorkspaceLayout.wide => _desktopFilesVisible,
        _DocumentWorkspaceLayout.split =>
          _desktopSplitPane == _DesktopDocumentPane.files ||
              _desktopSplitPane == _DesktopDocumentPane.outline &&
                  (controller == null || controller.engine.sourceMode),
        _DocumentWorkspaceLayout.compact => false,
      };

  bool desktopOutlineShown(
    _DocumentWorkspaceLayout layout,
    LiveDocumentController? controller,
  ) =>
      controller != null &&
      !controller.engine.sourceMode &&
      !desktopFocusActive(layout) &&
      switch (layout) {
        _DocumentWorkspaceLayout.wide => _desktopOutlineVisible,
        _DocumentWorkspaceLayout.split =>
          _desktopSplitPane == _DesktopDocumentPane.outline,
        _DocumentWorkspaceLayout.compact => false,
      };

  void openDesktopDrawer(_DesktopDocumentPane pane, {bool toggle = false}) {
    final files = pane == _DesktopDocumentPane.files;
    final drawer = files ? _desktopFiles : _desktopOutline;
    final other = files ? _desktopOutline : _desktopFiles;
    if (toggle && drawer.currentState?.closeIfOpen() == true) return;
    other.currentState?.closeIfOpen();
    drawer.currentState?.open();
  }

  void toggleDesktopPane(
    _DocumentWorkspaceLayout layout,
    _DesktopDocumentPane pane,
  ) {
    if (layout.usesOutlineDrawer) {
      openDesktopDrawer(pane, toggle: true);
      return;
    }
    final controller = liveControllers[selected];
    final files = pane == _DesktopDocumentPane.files;
    final showing = files
        ? desktopFilesShown(layout, controller)
        : desktopOutlineShown(layout, controller);
    rebuild(() {
      _desktopFocusMode = false;
      if (layout == _DocumentWorkspaceLayout.wide) {
        if (files) {
          _desktopFilesVisible = !showing;
        } else {
          _desktopOutlineVisible = !showing;
        }
      } else {
        _desktopSplitPane = showing ? null : pane;
      }
    });
  }

  void toggleDesktopFocus(_DocumentWorkspaceLayout layout) {
    final session = sessions[selected];
    if (session == null || layout.usesOutlineDrawer) return;
    final wasSheet = documentFindSheetOpen(layout);
    final focus = _documentSearch.focusedInput;
    rebuild(() => _desktopFocusMode = !_desktopFocusMode);
    if (documentFindActive) {
      if (!documentFindSheetOpen(layout) && !_documentSearch.fieldComposing) {
        final restore = wasSheet ? _documentSearch.lastInputFocus : focus;
        if (restore != null) focusDocumentFindAfterLayout(layout, restore);
      }
    } else if (_desktopFocusMode && !documentLocked(session.path)) {
      editorKey.currentState?.widget.focusNode?.requestFocus();
    }
  }

  void quickFindDesktopFile(_DocumentWorkspaceLayout layout) {
    final navigation = navigationRevision;
    if (documentFindActive && _documentSearch.resultsOpen) {
      rebuild(() => _documentSearch.resultsOpen = false);
    }
    if (layout.usesOutlineDrawer) {
      if (sessions[selected] == null) {
        _desktopFileHeader.currentState?.openSearch(selectQuery: true);
        return;
      }
      openDesktopDrawer(_DesktopDocumentPane.files);
    } else {
      rebuild(() {
        _desktopFocusMode = false;
        if (layout == _DocumentWorkspaceLayout.wide) {
          _desktopFilesVisible = true;
        } else {
          _desktopSplitPane = _DesktopDocumentPane.files;
        }
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && navigation == navigationRevision) {
        _desktopFileHeader.currentState?.openSearch(selectQuery: true);
      }
    });
  }

  KeyEventResult desktopWorkspaceKey(
    _DocumentWorkspaceLayout layout,
    KeyEvent event,
  ) {
    if (event is! KeyDownEvent ||
        ModalRoute.of(context)?.isCurrent != true ||
        liveControllers[selected]?.dismissExpandedHtml != null) {
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    if (keys.isAltPressed || keys.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    final findKey = documentFindKey(layout, event);
    if (findKey != KeyEventResult.ignored) return findKey;
    if (keys.isShiftPressed) return KeyEventResult.ignored;
    if (!keys.isControlPressed &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      if (_desktopFiles.currentState?.closeIfOpen() == true ||
          _desktopOutline.currentState?.closeIfOpen() == true) {
        return KeyEventResult.handled;
      }
      final scaffold = homeScaffold.currentState;
      if (scaffold?.isDrawerOpen == true) {
        scaffold!.closeDrawer();
        return KeyEventResult.handled;
      }
      if (documentFindActive &&
          (_documentSearch.fieldComposing ||
              liveControllers[selected]?.input.composing == true)) {
        return KeyEventResult.ignored;
      }
      if (documentFindDismiss(layout)) return KeyEventResult.handled;
      if (desktopFocusActive(layout)) {
        toggleDesktopFocus(layout);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    final session = sessions[selected];
    if (_documentSearch.fieldComposing ||
        session != null && composing(session)) {
      return KeyEventResult.ignored;
    }
    if (keys.isControlPressed &&
        event.logicalKey == LogicalKeyboardKey.keyP &&
        (session != null || tab == 0 && detail == null)) {
      quickFindDesktopFile(layout);
    } else if (!keys.isControlPressed &&
        event.logicalKey == LogicalKeyboardKey.f8 &&
        session != null &&
        !layout.usesOutlineDrawer) {
      toggleDesktopFocus(layout);
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  Widget desktopDocumentWorkspace(
    _DocumentWorkspaceLayout layout,
    DocumentSession? session, {
    required Widget? header,
  }) {
    final wide = layout == _DocumentWorkspaceLayout.wide;
    final controller = session == null ? null : liveControllers[session.path];
    final showFindResults =
        session != null &&
        documentFindActive &&
        _documentSearch.resultsOpen &&
        findResultsInSidebar(layout);
    final showOutline =
        !showFindResults && desktopOutlineShown(layout, controller);
    final showRight = showOutline || showFindResults;
    final showFiles =
        session == null ||
        !(showFindResults && !wide) && desktopFilesShown(layout, controller);
    final showCenter = session != null || wide;

    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final paired = showFiles && showRight;
        final cap = paired
            ? ((width - 590 - 18) / 2).clamp(210.0, 420.0)
            : (width - 530 - 9).clamp(210.0, wide ? 420.0 : 385.0);
        final filesWidth = (_desktopFilesWidth ?? (width * .21).clamp(236, 318))
            .clamp(210, cap)
            .toDouble();
        final outlineWidth =
            (_desktopOutlineWidth ?? (width * .19).clamp(230, 300))
                .clamp(208, cap)
                .toDouble();
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (showFiles)
              SizedBox(
                key: const ValueKey('desktop-file-column'),
                width: showCenter ? filesWidth : width,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!showCenter && header != null) header,
                    Expanded(child: desktopFilesPane()),
                  ],
                ),
              ),
            if (showFiles && session != null)
              _DesktopPaneDivider(
                key: const ValueKey('desktop-files-divider'),
                label: s.get('desktopResizeFiles'),
                width: filesWidth,
                direction: 1,
                onResize: (value) => rebuild(
                  () => _desktopFilesWidth = value?.clamp(210, cap).toDouble(),
                ),
              ),
            if (showCenter)
              Expanded(
                key: const ValueKey('desktop-editor-column'),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (header != null)
                      DecoratedBox(
                        decoration: BoxDecoration(
                          border: Border(
                            bottom: BorderSide(color: context.ruleColor),
                          ),
                        ),
                        child: header,
                      ),
                    Expanded(
                      child: session == null
                          ? Center(
                              child: Text(
                                s.get('chooseDocument'),
                                style: TextStyle(color: context.secondaryText),
                              ),
                            )
                          : ExcludeFocus(
                              excluding: documentLocked(session.path),
                              child: AbsorbPointer(
                                absorbing: documentLocked(session.path),
                                child: Align(
                                  alignment: Alignment.topCenter,
                                  child: ConstrainedBox(
                                    key: const ValueKey(
                                      'desktop-reading-width',
                                    ),
                                    constraints: BoxConstraints(
                                      maxWidth: _desktopFullWidth
                                          ? double.infinity
                                          : 960,
                                    ),
                                    child: SizedBox.expand(
                                      child: Padding(
                                        padding: const EdgeInsets.fromLTRB(
                                          16,
                                          12,
                                          16,
                                          24,
                                        ),
                                        child: documentEditorPane(
                                          session,
                                          layout: layout,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                    ),
                  ],
                ),
              ),
            if (showRight) ...[
              _DesktopPaneDivider(
                key: const ValueKey('desktop-outline-divider'),
                label: s.get('desktopResizeOutline'),
                width: outlineWidth,
                direction: -1,
                onResize: (value) => rebuild(
                  () =>
                      _desktopOutlineWidth = value?.clamp(208, cap).toDouble(),
                ),
              ),
              SizedBox(
                key: const ValueKey('desktop-outline-column'),
                width: outlineWidth,
                child: showFindResults
                    ? documentFindResults(layout)
                    : outline(
                        controller!,
                        () => toggleDesktopPane(
                          layout,
                          _DesktopDocumentPane.outline,
                        ),
                      ),
              ),
            ],
          ],
        );
      },
    );
  }

  Widget desktopFilesPane() => Material(
    key: const ValueKey('desktop-workspace-files'),
    color: context.panelColor,
    child: DecoratedBox(
      decoration: BoxDecoration(
        border: Border(right: BorderSide(color: context.ruleColor)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 10, 13, 12),
        child: documentBrowser(desktop: true),
      ),
    ),
  );

  Widget desktopFilesDrawer(VoidCallback close) => Drawer(
    backgroundColor: context.panelColor,
    surfaceTintColor: Colors.transparent,
    child: SafeArea(
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsetsDirectional.only(start: 12),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    s.get('documentFiles'),
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                CloseButton(onPressed: close),
              ],
            ),
          ),
          Expanded(child: desktopFilesPane()),
        ],
      ),
    ),
  );

  Widget desktopDocumentPath(DocumentSession session) {
    final path = displayPath(session.path);
    final name = path.split('/').last;
    final parent = documentParent(path);
    final folder = parent.isEmpty ? workspaceLabel : parent;
    return Tooltip(
      key: const ValueKey('desktop-document-path'),
      message: path,
      child: Row(
        children: [
          Flexible(
            child: Text(
              folder,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13, color: context.secondaryText),
            ),
          ),
          Icon(Icons.chevron_right, size: 16, color: context.secondaryText),
          Expanded(
            flex: 2,
            child: Text(
              name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
            ),
          ),
        ],
      ),
    );
  }
}
