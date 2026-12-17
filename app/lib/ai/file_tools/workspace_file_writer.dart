import 'package:path/path.dart' as p;

import '../../core/errors/app_error.dart';
import '../../files/document_store.dart';
import 'workspace_file_identity.dart';
import 'workspace_file_image.dart';

/// Checks only the current operation's original and the live workspace.
/// Callers hold the path locks through preparation, dispatch and publication.
final class WorkspaceFileWriter {
  WorkspaceFileWriter(this.workspace, {this.checkPath});

  final DocumentStore workspace;
  final void Function(String relative)? checkPath;

  Future<WorkspaceFileImage> capture(String relative) =>
      WorkspaceFileImage.capture(workspace, relative, checkPath: checkPath);

  /// Take the native stamp synchronously, before a listener can replace the
  /// just-written file with another one containing the same bytes.
  String? landedIdentity(String relative, {bool directory = false}) =>
      workspaceFileIdentity(
        p.join(workspace.root.path, relative),
        directory: directory,
      );

  Future<void> validate(String relative, WorkspaceFileImage original) async {
    if ((await capture(relative)).version != original.version) {
      throw const AppError(AppErrorCode.fileChangedExternally);
    }
  }

  /// Only hand off the installed stamp if this is still the prepared file.
  String? installedIdentity(String relative, String? expectedEntry) {
    final identity = landedIdentity(relative);
    return workspaceFileEntryId(identity) == expectedEntry ? identity : null;
  }

  /// The store calls [applied] only after the physical change. A null output
  /// removes the file. The original is the one used to derive the new bytes.
  Future<void> apply(
    String relative,
    WorkspaceFileImage original,
    List<int>? output, {
    required void Function() dispatch,
    required Future<void> Function(String? identity) applied,
    ({String path, WorkspaceFileImage image})? destination,
    bool createParents = true,
  }) {
    Future<void> check() async {
      await validate(relative, original);
      if (destination != null) {
        await validate(destination.path, destination.image);
      }
    }

    void authorize() {
      checkPath?.call(relative);
      if (destination != null) {
        checkPath?.call(destination.path);
        // Reading the other endpoint can take time. Recheck both native
        // versions at dispatch before removing the only remaining source.
        if (original.reliable &&
                !original.matchesIdentity(landedIdentity(relative)) ||
            destination.image.reliable &&
                !destination.image.matchesIdentity(
                  landedIdentity(destination.path),
                )) {
          throw const AppError(AppErrorCode.fileChangedExternally);
        }
      }
      dispatch();
    }

    if (output == null) {
      return workspace.removeWorkspaceFile(
        relative,
        check: check,
        dispatch: authorize,
        applied: () => applied(null),
      );
    }
    String? preparedEntry;
    return workspace.replaceWorkspaceBytes(
      relative,
      output,
      createParents: createParents,
      existed: original.bytes != null,
      check: check,
      dispatch: authorize,
      prepared: (path) =>
          preparedEntry = workspaceFileEntryId(workspaceFileIdentity(path)),
      applied: () => applied(installedIdentity(relative, preparedEntry)),
    );
  }
}
