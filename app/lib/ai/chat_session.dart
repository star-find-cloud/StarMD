import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/widgets.dart';
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import '../files/document_store.dart';
import '../models/model_config.dart';
import 'ai_scope.dart';
import 'conversation_note.dart';
import 'document_audit.dart';
import 'heading_choices.dart';
import 'token_usage.dart';
import 'wiki_tools.dart';

part 'chat_history_codec.dart';

enum ChatTurnState { pending, complete, failed, cancelled, interrupted }

enum ParentAccessDecision { granted, denied }

enum ChatFileOperation { pending, unchanged, changed }

enum AgentProgress { reading, usingTool, continuing }

enum ChatRole { user, assistant }

/// A verified filesystem effect. A null destination denotes deletion.
typedef ChatPathChange = ({String source, String? destination, bool directory});

class ChatMessage {
  const ChatMessage(
    this.role,
    this.text, {
    this.versions = const {},
    this.nativeTurnId,
  });

  /// Associates display text with its own native transcript, if available.
  final String? nativeTurnId;

  /// Local source fingerprints only. Never included in wire payloads.
  final Map<String, String> versions;
  final ChatRole role;
  final String text;
}

/// Cooperative cancellation also prevents late UI updates from old attempts.
class ChatCancellation {
  ChatCancellation({
    this.onCompressed,
    this.onProgress,
    this.onAdmission,
    this.onApplied,
    this.onUsage,
    this.onTool,
    this.onFileOperation,
  });

  final void Function(Map? usage) Function(int bytes)? onUsage;
  final void Function(bool read, bool repeated)? onTool;
  final ValueChanged<ChatFileOperation>? onFileOperation;

  /// The returned sink belongs to this dispatch, even if another one starts.
  void Function(Map? usage) beginUsage(int bytes) =>
      onUsage?.call(bytes) ?? (_) {};

  void recordTool({required bool read, required bool repeated}) =>
      onTool?.call(read, repeated);

  /// Associate the displayed turn before any model or tool can run.
  final ValueChanged<String>? onAdmission;
  final ValueChanged<String>? onApplied;
  final ValueChanged<AgentProgress>? onProgress;
  final VoidCallback? onCompressed;

  final _cancelled = Completer<void>();
  bool get cancelled => _cancelled.isCompleted;
  Future<void> get whenCancelled => _cancelled.future;
  AppErrorCode _reason = AppErrorCode.operationCancelled;
  void cancel([AppErrorCode reason = AppErrorCode.operationCancelled]) {
    if (cancelled) return;
    _reason = reason;
    _cancelled.complete();
  }

  void check() {
    if (cancelled) throw AppError(_reason);
  }
}

// The counter outlives a recalled successor. An older failed attempt must
// never become actionable again simply because its successor disappeared.
class _Submission {
  int attempts = 0;
  bool revoked = false;
  // The sent request stays immutable. Follow only known moves within its
  // original folder when rechecking membership, never when dispatching a tool.
  final movedPaths = <String, String>{};
  // Original paths deleted by this submission, never by an external change.
  final deletedPaths = <String>{};
  bool retired(String path) =>
      movedPaths.containsKey(path) || deletedPaths.contains(path);
  String? movedFolderDigest;
  String current(String original) => movedPaths[original] ?? original;
}

class ChatRequest {
  ChatRequest({
    this.chatId,
    required this.workspace,
    required ModelConfig? model,
    required this.prompt,
    required List<String> paths,
    this.folder,
    List<String> folderPaths = const [],
    List<ChatMessage> history = const [],
    Map<String, AiSelection> selections = const {},
    this.wikiScope,
    this.audit,
    this.authorizationEpoch,
    this.historyIdentity,
    this.scopeRevision = 0,
    this.headingChoices,
    this.choiceExpired = false,
    this.effort,
  }) : modelOrNull = model,
       paths = List.unmodifiable(paths),
       _folderPaths = List.unmodifiable(folderPaths),
       selections = Map.unmodifiable(selections),
       history = List.unmodifiable(history);
  final String workspace, prompt;
  final String? chatId;

  /// Only an explicitly local, read-only check may omit the remote model.
  final ModelConfig? modelOrNull;
  ModelConfig get model =>
      modelOrNull ?? (throw const AppError(AppErrorCode.credentialMissing));

  /// Only explicitly attached paths, never an implicit workspace scan.
  final List<String> paths;

  /// Null means attachments only. An empty string selects the workspace root.
  final String? folder;
  final List<String>? _folderPaths;
  List<String> get folderPaths => _folderPaths ?? const [];
  final List<ChatMessage> history;
  final Map<String, AiSelection> selections;
  final String? wikiScope;
  final DocumentAudit? audit;
  final int? authorizationEpoch;
  final String? historyIdentity;
  final int scopeRevision;
  late final String _folderFingerprint = _historyDigest(
    jsonEncode(folderPaths),
  );
  final HeadingChoices? headingChoices;
  final bool? choiceExpired;
  final String? effort;

  _Submission _submission = _Submission();

  /// In-memory identity shared by retries. Never serialized to a provider.
  Object get submissionId => _submission;

  /// The originating chat can revoke this grant after the visible turn ends.
  bool get accessRevoked => _submission.revoked;

  ChatRequest withEffort(String? value, {bool retainHistory = true}) =>
      _copy(value, retainHistory ? history : const []);

  ChatRequest _forRetry(String? value) => _copy(value, history);

  ChatRequest _copy(String? value, List<ChatMessage> messages) => ChatRequest(
    chatId: chatId,
    workspace: workspace,
    model: modelOrNull,
    prompt: prompt,
    paths: paths,
    folder: folder,
    folderPaths: folderPaths,
    history: messages,
    selections: selections,
    wikiScope: wikiScope,
    audit: audit,
    authorizationEpoch: authorizationEpoch,
    historyIdentity: historyIdentity,
    scopeRevision: scopeRevision,
    headingChoices: headingChoices,
    choiceExpired: choiceExpired,
    effort: value,
  ).._submission = _submission;
}

class ChatReply {
  const ChatReply(this.text, {this.parentAccessReason});

