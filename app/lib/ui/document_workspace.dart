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
  final Widget actions;
  final List<Widget> notices;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      ...notices,
      Expanded(key: const ValueKey('document-editor-body'), child: editor),
      const SizedBox(height: 8),
      actions,
    ],
  );
}

extension _DesktopDocumentWorkspace on _HomeState {
  Widget desktopDocumentWorkspace(
    _DocumentWorkspaceLayout layout,
    DocumentSession? session, {
    required Widget? header,
  }) {
    final wide = layout == _DocumentWorkspaceLayout.wide;
    final split = layout == _DocumentWorkspaceLayout.split;
    final controller = session == null ? null : liveControllers[session.path];
    final hasOutline = controller != null && !controller.engine.sourceMode;
    final showOutline = hasOutline && (wide || split && _desktopSplitOutline);
    final showFiles = session == null || wide || split && !showOutline;
    final showCenter = session != null || wide;

    return LayoutBuilder(
      builder: (context, constraints) => Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (showFiles)
            SizedBox(
              key: const ValueKey('desktop-file-column'),
              // Use pane proportions from the prototype without starving
              // the editor at the minimum two- and three-pane widths.
              width: showCenter
                  ? (constraints.maxWidth * .21).clamp(236, 318).toDouble()
                  : constraints.maxWidth,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!showCenter && header != null) header,
                  Expanded(child: desktopFilesPane()),
                ],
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
                              child: Padding(
                                padding: const EdgeInsets.fromLTRB(
                                  16,
                                  12,
                                  16,
                                  24,
                                ),
                                child: documentEditorPane(session),
                              ),
                            ),
                          ),
                  ),
                ],
              ),
            ),
          if (showOutline)
            SizedBox(
              width: (constraints.maxWidth * .19).clamp(230, 300).toDouble(),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  border: Border(left: BorderSide(color: context.ruleColor)),
                ),
                child: Padding(
                  padding: const EdgeInsets.only(left: 1),
                  child: outline(
                    controller,
                    wide
                        ? null
                        : () => rebuild(() => _desktopSplitOutline = false),
                  ),
                ),
              ),
            ),
        ],
      ),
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
        child: documentBrowser(),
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
