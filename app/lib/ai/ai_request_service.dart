import 'dart:io';
import 'dart:math';

import '../core/errors/app_error.dart';
import '../editor/live_document_controller.dart';
import '../files/document_backups.dart';
import '../files/document_store.dart';
import '../models/model_config.dart';
import '../models/model_registry.dart';
import '../wiki/wiki_workspace.dart';
import 'ai_scope.dart';
import 'audit_checkpoint_store.dart';
import 'chat_document_check.dart';
import 'chat_runtime.dart';
import 'chat_session.dart';
import 'context_budget.dart';
import 'file_tools/opencode_turn_file_backup.dart';
import 'git_tools/opencode_git_tools.dart';
import 'model_http_transport.dart';

/// StarMD's chat entry point. Ordinary requests use the OpenCode runner;
/// explicit cross-reference/semantic checks retain their business workflow.
class AiRequestService
    implements
        DurableChatResponder,
        ChatAuthorization,
        ChatHistoryAuthorization {
  AiRequestService({
    required this.models,
    required this.currentStore,
    required this.document,
    required this.backups,
    required this.editorFor,
    required this.canAccess,
    required this.hasUnsavedDocuments,
    required this.checkout,
    required this.onChanges,
    required this.reportFailure,
    this.onPathChange,
    this.wikiWorkspace,
    this.auditCheckpoints,
    this.auditBudget,
    ModelHttpTransport? transport,
  }) : transport = transport ?? ModelHttpTransport();

  final ModelRegistry models;
  final DocumentBackups backups;
  final DocumentStore Function() currentStore;
  final Future<LiveDocumentController> Function(String) document;
  final LiveDocumentController? Function(String) editorFor;
  final bool Function(String) canAccess;
  final bool Function() hasUnsavedDocuments;
  final OpenCodeCheckout checkout;
  final Future<void> Function(Set<String>) onChanges;
  final Future<void> Function(ChatRequest, ChatPathChange, bool restoring)?
  onPathChange;
  final void Function(Object, StackTrace) reportFailure;
  final WikiWorkspace Function(DocumentStore)? wikiWorkspace;
  final AuditCheckpointStore? auditCheckpoints;
  final ContextBudget? auditBudget;
  final ModelHttpTransport transport;
  ChatRuntime? _active;
  bool _closed = false;

  @override
  int epochFor(ModelConfig model) => models.authorizationEpoch(model.id);

  @override
  String? historyIdentityFor(ModelConfig model) =>
      models.historyIdentityFor(model);

  Future<ChatRuntime> _runtime(String workspace) async {
    final store = currentStore();
    if (_closed || store.root.absolute.path != workspace) {
      throw const AppError(AppErrorCode.aiContextChanged);
    }
    final existing = _active;
    if (existing != null && identical(existing.store, store)) return existing;
    final runtime = ChatRuntime(
      store: store,
      models: models,
      backups: backups,
      document: editorFor,
      openDocument: document,
      canAccess: canAccess,
      isCurrent: () => !_closed && identical(store, currentStore()),
      hasUnsavedDocuments: hasUnsavedDocuments,
      checkout: checkout,
      onChanges: (paths) async {
        if (identical(store, currentStore())) await onChanges(paths);
      },
      onPathChange: onPathChange,
      reportFailure: reportFailure,
      wiki: wikiWorkspace?.call(store),
      http: transport,
    );
    _active = runtime;
    if (existing != null) await existing.close();
    return runtime;
  }

  String _sessionId(ChatRequest request) =>
      request.chatId ??
      List.generate(
        16,
        (_) => Random.secure().nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();

  @override
  Future<ChatReply> respond(
    ChatRequest request,
    ChatCancellation cancel,
    void Function(String) onDelta,
  ) async {
    cancel.check();
    final store = currentStore();
    if (_closed || request.workspace != store.root.absolute.path) {
      throw const AppError(AppErrorCode.aiContextChanged);
    }
    if (request.paths.any(
          (path) =>
              !canAccess(path) || !ChatSession.inside(path, request.folder),
        ) ||
        request.selections.keys.any((path) => !request.paths.contains(path))) {
      throw const AppError(AppErrorCode.chatReferenceInvalid);
    }
    final model = request.modelOrNull;
    final epoch = model == null ? null : models.authorizationEpoch(model.id);
    void check() {
      cancel.check();
      if (_closed || !identical(store, currentStore())) {
        throw const AppError(AppErrorCode.aiContextChanged);
      }
      if (model == null) return;
      if (models.resolve(model) == null ||
          (request.authorizationEpoch != null &&
              request.authorizationEpoch != epoch) ||
          models.authorizationEpoch(model.id) != epoch) {
        throw const AppError(AppErrorCode.credentialScopeChanged);
      }
      if (request.audit?.local != true && !models.isAuthorized(model)) {
        throw const AppError(AppErrorCode.credentialMissing);
      }
      if (request.effort != null &&
          !models.supportsEffort(model, request.effort)) {
        throw const AppError(AppErrorCode.modelRequestWithEffortRejected);
      }
    }

    check();
    if (request.audit case final audit?) {
      if (!audit.canContinue ||
          request.paths.length != 1 ||
          request.wikiScope != null) {
        throw const AppError(AppErrorCode.chatReferenceInvalid);
      }
      final path = request.paths.single;
      final source = await AiDocumentSnapshot.capture(
        store,
        await document(path),
        request.selections[path],
      );
      await audit.validateBaseline((snapshot) async {
        await snapshot.validate(store, await document(snapshot.path));
      });
      return runDocumentCheck(
        request: request,
        source: source,
        store: store,
        models: models,
        transport: transport,
        cancel: cancel,
        auditCheckpoints: auditCheckpoints,
        auditBudget: auditBudget,
        validateScope: () async {
          check();
          await source.validate(store, await document(path));
          check();
        },
      );
    }

    final runtime = await _runtime(request.workspace);
    check();
    return runtime.respond(_sessionId(request), request, cancel, onDelta);
  }

  Future<void> recover(Iterable<ChatSession> chats) async {
    final pending = chats
        .where(
          (chat) =>
              chat.turns.lastOrNull?.state == ChatTurnState.interrupted &&
              chat.turns.lastOrNull?.messageId != null,
        )
        .toList();
    if (_closed || pending.isEmpty) return;
    return (await _runtime(currentStore().root.absolute.path)).recover(pending);
  }

  Future<OpencodeTurnFileReport> recall(ChatSession chat, ChatTurn turn) async {
    final message = turn.messageId;
    if (message == null) throw const AppError(AppErrorCode.aiContextChanged);
    final runtime = await _runtime(chat.workspace);
    return runtime.recall(
      chat.historyId,
      message,
      beforeRefresh: (report) async {
        final callback = onPathChange;
        if (_closed ||
            callback == null ||
            !identical(runtime.store, currentStore())) {
          return;
        }
        for (final change in await _restoredMoves(
          runtime.store,
          turn,
          report,
        )) {
          if (_closed || !identical(runtime.store, currentStore())) return;
          await callback(turn.request, change, true);
        }
      },
    );
  }

  // This mediates presentation only; the private file journal is the
  // authority for what was restored. Incomplete move pairs never rebind.
  Future<List<ChatPathChange>> _restoredMoves(
    DocumentStore store,
    ChatTurn turn,
    OpencodeTurnFileReport report,
  ) async {
    final moves = turn.pathMoves;
    if (moves.isEmpty) return const [];
    String map(String path, String from, String to, bool directory) =>
        path == from || directory && path.startsWith('$from/')
        ? '$to${path.substring(from.length)}'
        : path;
    String normalized(String path) =>
        Platform.isWindows ? path.toLowerCase() : path;
    final confirmed = {
      ...report.restored,
      ...report.unchanged,
    }.map(normalized).toSet();
    final failures = report.failures.keys.map(normalized).toList();
    final result = <ChatPathChange>{};
    for (var i = 0; i < moves.length; i++) {
      final move = moves[i];
      var before = move.source, after = move.destination!;
      for (var j = i - 1; j >= 0; j--) {
        final earlier = moves[j];
        before = map(
          before,
          earlier.destination!,
          earlier.source,
          earlier.directory,
        );
      }
      for (var j = i + 1; j < moves.length; j++) {
        final later = moves[j];
        after = map(after, later.source, later.destination!, later.directory);
      }
      if (before == after) continue;
      final source = normalized(after), target = normalized(before);
      if (!confirmed.contains(source) ||
          !confirmed.contains(target) ||
          failures.any(
            (path) =>
                path == source ||
                path == target ||
                move.directory &&
                    (path.startsWith('$source/') ||
                        path.startsWith('$target/')),
          )) {
        continue;
      }
      final original = await store.inspectWorkspacePath(before);
      if (original !=
          (move.directory
              ? FileSystemEntityType.directory
              : FileSystemEntityType.file)) {
        continue;
      }
      if (source != target &&
          await store.inspectWorkspacePath(after) !=
              FileSystemEntityType.notFound) {
        continue;
      }
      result.add((
        source: after,
        destination: before,
        directory: move.directory,
      ));
    }
    return result.toList()
      ..sort((a, b) => b.source.length.compareTo(a.source.length));
  }

  Future<void> close() async {
    _closed = true;
    await _active?.close();
  }
}