  /// Only a native request carries this reason. History restores text alone.
  final String? parentAccessReason;
  HeadingChoices? get headingChoices => null;
  bool get reselectHeading => false;
  String? get headingOnlyPath => null;
  Map<String, String> get versions => const {};
  final String text;
  WikiProposal? get wikiProposal => null;
}

abstract interface class ChatAuthorization {
  int epochFor(ModelConfig model);
}

abstract interface class ChatHistoryAuthorization {
  /// Stable, non-secret identity for the currently authorized model account.
  String? historyIdentityFor(ModelConfig model);
}

abstract interface class DurableChatResponder implements ChatResponder {}

abstract interface class ChatResponder {
  Future<ChatReply> respond(
    ChatRequest request,
    ChatCancellation cancel,
    void Function(String) onDelta,
  );
}

/// No production canned replies. W10 installs a real scoped request adapter.
class UnconfiguredChatResponder implements ChatResponder {
  const UnconfiguredChatResponder();
  @override
  Future<ChatReply> respond(
    ChatRequest request,
    ChatCancellation cancel,
    void Function(String) onDelta,
  ) async {
    throw const AppError(AppErrorCode.modelTransportUnavailable);
  }
}

class ChatTurn {
  ChatTurn(this._request)
    : attempt = ++_request._submission.attempts,
      startedAt = DateTime.now();

  ChatTurn._restore(this._request, this.attempt, this.startedAt, this._stored);
  _StoredTurn? _stored;
  bool get restored => _stored != null;
  String? get displayModelName =>
      _stored?.modelLabel ?? request.modelOrNull?.name;
  String? get displayModelApiId =>
      _stored?.modelApiId ?? request.modelOrNull?.model;

  /// Groups usage without exposing the account, credential or endpoint.
  String? get usageModelKey =>
      _stored?.modelDigest ??
      (request.modelOrNull == null ? null : _modelDigest(request.model));
  List<HistoryProposal> get historyProposals => _stored?.proposals ?? const [];

  String? _messageId;
  String? get messageId => _messageId;
  final _paths = <String>{};
  List<String> get appliedPaths => List.unmodifiable(_paths);

  String? get _folderDigest =>
      request._submission.movedFolderDigest ??
      _stored?.folderDigest ??
      (request.folder == null ? null : request._folderFingerprint);

  /// One-based attempt within this user submission.
  final int attempt;
  final DateTime? startedAt;
  final _moves = <ChatPathChange>[];

  /// Physical moves owned by this exact attempt, in the order they landed.
  List<ChatPathChange> get pathMoves => List.unmodifiable(_moves);

  List<TokenUsage>? _usage;
  List<TokenUsage> get usage =>
      _usage == null ? const [] : List.unmodifiable(_usage!);

  void Function(Map?) _beginUsage(int bytes) {
    final items = _usage ??= [];
    final index = items.length;
    items.add(TokenUsage(at: DateTime.now(), bytes: bytes));
    return (usage) {
      if (usage != null) items[index] = items[index].reported(usage);
    };
  }

  void _recordTool(bool read, bool repeated) {
    final items = _usage;
    if (items == null || items.isEmpty) return;
    items.last = items.last.withTool(read: read, repeated: repeated);
  }

  ChatRequest _request;
  ChatRequest get request => _request;
  bool compressed = false;
  AgentProgress? _progress;
  AgentProgress? get progress => _progress;
  ChatTurnState _state = ChatTurnState.pending;
  String _response = '';
  AppErrorCode? _error;
  ModelStreamFormatError? _streamFormat;
  ModelStreamFormatError? get streamFormat => _streamFormat;
  ChatFileOperation? _fileOperation;
  bool get filesChanged => _fileOperation == ChatFileOperation.changed;
  bool get interruptedAfterFileChange =>
      filesChanged &&
      (state == ChatTurnState.failed ||
          state == ChatTurnState.cancelled ||
          state == ChatTurnState.interrupted);
  bool get retryable =>
      !restored &&
      (_fileOperation == null ||
          _fileOperation == ChatFileOperation.unchanged) &&
      (state == ChatTurnState.cancelled || state == ChatTurnState.failed);
  ChatReply? _reply;
  ChatTurnState get state => _state;
  String get response => _response;
  AppErrorCode? get error => _error;
  ChatReply? get reply => _reply;
  ParentAccessDecision? _parentAccessDecision;
  ParentAccessDecision? get parentAccessDecision => _parentAccessDecision;
}

/// One conversation in a workspace. Its draft survives page disposal;
/// switching models changes future requests, never historical messages.
class ChatSession extends ChangeNotifier {
  ChatSession(this.workspace, {this.onFailure, this.restoreTurn}) {
    draft.addListener(_notify);
  }
  final String workspace;
  String? _historyId, _restoredModelId, _restoredModelApiId;
  int _scopeRevision = 0;
  String get historyId => _historyId ??= _newHistoryId();
  String? get restoredModelId => _restoredModelId;
  String? get restoredModelApiId => _restoredModelApiId;
  Map<String, Object?> toHistoryJson() => _encodeSession(this);
  static ChatSession fromHistoryJson(
    Map<String, dynamic> data, {
    ChatSession Function(String workspace)? create,
  }) => _decodeSession(data, create);
  void proposalStateChanged() => _notify();
  final void Function(Object, StackTrace)? onFailure;
  bool? _archived;
  String? _trashId;
  String? get trashId => _trashId;
  bool get archived => _archived == true && _trashId == null;
  bool get available => !archived && _trashId == null;

  bool belongsToDirectory(String directory) {
    final scope = p.normalize(p.join(workspace, folder ?? ''));
    return p.equals(directory, scope) || p.isWithin(directory, scope);
  }

  void hideWithDirectory({String? trashId}) {
    if (trashId == null) {
      _archived = true;
    } else {
      _trashId = trashId;
    }
    cancel();
  }

  void restoreWithDirectory(String id) {
    if (_trashId != id) return;
    _trashId = null;
    _notify();
  }

