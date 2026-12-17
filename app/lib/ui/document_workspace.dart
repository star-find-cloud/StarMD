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
