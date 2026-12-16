// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// core/src/file-access.ts and permission.ts; uses StarMD's workspace authority.
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/errors/app_error.dart';
import '../../files/document_store.dart';
import '../session/session_runner.dart';
import '../session/session_tool_permission.dart';
import '../session/session_tool_runtime.dart';

/// File tools operate on an ordinary selected host directory. Opaque document
/// grants (for example Android content URIs) require their own provider.
final class OpenCodeFileWorkspace {
  OpenCodeFileWorkspace({
    required this.documents,
    required this.permissions,
    required this.scopeFor,
    this.editorFor,
  });

  final DocumentStore documents;
  final SessionToolPermission permissions;
  final SessionToolScope Function(SessionToolInvocation invocation) scopeFor;

  /// Optional live editor snapshot for a genuinely attached selection.
  /// The callback uses the canonical absolute file path.
  final DocumentSession? Function(String path)? editorFor;

  Directory get root => documents.root.absolute;

  /// Maps model paths to the selected workspace. Permission cannot authorize
  /// another root, an opaque URI, or reserved metadata paths.
  String canonical(String input) {
    if (input.isEmpty ||
        input.contains('\u0000') ||
        RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*:(?![/\\]|$)').hasMatch(input) ||
        input.contains('://')) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    final path = p.normalize(
      p.isAbsolute(input) ? input : p.join(root.path, input),
    );
    final local = relative(path);
    if (local.isNotEmpty && !DocumentStore.validRelativePath(local)) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    return path;
  }

  String relative(String canonical) {
    if (p.equals(root.path, canonical)) return '';
    if (!p.isWithin(root.path, canonical)) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    return p.split(p.relative(canonical, from: root.path)).join('/');
  }

  Future<FileSystemEntityType> inspect(String canonical) =>
      documents.inspectWorkspacePath(relative(canonical));

  bool selectionOnly(SessionToolInvocation invocation, [String? path]) =>
      (path == null
              ? scopeFor(invocation)
              : scopeFor(invocation).forTarget(path))
          .selectionOnly;

  SessionToolSelection? selectionFor(
    SessionToolInvocation invocation, [
    String? path,
  ]) =>
      (path == null
              ? scopeFor(invocation)
              : scopeFor(invocation).forTarget(path))
          .selection;

  /// Search/list entries require live scope independently of the search root.
  bool visible(
    SessionToolInvocation invocation,
    String canonical, {
    int? start,
    int? end,
    int? revision,
  }) {
    try {
      this.canonical(canonical);
    } on AppError {
      return false;
    }
    return scopeFor(invocation).allowsTarget(
      SessionToolFileTarget(
        canonical,
        start: start,
        end: end,
        revision: revision,
      ),
    );
  }

  SessionToolPermissionRequest _request(
    SessionToolInvocation invocation,
    String action,
    List<String> paths, {
    List<SessionToolFileTarget>? targets,
    List<String>? resources,
    List<String>? save,
  }) => SessionToolPermissionRequest(
    sessionId: invocation.sessionId,
    messageId: invocation.assistantMessageId,
    callId: invocation.call.id,
    action: action,
    resources: resources ?? paths,
    scope: scopeFor(invocation),
    targets: targets ?? [for (final path in paths) SessionToolFileTarget(path)],
    save: save ?? paths,
  );

  bool alreadyAllowed(
    SessionToolInvocation invocation,
    String action,
    String canonical,
  ) =>
      permissions.evaluate(_request(invocation, action, [canonical])) ==
      SessionPermissionEffect.allow;

  /// Ancestor authorization is inherited for enumeration, except where
  /// current access or a more specific deny excludes a descendant.
  bool visibleFor(
    SessionToolInvocation invocation,
    String action,
    String canonical,
  ) =>
      visible(invocation, canonical) &&
      permissions.evaluate(_request(invocation, action, [canonical])) !=
          SessionPermissionEffect.deny;

  void assertCurrentScope(
    SessionToolInvocation invocation,
    String action,
    List<String> paths, {
    List<SessionToolFileTarget>? targets,
  }) => permissions.assertScope(
    _request(invocation, action, paths, targets: targets),
  );

  Future<SessionToolPermissionGrant> authorize(
    SessionToolInvocation invocation,
    String action,
    List<String> paths, {
    List<SessionToolFileTarget>? targets,
    List<String>? resources,
    List<String>? save,
  }) => permissions.authorize(
    _request(
      invocation,
      action,
      paths,
      targets: targets,
      resources: resources,
      save: save,
    ),
    whenCancelled: () => invocation.cancellation.stopSignal,
    check: invocation.cancellation.check,
  );

  SessionLocalToolResult? failure(Object error, String message) {
    if (error is SessionToolPermissionFailure) {
      return SessionToolRuntime.permissionFailure(error);
    }
    if (error is AppError) {
      return failureResult(message, code: error.code.name);
    }
    if (error is FileSystemException) {
      return failureResult(message, code: AppErrorCode.storageFailed.name);
    }
    return null;
  }

  SessionLocalToolResult failureResult(
    String message, {
    String code = 'file.tool_failed',
  }) => SessionLocalToolResult(error: {'type': code, 'message': message});
}