  ModelConfig? _pickedModel;
  ModelConfig? get pickedModel => _pickedModel;
  final _efforts = <String, String?>{};
  String? effortFor(ModelConfig model, String? remembered) =>
      _efforts.containsKey(model.fingerprint)
      ? _efforts[model.fingerprint]
      : remembered;
  void chooseModel(ModelConfig model, String? effort) {
    if (_pickedModel?.fingerprint != model.fingerprint) {
      _revokeWhere(
        (turn) =>
            _pickedModel != null ||
            turn._stored?.modelDigest != _modelDigest(model),
      );
    }
    _pickedModel = model;
    _restoredModelId = null;
    _restoredModelApiId = null;
    _efforts[model.fingerprint] = effort;
    _checkPending();
  }

  final draft = TextEditingController();
  List<String> _index = [];
  static final _membership = Expando<Set<String>>();
  Set<String> get _indexedPaths => _membership[_index] ??= _index.toSet();
  Set<String> _unverifiedDirectories = const {};
  String? _folder;
  String? get folder => _folder;
  static bool inside(String path, String? folder) =>
      folder == null || folder.isEmpty || path.startsWith('$folder/');

  /// The empty string denotes the workspace root. It has no parent grant.
  String? get parentFolder {
    final current = folder;
    if (current == null || current.isEmpty) return null;
    final slash = current.lastIndexOf('/');
    return slash < 0 ? '' : current.substring(0, slash);
  }

  /// Consent applies only to the live turn in its original conversation.
  bool canAnswerParentAccess(
    ChatTurn turn,
    ModelConfig model,
    ChatResponder responder,
  ) =>
      turn.reply?.parentAccessReason != null &&
      turn.parentAccessDecision == null &&
      parentFolder != null &&
      canAnswerChoice(turn, model, responder);

  /// Resolves one request without sending a message or changing the draft.
  void answerParentAccess(
    ChatTurn turn,
    ModelConfig model,
    ChatResponder responder, {
    required bool grant,
  }) {
    if (!canAnswerParentAccess(turn, model, responder)) return;
    if (grant) {
      turn._parentAccessDecision = ParentAccessDecision.granted;
      expandToParent();
    } else {
      turn._parentAccessDecision = ParentAccessDecision.denied;
      _notify();
    }
  }

  /// Only the app's explicit confirmation may widen this conversation.
  /// Past requests retain their original folder and frozen list of paths.
  void expandToParent() {
    final parent = parentFolder;
    if (_disposed || !available || sending || parent == null) return;
    _folder = parent;
    _scopeChanged();
  }

  void chooseFolder(String? value) {
    if (sending || value == _folder) return;
    _revokeWhere((_) => true);
    _folder = value;
    _references.removeWhere((p) => !inside(p, value));
    _selections.removeWhere((p, _) => !inside(p, value));
    _scopeChanged();
  }

  final _references = <String>[];
  final _selections = <String, AiSelection>{};
  final _expiredSelections = <String>{};
  String? _wikiScope;
  String? get wikiScope => _wikiScope;
  void authorizeWiki(String? scope) {
    _wikiScope = scope;
    _scopeChanged();
  }

  final Future<bool> Function(ChatSession, ChatTurn)? restoreTurn;
  bool _restoring = false;
  bool _settling = false;
  AiSelection? selectionFor(String path) => _selections[path];

  /// Attachments one request may carry. It only stops runaway mentions; the
  /// context budget decides how much of them reaches the model.
  static const maxAttachments = 64;

  void attachSelection(String path, AiSelection selection) {
    if (!_indexedPaths.contains(path) ||
        !inside(path, folder) ||
        !_references.contains(path) && _references.length >= maxAttachments) {
      throw const AppError(AppErrorCode.chatReferenceInvalid);
    }
    if (!_references.contains(path)) _references.add(path);
    _expiredSelections.remove(path);
    _selections[path] = selection;
    _scopeChanged();
  }

  /// Tracks live edits on [path] so provably disjoint edits outside the
  /// selected span update its offsets, while any overlapping or ambiguous edit
  /// immediately and permanently expires the selection authorization.
  void syncDocumentSelection(String path, String text, int revision) {
    final current = _selections[path];
    if (current == null) return;
    final next = current.transformForEdit(text, revision);
    if (next == null) {
      _selections.remove(path);
      if (_references.contains(path)) _expiredSelections.add(path);
      _scopeChanged();
      return;
    }
    if (!next.same(current)) {
      _selections[path] = next;
      _scopeChanged();
    }
  }

  /// Expires an attached selection on [path] (e.g. after external reload).
  void expireSelection(String path) {
    if (_selections.remove(path) == null) return;
    if (_references.contains(path)) _expiredSelections.add(path);
    _scopeChanged();
  }

  final _turns = <ChatTurn>[];
  ChatCancellation? _active;
  ChatTurn? _pending;
  bool _disposed = false;
  List<String> get index =>
      List.unmodifiable(_index.where((p) => inside(p, folder)));
  List<String> get references => List.unmodifiable(_references);
  List<ChatTurn> get turns => List.unmodifiable(_turns);
  List<String> get invalidReferences => _references
      .where(
        (p) =>
            _expiredSelections.contains(p) ||
            !_indexedPaths.contains(p) ||
            !inside(p, folder),
      )
      .toList();
  bool get sending => _active != null || _restoring || _settling;
  bool get canCancelRequest => _active?.cancelled == false;
  bool ownsRequest(ChatRequest request) =>
      sending && identical(_pending?.request, request);

  Future<void> cancellationOf(ChatRequest request) =>
      ownsRequest(request) ? _active!.whenCancelled : Future.value();

  void retireDeletedDirectory(ChatRequest request, String path) =>
      retireDeletedPaths(request, (file) => file.startsWith('$path/'));

  void retireDeletedPaths(ChatRequest request, bool Function(String) affected) {
    if (request.chatId != historyId ||
        !_turns.any(
          (turn) => identical(turn.request.submissionId, request.submissionId),
        )) {
      return;
    }
    request._submission.deletedPaths.addAll(
      {
        ...request.paths,
        ...request.folderPaths,
      }.where((p) => affected(request._submission.current(p))),
    );
  }

