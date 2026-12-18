part of '../main.dart';

extension _DocumentOutline on _HomeState {
  Future<void> followLink(DocumentSession session, String destination) async {
    if (sessions[selected] != session) return;
    try {
      if (destination.trim().isEmpty) {
        throw const AppError(AppErrorCode.linkUnavailable);
      }
      final uri = Uri.parse(destination);
      if (uri.hasScheme) {
        await openWebLink(uri);
        return;
      }
      if (session.path.startsWith(LinkedDocument.keyPrefix) &&
          uri.path.isNotEmpty) {
        throw const AppError(AppErrorCode.linkUnavailable);
      }
      final target = uri.path.isEmpty
          ? session.path
          : linkedMarkdownPath(session.path, uri);
      final store = activeStore;
      final anchor = Uri.decodeComponent(uri.fragment).toLowerCase();
      if (target != session.path) {
        await open(target);
        if (!mounted || selected != target || store != activeStore) return;
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || selected != target || store != activeStore) return;
        final controller = liveControllers[target];
        if (controller == null || controller.engine.sourceMode) return;
        if (anchor.isEmpty) {
          editorKey.currentState?.revealSource(0);
          return;
        }
        for (final row in controller.outlineRows) {
          if (row.kind != live.RowKind.heading) continue;
          final title = row.text.trim().toLowerCase();
          if (title == anchor ||
              title.replaceAll(RegExp(r'\s+'), '-') == anchor) {
            editorKey.currentState?.revealSource(row.sourceForDisplay(0));
            return;
          }
        }
        showMessage(s.error(AppErrorCode.linkUnavailable));
      });
    } catch (_) {
      throw const AppError(AppErrorCode.linkUnavailable);
    }
  }

  Widget outlineDrawer(LiveDocumentController controller, VoidCallback close) =>
      Drawer(
        backgroundColor: context.panelColor,
        surfaceTintColor: Colors.transparent,
        child: SafeArea(child: outline(controller, close, closeOnJump: true)),
      );

  Widget outline(
    LiveDocumentController controller,
    VoidCallback? close, {
    bool closeOnJump = false,
  }) {
    return Material(
      key: const ValueKey('document-outline'),
      color: context.panelColor,
      surfaceTintColor: Colors.transparent,
      child: Column(
        children: [
          SizedBox(
            height: 48,
            child: Row(
              children: [
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    s.get('outline'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Theme.of(context).textTheme.titleSmall,
                  ),
                ),
                if (close != null)
                  IconButton(
                    tooltip: s.get('closeOutline'),
                    onPressed: close,
                    icon: const Icon(Icons.close),
                  ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListenableBuilder(
              listenable: controller.input,
              builder: (context, _) {
                final engine = controller.engine;
                final revision = engine.revision;
                final entries = controller.outlineRows;
                if (entries.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(s.get('noOutline')),
                  );
                }
                return ListView.builder(
                  primary: false,
                  itemCount: entries.length,
                  itemBuilder: (context, index) {
                    final row = entries[index];
                    final indent = (row.headingLevel - 1).clamp(0, 5) * 9.0;
                    Widget tile({required bool active}) => ListTile(
                      key: ValueKey(row.firstLine),
                      selected: active,
                      selectedColor: Theme.of(context)
                          .colorScheme
                          .onSecondaryContainer,
                      selectedTileColor: Theme.of(context)
                          .colorScheme
                          .secondaryContainer,
                      dense: true,
                      contentPadding: EdgeInsetsDirectional.only(
                        start: 12 + indent,
                        end: 8,
                      ),
                      title: Text(
                        row.text.trim(),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontWeight: active || row.headingLevel == 1
                              ? FontWeight.w600
                              : FontWeight.normal,
                        ),
                      ),
                      onTap: () {
                        if (closeOnJump) close?.call();
                        if (engine.sourceMode ||
                            engine.revision != revision ||
                            liveControllers[selected] != controller) {
                          return;
                        }
                        editorKey.currentState?.revealSource(
                          row.sourceForDisplay(0),
                        );
                      },
                    );
                    if (Theme.of(context).platform != TargetPlatform.windows ||
                        row.kind != live.RowKind.heading) {
                      return tile(active: false);
                    }
                    return ValueListenableBuilder<int?>(
                      key: ValueKey(row.firstLine),
                      valueListenable: controller.readingHeading,
                      builder: (context, heading, _) =>
                          tile(active: heading == row.firstLine),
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
}

/// Document drawers unmount when a desktop panel becomes inline. Their
/// controllers are separate from the Scaffold that owns AI history.
class _DesktopWorkspaceDrawer extends StatefulWidget {
  const _DesktopWorkspaceDrawer({
    super.key,
    required this.buildDrawer,
    required this.onCoverageChanged,
  });

  final Widget Function(VoidCallback close) buildDrawer;
  final VoidCallback onCoverageChanged;

  @override
  State<_DesktopWorkspaceDrawer> createState() =>
      _DesktopWorkspaceDrawerState();
}

class _DesktopWorkspaceDrawerState extends State<_DesktopWorkspaceDrawer> {
  final _drawer = GlobalKey<DrawerControllerState>();
  final _body = GlobalKey();
  bool _open = false;

  // DrawerController announces closing at the start of the animation.
  // The scrim still covers the editor until its child is unmounted.
  bool get coversEditor => _open || _body.currentContext != null;

  void _onDrawerChanged(bool open) {
    if (_open == open) return;
    _open = open;
    if (open) widget.onCoverageChanged();
  }

  void open() => _drawer.currentState?.open();

  bool closeIfOpen() {
    if (!_open) return false;
    _drawer.currentState?.close();
    return true;
  }

  @override
  Widget build(BuildContext context) => DrawerController(
    key: _drawer,
    alignment: DrawerAlignment.start,
    enableOpenDragGesture: false,
    drawerCallback: _onDrawerChanged,
    child: _WorkspaceDrawerBody(
      key: _body,
      onRemoved: widget.onCoverageChanged,
      child: widget.buildDrawer(closeIfOpen),
    ),
  );
}

class _WorkspaceDrawerBody extends StatefulWidget {
  const _WorkspaceDrawerBody({
    super.key,
    required this.onRemoved,
    required this.child,
  });

  final VoidCallback onRemoved;
  final Widget child;

  @override
  State<_WorkspaceDrawerBody> createState() => _WorkspaceDrawerBodyState();
}

class _WorkspaceDrawerBodyState extends State<_WorkspaceDrawerBody> {
  @override
  void dispose() {
    final onRemoved = widget.onRemoved;
    WidgetsBinding.instance.addPostFrameCallback((_) => onRemoved());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
