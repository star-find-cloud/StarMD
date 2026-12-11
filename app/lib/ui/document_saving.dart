part of '../main.dart';

extension _DocumentSaving on _HomeState {
  bool handleSaveShortcut(KeyEvent event) {
    final keys = HardwareKeyboard.instance;
    final session = sessions[selected];
    if (!mounted ||
        session == null ||
        event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.keyS ||
        !keys.isControlPressed ||
        keys.isAltPressed ||
        keys.isShiftPressed ||
        ModalRoute.of(context)?.isCurrent != true) {
      return false;
    }
    if (!busy) unawaited(run(() => saveDocument(session)));
    return true;
  }

  void attachSaving(DocumentStore workspace, DocumentSession session) {
    if (!Platform.isWindows) return;
    late final AutoSave schedule;
    bool attached() =>
        mounted &&
        workspace == activeStore &&
        sessions[session.path] == session &&
        autoSaves[session] == schedule;
    schedule = AutoSave(
      session: session,
      enabled: () => models.value.autoSave,
      composing: () => composing(session),
      blocked: () =>
          !attached() ||
          manualActions.contains(session) ||
          externalStates.containsKey(session),
      save: () async {
        if (!attached()) return;
        final path = session.path;
        final revision = session.revision;
        bool valid() =>
            schedule.canSave &&
            session.path == path &&
            session.revision == revision;
        rebuild(() => automaticWrites.add(session));
        try {
          final link = linkedDocuments[path];
          if (link == null && path.startsWith(LinkedDocument.keyPrefix)) {
            throw const AppError(AppErrorCode.linkAccessLost);
          }
          final outcome =
              await (link?.save(
                    session,
                    workspace.queue,
                    stillCurrent: valid,
                  ) ??
                  workspace.save(session, stillCurrent: valid));
          if (!attached()) return;
          saveFailures.remove(session);
          if (outcome.cleanupFailed) showMessage(s.get('saveCleanupWarning'));
          // No repository command or workspace rescan on the typing path.
          if (!session.dirty) {
            if (selected == path && !outcome.cleanupFailed) {
              transientNotice(s.get('saved'));
            }
            previews[path] = session.text.substring(
              0,
              session.text.length.clamp(0, 512),
            );
          }
        } catch (error, stack) {
          if (!attached()) return;
          final code = error is AppError
              ? error.code
              : AppErrorCode.storageFailed;
          if (code == AppErrorCode.operationCancelled) return;
          widget.diagnostics?.record(DiagnosticStage.save, error, stack);
          if (code == AppErrorCode.fileChangedExternally) {
            markExternal(session, _ExternalState.conflict);
          } else {
            saveFailures[session] = code;
          }
          if (selected == path) monitor?.recheck();
        } finally {
          if (attached()) rebuild(() => automaticWrites.remove(session));
        }
      },
    );
    autoSaves[session] = schedule;
    liveControllers[session.path]?.inputStateChanged = schedule.inputChanged;
  }

  void detachSaving(DocumentSession session) {
    liveControllers[session.path]?.inputStateChanged = null;
    autoSaves.remove(session)?.dispose();
    automaticWrites.remove(session);
    manualWrites.remove(session);
    manualActions.remove(session);
    saveFailures.remove(session);
  }

  Future<void> flushAutoSaves() async {
    await Future.wait(autoSaves.values.map((save) => save.flush()));
  }

  Future<void> withManualAction(
    DocumentSession session,
    Future<void> Function() action,
  ) async {
    if (!manualActions.add(session)) return;
    try {
      await action();
    } finally {
      manualActions.remove(session);
    }
  }
}