  /// Synchronize callbacks for acknowledged writes before index refresh can
  /// mistake the originating request's own change for an external revocation.
  void applyAgentPathChange(
    ChatRequest request,
    ChatPathChange change, {
    bool restoring = false,
  }) {
    if (_disposed) return;
    final owner = request.chatId == historyId ? request : null;
    if (change.destination case final target?) {
      if (owner != null && !restoring) {
        _turns
            .where(
              (turn) =>
                  identical(turn.request.submissionId, owner.submissionId),
            )
            .lastOrNull
            ?._moves
            .add(change);
      }
      if (folder == null ||
          inside(target, folder) ||
          (change.directory && inside(folder!, change.source))) {
        _remap(
          change.source,
          target,
          owner: owner,
          directory: change.directory,
        );
        return;
      }
    }
    bool affected(String path) =>
        path == change.source ||
        (change.directory && path.startsWith('${change.source}/'));
    if (owner != null) retireDeletedPaths(owner, affected);
    _references.removeWhere(affected);
    _expiredSelections.removeWhere(affected);
    _selections.removeWhere((path, _) => affected(path));
    _index = _index.where((path) => !affected(path)).toList();
    _scopeChanged();
  }

  DateTime? get lastMessageAt => _turns.lastOrNull?.startedAt;
  bool get hasHistory => _turns.isNotEmpty;
  bool get isEmpty =>
      _turns.isEmpty &&
      draft.text.isEmpty &&
      _references.isEmpty &&
      _pickedModel == null &&
      _restoredModelId == null &&
      _wikiScope == null;
  String get title => _turns.firstOrNull?.request.prompt ?? draft.text.trim();
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  void _checkPending() {
    final request = _pending?.request;
    if (_active != null &&
        request != null &&
        (!_allowsContext(request, retired: request._submission.deletedPaths) ||
            _pickedModel?.fingerprint != request.modelOrNull?.fingerprint)) {
      cancel();
      return;
    }
    _notify();
  }

  void _revokeWhere(bool Function(ChatTurn) needsRevocation) {
    var changed = false;
    for (final turn in _turns) {
      if (turn.request._submission.revoked || !needsRevocation(turn)) continue;
      turn.request._submission.revoked = true;
      turn.request.audit?.invalid = true;
      changed = true;
    }
    if (changed) _scopeRevision++;
  }

  void _scopeChanged() {
    _revokeWhere(
      (turn) => !_allowsContext(
        turn.request,
        preserveUnverified: true,
        retired: turn.request._submission.deletedPaths,
      ),
    );
    _checkPending();
  }

  void updateIndex(List<String> paths) {
    useWorkspaceIndex(paths.toSet().toList()..sort());
  }

  /// Shares the immutable, already sorted snapshot owned by the workspace.
  void useWorkspaceIndex(
    List<String> snapshot, {
    bool partial = false,
    Iterable<String>? unreadableDirectories,
  }) {
    _index = snapshot;
    _unverifiedDirectories = partial
        ? Set.unmodifiable(unreadableDirectories ?? const [''])
        : const {};
    _scopeChanged();
  }

  void attach(String path) {
    if (!_indexedPaths.contains(path) ||
        !inside(path, folder) ||
        !_references.contains(path) && _references.length >= maxAttachments) {
      throw const AppError(AppErrorCode.chatReferenceInvalid);
    }
    final expired = _expiredSelections.remove(path);
    final hadSelection = _selections.remove(path) != null || expired;
    if (!_references.contains(path)) {
      _references.add(path);
      _notify();
    } else if (hadSelection) {
      _scopeChanged();
    }
  }

  void detach(String path) {
    _expiredSelections.remove(path);
    _references.remove(path);
    _selections.remove(path);
    _scopeChanged();
  }

  /// Remove references only after the directory is actually hidden or recycled.
  void detachDirectory(String directory) {
    bool affected(String path) => path.startsWith('$directory/');
    if (!_references.any(affected)) return;
    _references.removeWhere(affected);
    _expiredSelections.removeWhere(affected);
    _selections.removeWhere((path, _) => affected(path));
    _scopeChanged();
  }

  void rename(String oldPath, String next) {
    if (_expiredSelections.remove(oldPath)) _expiredSelections.add(next);
    _index = [for (final p in _index) p == oldPath ? next : p];
    final index = _references.indexOf(oldPath);
    if (index != -1) {
      _references[index] = next;
    }
    final selected = _selections.remove(oldPath);
    if (selected != null) _selections[next] = selected;
    // Historical requests keep the exact path that was sent at that time.
    _scopeChanged();
  }

  void renameDirectory(String source, String target, {ChatRequest? owner}) =>
      _remap(source, target, owner: owner, directory: true);

  void renameFile(String source, String target, {required ChatRequest owner}) =>
      _remap(source, target, owner: owner, directory: false);

  void _remap(
    String source,
    String target, {
    ChatRequest? owner,
    required bool directory,
  }) {
    String moved(String path) =>
        path == source || directory && path.startsWith('$source/')
        ? '$target${path.substring(source.length)}'
        : path;
    final scope = folder;
    final remapped = <_Submission>[];
    if (scope != null && inside(source, scope) && inside(target, scope)) {
      final updated = <_Submission>{};
      for (final turn in _turns) {
        final request = turn.request;
        final grant = request._submission;
        if (grant.revoked &&
                !identical(request.submissionId, owner?.submissionId) ||
            request.folder != scope ||
            request.audit != null ||
            !updated.add(grant)) {
          continue;
        }
        // Restored turns keep only a digest and explicit paths. Update that
        // digest only when the complete pre-move manifest still matches.
        if (turn.restored && turn._folderDigest == _currentFolderDigest) {
          remapped.add(grant);
        }
        final originals = turn.restored
            ? <String>{
                ...request.paths,
                ...turn._stored!.versions.keys,
                for (final receipt in turn._stored!.proposals)
                  if (receipt.path != null) receipt.path!,
              }
            : {...request.paths, ...request.folderPaths};
        var changed = false;
        for (final original in originals) {
          if (grant.deletedPaths.contains(original)) continue;
          final current = grant.current(original);
          final next = moved(current);
          if (current == next) continue;
          grant.movedPaths[original] = next;
          changed = true;
        }
        if (!changed) continue;
        if (!turn.restored) {
          grant.movedFolderDigest = _historyDigest(
            jsonEncode(request.folderPaths.map(grant.current).toList()..sort()),
          );
        }
        if (identical(turn, _pending) &&
            !identical(request.submissionId, owner?.submissionId)) {
          cancel();
        }
      }
    }
    if (directory && scope != null) _folder = moved(scope);
    _index = _index.map(moved).toList()..sort();
    for (final grant in remapped) {
      grant.movedFolderDigest = _currentFolderDigest;
    }
    for (var i = 0; i < _references.length; i++) {
      final path = _references[i];
      final next = moved(path);
      if (next == path) continue;
      _references[i] = next;
      if (_expiredSelections.remove(path)) _expiredSelections.add(next);
      final selection = _selections.remove(path);
      if (selection != null) _selections[next] = selection;
    }
    _scopeChanged();
  }

