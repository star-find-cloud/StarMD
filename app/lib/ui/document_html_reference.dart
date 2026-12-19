part of '../main.dart';

typedef _WorkspaceHtmlDrag = ({WorkspaceBrowser browser, String path});

extension _DocumentHtmlReference on _HomeState {
  bool canReferenceHtml(DocumentSession? session) =>
      session != null &&
      documentFindCanEdit &&
      browser != null &&
      identical(sessions[selected], session) &&
      !session.path.startsWith(LinkedDocument.keyPrefix) &&
      liveControllers[session.path]?.engine.sourceMode == false;

  Future<bool> changeHtmlReference(
    DocumentSession session,
    WorkspaceBrowser collection, {
    String? original,
    ({int start, int end})? range,
    bool remove = false,
    String? sourceFile,
    int? dropAnchor,
  }) async {
    if (!canReferenceHtml(session) ||
        !identical(browser, collection) ||
        _htmlReferencePickerOpen) {
      return false;
    }
    final controller = liveControllers[session.path]!;
    final revision = controller.engine.revision;
    final anchor = dropAnchor ?? controller.engine.selection.extent;
    final references = WorkspaceReferences(collection);
    bool current() =>
        mounted &&
        canReferenceHtml(session) &&
        identical(browser, collection) &&
        identical(liveControllers[session.path], controller) &&
        controller.engine.revision == revision;

    try {
      String? target = dropAnchor == null ? null : sourceFile;
      if (!remove && dropAnchor == null) {
        final existing = original == null
            ? null
            : await references.resolve(
                session.path,
                original,
                kind: WorkspaceResourceKind.html,
              );
        if (!mounted || !current() || _htmlReferencePickerOpen) return false;
        final initialPath =
            sourceFile ??
            existing?.path ??
            (existing?.status == ReferenceStatus.missing
                ? p.posix.normalize(
                    p.posix.join(
                      p.posix.dirname(session.path),
                      existing!.label,
                    ),
                  )
                : null);
        final parent = initialPath == null ? '' : p.posix.dirname(initialPath);
        final nav = Navigator.of(context);
        final route = htmlReferencePickerRoute(
          context,
          browser: collection,
          document: session.path,
          original: original,
          initialDirectory: parent == '.' ? '' : parent,
          initialSelection: sourceFile,
        );
        rebuild(() => _htmlReferencePickerOpen = true);
        // Apply the confirmed choice as soon as it returns. Keep only the
        // native visibility mask until the closing animation has finished.
        unawaited(
          route.completed.then((_) {
            if (mounted) rebuild(() => _htmlReferencePickerOpen = false);
          }),
        );
        target = await nav.push(route);
        if (target == null || !current()) return false;
      }
      final relative = target == null
          ? null
          : htmlReferencePath(session.path, target);
      if (relative != null) {
        final verified = await references.resolve(
          session.path,
          relative,
          kind: WorkspaceResourceKind.html,
        );
        if (!current()) return false;
        if (verified.path != target) {
          showMessage(
            s.get(switch (verified.status) {
              ReferenceStatus.missing => 'projectReferenceMissing',
              ReferenceStatus.unreadable => 'projectReferenceUnreadable',
              _ => 'projectReferenceOutside',
            }),
          );
          return false;
        }
      }
      if (!current()) return false;
      editHtmlReference(
        controller,
        expectedRevision: revision,
        relativePath: relative,
        anchor: anchor,
        range: range,
      );
      return true;
    } on AppError catch (error) {
      if (mounted) showMessage(s.error(error.code));
      return false;
    }
  }
}
