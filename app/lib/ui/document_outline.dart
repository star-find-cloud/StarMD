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
        final engine = liveControllers[target]?.engine;
        if (engine == null || engine.sourceMode) return;
        if (anchor.isEmpty) {
          editorKey.currentState?.revealSource(0);
          return;
        }
        for (final row in engine.document.projection.rows) {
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

  Widget outline(LiveDocumentController controller, VoidCallback close) {
    final overlay = Theme.of(context).platform == TargetPlatform.android;
    return Material(
      key: const ValueKey('document-outline'),
      color: context.panelColor,
      surfaceTintColor: Colors.transparent,
      child: Column(
        children: [
          Row(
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
              IconButton(
                tooltip: s.get('closeOutline'),
                onPressed: close,
                icon: const Icon(Icons.close),
              ),
            ],
          ),
          const Divider(height: 1),
          Expanded(
            child: ListenableBuilder(
              listenable: controller.input,
              builder: (context, _) {
                final engine = controller.engine;
                final revision = engine.revision;
                final rows = engine.sourceMode
                    ? const <live.ProjectedRow>[]
                    : engine.document.projection.rows;
                final entries = rows
                    .where(
                      (r) =>
                          r.kind == live.RowKind.heading &&
                          r.text.trim().isNotEmpty,
                    )
                    .toList();
                if (entries.isEmpty) {
                  entries.addAll(
                    rows.where(
                      (r) =>
                          r.kind == live.RowKind.paragraph &&
                          r.text.trim().isNotEmpty,
                    ),
                  );
                }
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
                    return ListTile(
                      key: ValueKey(row.firstLine),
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
                          fontWeight: row.headingLevel == 1
                              ? FontWeight.w600
                              : FontWeight.normal,
                        ),
                      ),
                      onTap: () {
                        if (overlay) close();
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