  static String referenceToken(String path) =>
      '@${RegExp(r'[\s@"\\,;!?，。；！？：:）)】\]]').hasMatch(path) ? jsonEncode(path) : path}';

  /// Only the most recent question can be answered in its original scope.
  bool canAnswerChoice(
    ChatTurn turn,
    ModelConfig model,
    ChatResponder responder,
  ) {
    final request = turn.request;
    if (_disposed ||
        !available ||
        sending ||
        !identical(_turns.lastOrNull, turn) ||
        turn.state != ChatTurnState.complete ||
        request.audit != null ||
        request._submission.revoked ||
        request.paths.length != _references.length ||
        request.wikiScope != _wikiScope ||
        request.folder != folder ||
        (folder != null && turn._folderDigest != _currentFolderDigest) ||
        invalidReferences.isNotEmpty) {
      return false;
    }
    if (turn.restored) {
      return _allowsContext(request) &&
          _canReplayRestored(
            turn,
            model,
            responder is ChatHistoryAuthorization
                ? (responder as ChatHistoryAuthorization).historyIdentityFor(
                    model,
                  )
                : null,
          );
    }
    return model.fingerprint == request.modelOrNull?.fingerprint &&
        _authorized(request, responder);
  }

  Future<void> send(
    ModelConfig? model,
    ChatResponder responder, {
    String? effort,
    DocumentAudit? audit,
    ({ChatTurn turn, String text})? answer,
  }) async {
    if (sending) return;
    if (model == null && audit?.local != true) {
      throw const AppError(AppErrorCode.credentialMissing);
    }
    if (answer != null &&
        (audit != null ||
            model == null ||
            !canAnswerChoice(answer.turn, model, responder))) {
      throw const AppError(AppErrorCode.aiContextChanged);
    }
    final epoch = model != null && responder is ChatAuthorization
        ? (responder as ChatAuthorization).epochFor(model)
        : null;
    final request = prepareRequest(
      model,
      promptOverride: answer?.text,
      effort: effort,
      epoch: epoch,
      historyAuthorization: responder is ChatHistoryAuthorization
          ? responder as ChatHistoryAuthorization
          : null,
      audit: audit,
    );
    if (model != null) chooseModel(model, effort);
    if (answer == null) draft.clear();
    await _run(ChatTurn(request), responder);
  }

  /// Freeze the authorized context without sending or clearing the draft.
  ChatRequest prepareRequest(
    ModelConfig? model, {
    String? promptOverride,
    String? effort,
    int? epoch,
    String? historyIdentity,
    ChatHistoryAuthorization? historyAuthorization,
    DocumentAudit? audit,
  }) {
    final prompt = (promptOverride ?? draft.text).trim();
    if (prompt.isEmpty && audit?.local != true) {
      throw const AppError(AppErrorCode.invalidInput);
    }
    if (invalidReferences.isNotEmpty ||
        MentionQuery.pendingPath(prompt, const [], _references) != null) {
      throw const AppError(AppErrorCode.chatReferenceInvalid);
    }
    if (audit == null && model != null) {
      historyIdentity ??= historyAuthorization?.historyIdentityFor(model);
    }
    final prior = _turns.lastOrNull;
    final options = prior?.reply?.headingChoices;
    final following =
        audit == null && options != null && options.refersTo(prompt);
    final stillAllowed =
        following &&
        prior != null &&
        prior.request.folder == folder &&
        !prior.request._submission.revoked &&
        prior.request.modelOrNull?.fingerprint == model?.fingerprint &&
        prior.request.authorizationEpoch == epoch &&
        _allowsContext(prior.request);
    return ChatRequest(
      headingChoices: stillAllowed ? options : null,
      choiceExpired:
          following && !stillAllowed ||
          audit == null &&
              prior?.reply?.reselectHeading == true &&
              HeadingChoices.ordinal(prompt) != null,
      chatId: historyId,
      workspace: workspace,
      model: model,
      effort: effort,
      prompt: prompt,
      paths: _references,
      folder: folder,
      folderPaths: folder == null ? const [] : index,
      selections: _selections,
      audit: audit,
      wikiScope: audit == null ? _wikiScope : null,
      authorizationEpoch: epoch,
      historyIdentity: historyIdentity,
      scopeRevision: _scopeRevision,
      history: audit == null
          ? _eligibleHistory(model, epoch, historyIdentity)
          : const [],
    );
  }

  // Do not carry content to another model or resurrect detached references.
  List<ChatMessage> _eligibleHistory(
    ModelConfig? model,
    int? epoch,
    String? historyIdentity,
  ) => [
    for (final turn in _turns.where(
      (t) =>
          t.state == ChatTurnState.complete &&
          t.request.audit == null &&
          t.reply?.reselectHeading != true &&
          !t.request._submission.revoked &&
          (t.restored
              ? _canReplayRestored(t, model, historyIdentity)
              : t.request.authorizationEpoch == epoch &&
                    t.request.modelOrNull?.fingerprint == model?.fingerprint) &&
          _allowsContext(t.request),
    )) ...[
      ChatMessage(
        ChatRole.user,
        turn.request.prompt,
        nativeTurnId: turn.messageId,
      ),
      ChatMessage(
        ChatRole.assistant,
        turn.response,
        nativeTurnId: turn.messageId,
        versions: {
          for (final entry
              in (turn._stored?.versions ??
                      turn.reply?.versions ??
                      const <String, String>{})
                  .entries)
            turn.request._submission.current(entry.key): entry.value,
        },
      ),
    ],
  ];

  /// Inaccessible ancestors defer permanent revocation only. Dispatch, review,
  /// history inclusion and pending requests always require positive membership.
  bool _hasPath(String path, bool preserveUnverified) =>
      _indexedPaths.contains(path) ||
      (preserveUnverified &&
          _unverifiedDirectories.any((directory) => inside(path, directory)));

  bool _canReplayRestored(ChatTurn turn, ModelConfig? model, String? identity) {
    final stored = turn._stored!;
    if (!stored.replay ||
        identity == null ||
        _historyDigest(identity) != stored.identity ||
        model == null ||
        stored.modelDigest != _modelDigest(model)) {
      return false;
    }
    // A folder manifest is a frozen grant. Never archive thousands of paths
    // per turn, or silently broaden a document selection on restoration.
    return turn.request.folder == null ||
        (_selections.isEmpty &&
            _expiredSelections.isEmpty &&
            turn._folderDigest == _manifestDigest(turn.request.folder!));
  }

  List<String>? _digestIndex;
  final _manifestDigests = <String, String>{};
  String get _currentFolderDigest => _manifestDigest(folder!);

  String _manifestDigest(String scope) {
    if (!identical(_digestIndex, _index)) {
      _digestIndex = _index;
      _manifestDigests.clear();
    }
    return _manifestDigests.putIfAbsent(
      scope,
      () => _historyDigest(
        jsonEncode(_index.where((path) => inside(path, scope)).toList()),
      ),
    );
  }

  bool _allowsContext(
    ChatRequest request, {
    bool preserveUnverified = false,
    Set<String> retired = const {},
  }) =>
      (request.wikiScope == null || request.wikiScope == _wikiScope) &&
      _allowsFolderRequest(request, preserveUnverified, retired) &&
      request.paths.every((original) {
        final path = request._submission.current(original);
        return retired.contains(original) ||
            _hasPath(path, preserveUnverified) &&
                _references.contains(path) &&
                (request.selections[original]?.same(_selections[path]) ??
                    (_selections[path] == null));
      });

  bool allowsFolderRequest(ChatRequest request) =>
      request.folder == folder && _allowsFolderRequest(request, false);

  bool _allowsFolderRequest(
    ChatRequest request,
    bool preserveUnverified, [
    Set<String> retired = const {},
  ]) {
    final originalFolder = request.folder;
    if (originalFolder != folder &&
        (folder == null ||
            originalFolder == null ||
            !inside(originalFolder, folder))) {
      return false;
    }
    if (request.folderPaths.isEmpty) return true;
    return request.folderPaths.every((original) {
      final path = request._submission.current(original);
      return retired.contains(original) ||
          _hasPath(path, preserveUnverified) &&
              (_selections[path] == null ||
                  _selections[path]!.same(request.selections[original]));
    });
  }

  bool isLatestAttempt(ChatTurn turn) =>
      !_disposed &&
      available &&
      turn.attempt == turn.request._submission.attempts &&
      _turns.contains(turn);

  bool _authorized(
    ChatRequest request,
    ChatResponder responder, {
    bool preserveUnverified = false,
    Set<String> retired = const {},
  }) =>
      !request._submission.revoked &&
      _allowsContext(
        request,
        preserveUnverified: preserveUnverified,
        retired: retired,
      ) &&
      _pickedModel?.fingerprint == request.modelOrNull?.fingerprint &&
      (request.modelOrNull != null && responder is ChatAuthorization
              ? (responder as ChatAuthorization).epochFor(request.model)
              : null) ==
          request.authorizationEpoch;

  /// Recheck before opening a review and again when the user confirms.
  bool allowsReview(ChatTurn turn, ChatResponder responder) {
    if (turn.state != ChatTurnState.complete || !isLatestAttempt(turn)) {
      return false;
    }
    if (turn.restored) return false;
    return _authorized(
      turn.request,
      responder,
      retired: turn.request._submission.deletedPaths,
    );
  }

  bool auditValid(ChatTurn turn, ChatResponder responder) =>
      isLatestAttempt(turn) &&
      _authorized(turn.request, responder) &&
      turn.request.audit?.invalid == false;

  Future<void> continueAudit(
    ChatTurn turn,
    ChatResponder responder, {
    bool? autoContinue,
  }) async {
    final audit = turn.request.audit;
    if (sending || audit == null || audit.complete) return;
    if (!auditValid(turn, responder)) {
      if (!_authorized(turn.request, responder, preserveUnverified: true)) {
        audit.invalid = true;
      }
      _notify();
      return;
    }
    if (!audit.canContinue) return;
    if (!audit.local && autoContinue != null) {
      audit.autoContinue = autoContinue;
    }
    turn._state = ChatTurnState.pending;
    turn._error = null;
    turn._reply = null;
    await _run(turn, responder, resume: true);
  }

  bool _retryCandidate(ChatTurn turn) =>
      turn.request.audit == null &&
      turn.request._submission.movedPaths.isEmpty &&
      turn.request._submission.deletedPaths.isEmpty &&
      !sending &&
      turn.retryable &&
      isLatestAttempt(turn);

  bool canRetry(ChatTurn turn, ChatResponder responder) =>
      _retryCandidate(turn) &&
      turn.request.folder == folder &&
      _authorized(turn.request, responder);

  Future<void> retry(ChatTurn turn, ChatResponder responder) async {
    if (!_retryCandidate(turn)) return;
    if (turn.request.folder != folder ||
        !_authorized(turn.request, responder)) {
      throw const AppError(AppErrorCode.chatReferenceInvalid);
    }
    final request = turn.request;
    final effort = effortFor(request.model, request.effort);
    await _run(ChatTurn(request._forRetry(effort)), responder);
  }

  Future<void> _run(
    ChatTurn turn,
    ChatResponder responder, {
    bool resume = false,
  }) async {
    late final ChatCancellation token;
    token = ChatCancellation(
      onUsage: turn._beginUsage,
      onTool: turn._recordTool,
      onFileOperation: (value) {
        // A later cancellation or declined action cannot undo an earlier write.
        if (turn.filesChanged) return;
        turn._fileOperation = value;
        if (token.cancelled && !_disposed && _turns.contains(turn)) _notify();
      },
      onAdmission: (id) {
        turn._messageId = id;
        _notify();
      },
      onApplied: (path) {
        turn._paths.add(path);
        turn._fileOperation = ChatFileOperation.changed;
        _notify();
      },
      onProgress: (value) {
        if (!_disposed && !token.cancelled && identical(_pending, turn)) {
          turn._progress = value;
          _notify();
        }
      },
      onCompressed: () {
        if (!_disposed &&
            !token.cancelled &&
            identical(_pending, turn) &&
            !turn.compressed) {
          turn.compressed = true;
          _notify();
        }
      },
    );
    _settling = responder is DurableChatResponder && turn.request.audit == null;
    _active = token;
    _pending = turn;
    if (!resume) _turns.add(turn);
    _notify();
    try {
      token.check();
      final reply = await Future.any<ChatReply>([
        responder
            .respond(turn.request, token, (text) {
              if (!_disposed && identical(_active, token) && !token.cancelled) {
                turn._progress = null;
                turn._response += text;
                _notify();
              }
            })
            .whenComplete(() {
              if (turn.request.audit != null && token.cancelled && !_disposed) {
                _notify();
              }
            }),
        if (!_settling)
          token.whenCancelled.then((_) => throw AppError(token._reason)),
      ]);
      token.check();
      if (_disposed || !identical(_active, token)) return;
      if (turn.request.history.isNotEmpty) {
        turn._request = turn.request.withEffort(
          turn.request.effort,
          retainHistory: false,
        );
      }
      turn._reply = reply;
      turn._response = reply.text;
      turn._state = ChatTurnState.complete;
    } catch (e, stack) {
      if (_disposed || !identical(_active, token)) return;
      final code = token.cancelled
          ? token._reason
          : e is AppError
          ? e.code
          : AppErrorCode.modelRequestFailed;
      if (turn.request.audit case final audit?) {
        if (const {
          AppErrorCode.aiContextChanged,
          AppErrorCode.credentialScopeChanged,
          AppErrorCode.chatReferenceInvalid,
          AppErrorCode.credentialMissing,
          AppErrorCode.aiEditorLimit,
        }.contains(code)) {
          audit.invalid = true;
        }
      }
      if (!token.cancelled) onFailure?.call(e, stack);
      turn._error = code;
      turn._streamFormat = e is ModelStreamFormatError ? e : null;
      turn._state = code == AppErrorCode.operationCancelled
          ? ChatTurnState.cancelled
          : ChatTurnState.failed;
    } finally {
      if (identical(_active, token)) {
        _settling = false;
        _active = null;
        _pending = null;
      }
      _notify();
    }
  }

  ChatRequest? recoveryRequest(
    ChatTurn turn,
    ModelConfig model,
    String? identity,
    int epoch,
  ) {
    final source = turn.request;
    final stored = turn._stored;
    if (turn.state != ChatTurnState.interrupted ||
        source.accessRevoked ||
        turn.messageId == null ||
        stored == null ||
        identity == null ||
        stored.identity != _historyDigest(identity) ||
        stored.modelDigest != _modelDigest(model) ||
        source.folder != folder ||
        invalidReferences.isNotEmpty ||
        _selections.isNotEmpty ||
        source.paths.length != _references.length ||
        !source.paths.every(_references.contains) ||
        (folder != null && turn._folderDigest != _currentFolderDigest)) {
      return null;
    }
    return ChatRequest(
      chatId: historyId,
      workspace: workspace,
      model: model,
      prompt: source.prompt,
      paths: source.paths,
      folder: source.folder,
      folderPaths: source.folder == null ? const [] : index,
      historyIdentity: identity,
      authorizationEpoch: epoch,
      scopeRevision: _scopeRevision,
      history: _eligibleHistory(model, epoch, identity),
    ).._submission = source._submission;
  }

  void recoveredTurn(
    ChatTurn turn,
    String text,
    ChatTurnState state,
    Iterable<String> changed,
  ) {
    if (_disposed ||
        !_turns.contains(turn) ||
        turn.state != ChatTurnState.interrupted) {
      return;
    }
    if (text.isNotEmpty) turn._response = text;
    turn._state = state;
    turn._paths.addAll(changed);
    if (changed.isNotEmpty) turn._fileOperation = ChatFileOperation.changed;
    _notify();
  }

  bool canRecall(ChatTurn turn) =>
      available && !sending && identical(_turns.lastOrNull, turn);

  Future<bool> recallTurn(ChatTurn turn) async {
    if (!canRecall(turn)) return false;
    if (turn.messageId == null && !turn.filesChanged) return recall(turn);
    final restore = restoreTurn;
    if (restore == null) return false;
    _restoring = true;
    _notify();
    try {
      if (!await restore(this, turn) || _disposed || !available) return false;
      return _removeTail(turn);
    } finally {
      _restoring = false;
      _notify();
    }
  }

  bool recall(ChatTurn turn) {
    if (!canRecall(turn) || turn.messageId != null || turn.filesChanged) {
      return false;
    }
    return _removeTail(turn);
  }

  bool _removeTail(ChatTurn turn) {
    _turns.removeLast();
    _restorePrompt(turn.request.prompt, draft.text);
    _notify();
    return true;
  }

  bool get canEditPrompt =>
      available && !sending && draft.value.composing.isCollapsed;

  /// Reuse only the question. Keep history and the current attachment scope.
  bool editPrompt(ChatTurn turn) {
    final prompt = turn.request.prompt;
    if (!canEditPrompt || prompt.isEmpty || !_turns.contains(turn)) {
      return false;
    }
    final previous = draft.text;
    if (previous == prompt || previous.startsWith('$prompt\n')) {
      draft.selection = TextSelection.collapsed(offset: prompt.length);
    } else {
      _restorePrompt(prompt, previous);
    }
    return true;
  }

  void _restorePrompt(String prompt, String previous) {
    draft.value = TextEditingValue(
      text: previous.isEmpty ? prompt : '$prompt\n$previous',
      selection: TextSelection.collapsed(offset: prompt.length),
    );
  }

  /// A released editor cannot be the baseline for a later continuation.
  /// Ordinary cancellation in the same workspace remains resumable.
  void releaseWorkspace() {
    for (final turn in _turns) {
      final audit = turn.request.audit;
      if (audit != null) audit.invalid = true;
    }
    cancel();
  }

  void cancel() {
    _active?.cancel();
    _pending?._state = ChatTurnState.cancelled;
    if (_settling) {
      _notify();
      return;
    }
    _active = null;
    _pending = null;
    _notify();
  }

  @override
  void dispose() {
    _disposed = true;
    _revokeWhere((_) => true);
    _active?.cancel();
    draft.removeListener(_notify);
    draft.dispose();
    super.dispose();
  }
}

typedef MentionCandidate = ({String path, bool folder});

class MentionQuery {
  const MentionQuery(this.startUtf16, this.endUtf16, this.query);
  final int startUtf16, endUtf16;
  final String query;

