// Adapted from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// core/src/session/model-request.ts, tool/runtime.ts and to-session-error.ts.
import 'session_runner.dart';
import 'session_tool_permission.dart';
import 'session_tool_registry.dart';

/// The trusted app adapter resolves actual resources, not model-supplied
/// grants. File adapters supply every canonical target and its real range.
/// The scope's predicates read live workspace and editor authority.
typedef SessionToolAccess = ({
  SessionToolScope scope,
  List<String> resources,
  List<SessionToolFileTarget> targets,
  List<String> save,
});

/// Binds the available tools and their executor to the same model request.
/// App tool effects and platform resource resolution are separate from this
/// stage, which owns decoding, permission settlement and result routing.
final class SessionToolRuntime {
  const SessionToolRuntime({
    required this.registry,
    required this.permissions,
    required this.accessFor,
  });

  final SessionToolRegistry registry;
  final SessionToolPermission permissions;
  final SessionToolAccess Function(String action, SessionToolInvocation call)
  accessFor;

  SessionRunnerSelection select(
    SessionRunnerSelection selection, {
    required String sessionId,
    String? apiModelId,
    bool webSearch = false,
  }) {
    final snapshot = registry.snapshot(
      model: selection.model,
      apiModelId: apiModelId,
      webSearch: webSearch,
      isActionDenied: (action) => permissions.actionDisabled(sessionId, action),
      authorize: _authorize,
    );
    return SessionRunnerSelection(
      agent: selection.agent,
      model: selection.model,
      system: selection.system,
      steps: selection.steps,
      effort: selection.effort,
      outputTokens: selection.outputTokens,
      compaction: selection.compaction,
      tools: snapshot.definitions,
      executeTool: snapshot.execute,
    );
  }

  Future<SessionToolAuthorization> _authorize(
    String action,
    SessionToolInvocation call,
  ) async {
    final access = accessFor(action, call);
    final request = SessionToolPermissionRequest(
      sessionId: call.sessionId,
      messageId: call.assistantMessageId,
      callId: call.call.id,
      action: action,
      resources: access.resources,
      scope: access.scope,
      targets: access.targets,
      save: access.save,
    );
    final cancellation = call.cancellation;
    try {
      final grant = await permissions.authorize(
        request,
        whenCancelled: () => cancellation.stopSignal,
        check: cancellation.check,
      );
      return (
        rejection: null,
        beforeDispatch: () {
          try {
            grant.checkBeforeDispatch();
            return null;
          } on SessionToolPermissionFailure catch (failure) {
            return permissionFailure(failure);
          }
        },
      );
    } on SessionToolPermissionFailure catch (failure) {
      return (rejection: permissionFailure(failure), beforeDispatch: null);
    }
  }

  static SessionLocalToolResult permissionFailure(
    SessionToolPermissionFailure failure,
  ) => switch (failure.kind) {
    SessionPermissionFailureKind.declined => throw const SessionToolDeclined(),
    SessionPermissionFailureKind.cancelled =>
      throw const SessionToolPermissionCancelled(),
    SessionPermissionFailureKind.closed => throw SessionToolPermissionClosed(
      failure.message,
    ),
    SessionPermissionFailureKind.reloaded => throw SessionToolWorkspaceReloaded(
      failure.message,
    ),
    SessionPermissionFailureKind.blocked ||
    SessionPermissionFailureKind.corrected => SessionLocalToolResult(
      error: {'type': 'permission.rejected', 'message': failure.message},
    ),
  };
}
