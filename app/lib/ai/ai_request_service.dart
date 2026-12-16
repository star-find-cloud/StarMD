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
  final Future<void> Function(ChatRequest, ChatPathChange)? onPathChange;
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
    return (await _runtime(chat.workspace)).recall(chat.historyId, message);
  }

  Future<void> close() async {
    _closed = true;
    await _active?.close();
  }
}