  /// Filter on the prefix at the caret, but replace the entire unfinished
  /// path. A previously attached document remains ordinary editable text.
  static MentionQuery? from(
    TextEditingValue value, {
    List<String> references = const [],
  }) {
    if (!value.selection.isValid ||
        !value.selection.isCollapsed ||
        (value.composing.isValid && !value.composing.isCollapsed)) {
      return null;
    }
    final caret = value.selection.extentOffset;
    if (caret > value.text.length) return null;
    for (final match in _paths.allMatches(value.text)) {
      if (match.end < caret) continue;
      final quoted = match[2] != null;
      final start = match.end - match[1]!.length;
      final content = start + (quoted ? 2 : 1);
      if (caret < content || (quoted && caret == match.end)) return null;
      final path = match[2] ?? match[3]!;
      if (references.contains(path)) return null;
      return MentionQuery(
        start,
        match.end,
        value.text.substring(content, caret),
      );
    }
    return null;
  }

  static final _paths = RegExp(
    r'(?:^|[^\w@＠./+\-])([@＠](?:"([^"\n]+)"|([^\s"@＠,;!?，。；！？：:）)】\]]*)))',
  );

  bool get navigating =>
      query.contains('/') || endUtf16 > startUtf16 + query.length + 1;

  /// Keep unfinished navigation accessible when the caret leaves the path.
  static MentionQuery? pendingPath(
    String text,
    Iterable<String> folders,
    List<String> references,
  ) {
    for (final match in _paths.allMatches(text)) {
      final path = match[2] ?? match[3]!;
      if (!path.contains('/') ||
          references.contains(path) ||
          RegExp(r'\.(md|markdown)$', caseSensitive: false).hasMatch(path)) {
        continue;
      }
      final parent = path.substring(0, path.lastIndexOf('/'));
      if (folders.contains(parent) || path.endsWith('/')) {
        return MentionQuery(match.end - match[1]!.length, match.end, path);
      }
    }
    return null;
  }

  bool confirms(String path) => query.toLowerCase() == '${path.toLowerCase()}/';

  TextEditingValue replace(
    TextEditingValue value,
    String token, {
    bool insideQuotes = false,
  }) => TextEditingValue(
    text: value.text.replaceRange(startUtf16, endUtf16, token),
    selection: TextSelection.collapsed(
      offset: startUtf16 + token.length - (insideQuotes ? 1 : 0),
    ),
  );

  static int? _score(String candidate, String query) {
    final text = candidate.toLowerCase();
    final term = query.toLowerCase();
    if (term.isEmpty) return 0;
    final exact = text.indexOf(term);
    if (exact >= 0) return exact;
    var start = -1, end = -1;
    for (final rune in term.runes) {
      end = text.indexOf(String.fromCharCode(rune), end + 1);
      if (end < 0) return null;
      if (start < 0) start = end;
    }
    return 100 + start + end - start + 1 - term.length;
  }

  List<MentionCandidate> search(
    List<String> paths, {
    Iterable<String> directories = const [],
  }) {
    final ranked = <(MentionCandidate, int)>[];
    final slash = query.lastIndexOf('/');
    final parent = slash < 0 ? null : query.substring(0, slash).toLowerCase();
    final term = query.substring(slash + 1).toLowerCase();
    void rank(String path, bool folder) {
      final candidate = (path: path, folder: folder);
      if (folder && confirms(path)) {
        ranked.add((candidate, -3));
        return;
      }
      final split = path.lastIndexOf('/');
      final name = path.substring(split + 1);
      if (parent != null) {
        if (split < 0 || path.substring(0, split).toLowerCase() != parent) {
          return;
        }
        final score = _score(name, term);
        if (score == null) return;
        ranked.add((candidate, name.toLowerCase() == term ? -1 : score));
        return;
      }
      final filename = _score(name, term);
      final full = _score(path, term);
      if (filename == null && full == null) return;
      final score = filename == null
          ? full! + 40
          : full == null || filename < full + 40
          ? filename
          : full + 40;
      ranked.add((
        candidate,
        path.toLowerCase() == term
            ? -2
            : name.toLowerCase() == term
            ? -1
            : score,
      ));
    }

    for (final path in paths) {
      rank(path, false);
    }
    for (final directory in directories) {
      if (directory.isNotEmpty) rank(directory, true);
    }
    ranked.sort((a, b) {
      final score = a.$2.compareTo(b.$2);
      if (score != 0) return score;
      if (parent != null && a.$1.folder != b.$1.folder) {
        return a.$1.folder ? -1 : 1;
      }
      return a.$1.path.compareTo(b.$1.path);
    });
    return (parent == null ? ranked.take(8) : ranked).map((e) => e.$1).toList();
  }
}
