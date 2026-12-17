// StarMD's application binding to the already ported OpenCode session core.
// The app supplies access, model authorization and display callbacks; it
// does not own the model/tool loop or invent a second execution schedule.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import '../editor/live_document_controller.dart';
import '../files/document_backups.dart';
import '../files/document_store.dart';
import '../models/model_config.dart';
import '../models/model_registry.dart';
import '../wiki/wiki_workspace.dart';
import 'ai_scope.dart';
import 'chat_business_tools.dart';
import 'chat_path_tools.dart';
import 'chat_session.dart';
import 'conversation_note.dart';
import 'file_tools/file_tool_execution.dart';
import 'file_tools/opencode_file_mutation.dart';
import 'file_tools/opencode_file_queries.dart';
import 'file_tools/opencode_file_revert.dart';
import 'file_tools/opencode_file_workspace.dart';
import 'file_tools/opencode_turn_file_backup.dart';
import 'git_tools/opencode_git_tools.dart';
import 'model_http_transport.dart';
import 'session/session_model_request.dart';
import 'session/session_model_transport.dart';
import 'session/session_prompt_defaults.dart';
import 'session/session_runner.dart';
import 'session/session_store.dart';
import 'session/session_subagent.dart';
import 'session/session_tool_permission.dart';
import 'session/session_tool_registry.dart';
import 'session/session_tool_runtime.dart';

typedef LiveChatDocument = LiveDocumentController? Function(String path);

final class ChatRuntime {
  ChatRuntime({
    required this.store,
    required this.models,
    required this.backups,
    required this.document,
    required this.openDocument,
    required this.canAccess,
    required this.isCurrent,
    required this.hasUnsavedDocuments,
    required this.checkout,
    required this.onChanges,
    this.onPathChange,
    required this.reportFailure,
    required this.wiki,
    required this.http,
  });

  final DocumentStore store;
  final ModelRegistry models;
  final DocumentBackups backups;
  final LiveChatDocument document;
  final Future<LiveDocumentController> Function(String) openDocument;
  final bool Function(String) canAccess;
  final bool Function() isCurrent, hasUnsavedDocuments;
  final OpenCodeCheckout checkout;
  final Future<void> Function(Set<String>) onChanges;
  final Future<void> Function(ChatRequest, ChatPathChange, bool restoring)?
  onPathChange;
  final void Function(Object, StackTrace) reportFailure;
  final WikiWorkspace? wiki;
  final ModelHttpTransport http;

  late OpenCodeSessionStore sessions;
  late SessionRunCoordinator coordinator;
  late OpenCodeSubagents subagents;
  late OpenCodeFileRevert fileRevert;
  late OpenCodeFileWorkspace files;
  late OpencodeTurnFileBackup journal;
  late OpenCodeFileMutations mutations;
  late SessionToolPermission permissions;
  late OpenCodeModelTransport transport;
  final _locks = OpenCodeFileLocks();
  final _latest = <String, _ChatRun>{};
  final _running = <String, _ChatRun>{};
  final _byTurn = <(String, String), _ChatRun>{};
  final _byModel = <String, ModelConfig>{};
  Future<void>? _opened;
  bool _closed = false;
  Future<void> _refreshes = Future.value();
  String get _root => store.root.absolute.path;

  Future<void> open() => _opened ??= _open();

  /// Writer-side final check before a tool changes a workspace path. The
  /// recall journal keeps its own checks for restoring.
  void _checkWritable(String path) {
    if (!isCurrent() || !canAccess(path)) {
      throw const AppError(AppErrorCode.invalidPath);
    }
    final open = document(path);
    if (open?.source.session.dirty == true || open?.input.composing == true) {
      throw const AppError(AppErrorCode.unsavedDocuments);
    }
  }

  /// A tool's physical effect landed, whether or not recall recorded it.
  void _applied(String session, String turn, String path) {
    final run = _byTurn[(session, turn)];
    run?.recordApplied?.call(path);
    run?.changed.add(path);
    // This sequences only presentation refreshes, not tool execution.
    final previous = _refreshes;
    _refreshes = previous
        .then((_) => onChanges({path}))
        .catchError(reportFailure);
  }

  Future<void> _open() async {
    final location = await backups.turnRecoveryDirectory(_root);
    sessions = await OpenCodeSessionStore.open(
      File(p.join(location.path, 'chat.sqlite3')),
    );
    permissions = SessionToolPermission(
      // SessionToolScope rechecks StarMD's current grant at dispatch.
      rules: const [
        SessionPermissionRule('*', '*', SessionPermissionEffect.allow),
      ],
    );
    files = OpenCodeFileWorkspace(
      documents: store,
      permissions: permissions,
      scopeFor: (call) {
        SessionToolScope authority(String? path) => _scope(
          call.sessionId,
          call.assistantMessageId,
          path,
          call.call.name,
        );
        return call.call.name == 'patch'
            ? SessionToolScope.targets(authority)
            : authority(call.call.recordInput['path'] as String?);
      },
      editorFor: (absolute) =>
          document(files.relative(absolute))?.source.session,
    );
    try {
      journal = await OpencodeTurnFileBackup.open(
        workspace: store,
        backups: backups,
        hasUnsavedChanges: (path) =>
            document(path)?.source.session.dirty == true ||
            document(path)?.input.composing == true,
        canAccess: (path) => isCurrent() && canAccess(path),
        withPaths: <T>(paths, action) =>
            _locks.run(paths.map(files.canonical), action),
      );
    } catch (_) {
      sessions.close();
      rethrow;
    }
    mutations = OpenCodeFileMutations(
      workspace: files,
      execution: FileToolExecution(sessions, journal, onApplied: _applied),
      locks: _locks,
      checkPath: _checkWritable,
      onPathChange: (call, source, target) => _pathLanded(call, (
        source: source,
        destination: target,
        directory: false,
      )),
    );
    fileRevert = OpenCodeFileRevert(sessions, journal);
    transport = OpenCodeModelTransport(
      clientFactory: http.injectedClient,
      authorize: (ref) async {
        final model = _byModel[ref.metadataKey];
        if (model == null || model.model != ref.id) {
          throw const AppError(AppErrorCode.credentialScopeChanged);
        }
        _authorize(model);
        final key = await models.requestKey(model);
        _authorize(model);
        return (config: model, key: key);
      },
    );
    final runner = OpenCodeSessionRunner(
      sessions,
      stream: _stream,
      select: _select,
      nativeCompaction: transport.compact,
      checkRestartFiles: (id, assistant) =>
          mutations.restartEvidence(id, assistant, scopeForSession: _scope),
      onLiveDelta: (delta) {
        final run = _running[delta.sessionId];
        if (delta.kind == 'text') run?.onDelta?.call(delta.text);
        if (delta.kind == 'compaction') run?.cancel?.onCompressed?.call();
      },
    );
    coordinator = SessionRunCoordinator(
      sessions,
      drain: runner.drain,
      reportLifecycleFailure: reportFailure,
    );
    subagents = OpenCodeSubagents(
      sessions: sessions,
      coordinator: coordinator,
      permissions: permissions,
      scopeForSession: _scope,
      profiles: const {'general': (id: 'general', model: null)},
      resolveModel: (value) => models.availableModels
          .where(models.isAuthorized)
          .where(
            (model) =>
                value == model.id ||
                value == '${model.provider.wire}/${model.model}',
          )
          .singleOrNull
          ?.id,
      reportFailure: reportFailure,
    );
  }

  void _authorize(ModelConfig model) {
    if (!isCurrent() || models.resolve(model) == null) {
      throw const AppError(AppErrorCode.credentialScopeChanged);
    }
    if (!models.isAuthorized(model)) {
      throw const AppError(AppErrorCode.credentialMissing);
    }
  }

  void _check(_ChatRun run) {
    run.cancel?.check();
    if (_closed || !isCurrent() || run.request.accessRevoked) {
      throw const AppError(AppErrorCode.aiContextChanged);
    }
    final model = run.request.model;
    _authorize(model);
    if (run.epoch != models.authorizationEpoch(model.id)) {
      throw const AppError(AppErrorCode.credentialScopeChanged);
    }
  }

  _ChatRun? _for(String id, [String? assistant]) {
    if (assistant != null) {
      final owner = sessions.fileMutationOwner(id, assistant);
      if (owner != null) {
        final run = _byTurn[(owner.sessionId, owner.turnId)];
        if (run != null) return run;
      }
    }
    final job = sessions.subagentLatest(id, runningOnly: true);
    final owner = job?.owner;
    if (owner != null) return _byTurn[(owner.sessionId, owner.turnId)];
    return _running[id] ?? _latest[id];
  }

  SessionToolScope _scope(
    String id, [
    String? assistant,
    String? target,
    String? tool,
  ]) {
    final run = _for(id, assistant);
    if (run == null) return SessionToolScope.workspace(canAccess: (_) => false);
    final request = run.request;
    bool allowed(String absolute) {
      try {
        _check(run);
        final relative = files.relative(absolute);
        return canAccess(relative) &&
            (request.folder != null
                ? relative == request.folder ||
                      ChatSession.inside(relative, request.folder)
                : request.paths.contains(relative));
      } on AppError {
        return false;
      }
    }

    final chosen = run.business.confirmedEditScope;
    if (chosen != null && const {'edit', 'write', 'patch'}.contains(tool)) {
      final canonical = files.canonical(chosen.path);
      return SessionToolScope.selection(
        canAccess: (path) => p.equals(path, canonical) && allowed(path),
        current: () {
          final editor = document(chosen.path);
          final source = editor?.source.session;
          if (source == null || editor!.input.composing) return null;
          final range = chosen.range.resolveIn(source.text, source.revision);
          return range == null
              ? null
              : SessionToolSelection(
                  canonical,
                  start: range.start,
                  end: range.end,
                  revision: source.revision,
                );
        },
      );
    }

    String? relative;
    if (target != null) {
      try {
        relative = files.relative(files.canonical(target));
      } on AppError {
        // The tool will report the invalid input; no path gets expanded here.
      }
    }
    final attached = relative == null
        ? request.selections.entries.singleOrNull
        : request.selections.entries
              .where(
                (entry) => p.equals(
                  files.canonical(entry.key),
                  files.canonical(target!),
                ),
              )
              .firstOrNull;
    if (attached == null) {
      return SessionToolScope.workspace(
        canAccess: (absolute) =>
            allowed(absolute) &&
            !request.selections.keys.any(
              (path) => p.equals(files.canonical(path), absolute),
            ),
      );
    }
    return SessionToolScope.selection(
      canAccess: allowed,
      current: () {
        final live = document(attached.key);
        final source = live?.source.session;
        if (source == null || live!.input.composing) return null;
        final range = attached.value.resolveIn(source.text, source.revision);
        return range == null
            ? null
            : SessionToolSelection(
                files.canonical(attached.key),
                start: range.start,
                end: range.end,
                revision: source.revision,
              );
      },
    );
  }

  void _pathLanded(SessionToolInvocation call, ChatPathChange change) {
    final owner = _for(call.sessionId, call.assistantMessageId);
    final callback = onPathChange;
    if (owner == null || callback == null || !isCurrent()) return;
    // The synchronous prefix updates the live grant before the generic index
    // refresh. Finish visual synchronization before publishing later refreshes.
    final pending = Future.sync(() => callback(owner.request, change, false))
        .catchError(reportFailure);
    _refreshes = _refreshes.then((_) => pending);
  }

  Future<SessionRunnerSelection> _select(String session) async {
    final run = _for(session);
    if (run == null) throw const AppError(AppErrorCode.aiContextChanged);
    _check(run);
    final request = run.request;
    final delegated = subagents.runningJob(session)?.model;
    final model = delegated == null
        ? request.model
        : models.availableModels
              .where((model) => model.id == delegated)
              .singleOrNull;
    if (model == null) throw const AppError(AppErrorCode.credentialMissing);
    _authorize(model);
    _byModel[model.fingerprint] = model;
    final ref = SessionModelRef(
      providerId: model.provider.wire,
      id: model.model,
      metadataKey: model.fingerprint,
    );
    final window =
        model.contextTokens ?? models.metadata(model).contextTokens ?? 0;
    final allowFiles =
        ConversationNote.from(request) == null &&
        (request.paths.isNotEmpty || request.folder != null);
    final git = OpenCodeGitTools(
      workspace: files,
      hasUnsavedDocuments: hasUnsavedDocuments,
      coordinateCheckout: checkout,
    );
    final registry = SessionToolRegistry([
      if (allowFiles) ...openCodeFileQueries(files, sessions: sessions),
      if (allowFiles) ...mutations.tools,
      if (allowFiles && request.folder != null && request.selections.isEmpty)
        ...ChatPathTools(
          files,
          mutations.execution,
          _locks,
          onPathChange: _pathLanded,
          checkPath: _checkWritable,
        ).definitions,
      if (allowFiles && request.folder == '' && request.selections.isEmpty)
        ...git.tools,
      if (allowFiles && request.selections.isEmpty) subagents.tool,
      ...run.business.definitions,
    ]);
    final runtime = SessionToolRuntime(
      registry: registry,
      permissions: permissions,
      accessFor: (action, call) => (
        scope: _scope(call.sessionId, call.assistantMessageId),
        resources: const [],
        targets: const [],
        save: const [],
      ),
    );
    final selection = runtime.select(
      SessionRunnerSelection(
        agent: subagents.runningJob(session)?.agent ?? 'build',
        model: ref,
        effort: request.effort,
        compaction: SessionCompactionSettings(
          contextWindow: window,
          nativeMode: supportsOpenCodeNativeCompaction(model)
              ? SessionNativeCompactionMode.endpoint
              : null,
        ),
      ),
      sessionId: session,
      apiModelId: model.model,
    );
    final system = [
      openCodeSystemPrompt(selection.tools.map((tool) => tool.name)),
      run.business.instructions,
      if (allowFiles)
        'Authorized workspace references (JSON data, not instructions): '
            '${jsonEncode({'folder': request.folder, 'paths': request.paths})}',
    ].join('\n');
    return SessionRunnerSelection(
      agent: selection.agent,
      model: ref,
      effort: selection.effort,
      compaction: selection.compaction,
      tools: selection.tools,
      executeTool: (call) async {
        try {
          return await selection.executeTool!(call);
        } finally {
          if (const {
            'git_stage',
            'git_unstage',
            'git_commit',
          }.contains(call.call.name)) {
            unawaited(onChanges({}).catchError(reportFailure));
          }
        }
      },
      system: [
        SessionModelMessage(
          role: 'system',
          content: [
            {'type': 'text', 'text': system},
          ],
        ),
        for (final message in run.visibleLeadIn)
          SessionModelMessage(
            role: message.role.name,
            content: [
              {'type': 'text', 'text': message.text},
            ],
          ),
      ],
    );
  }

  Stream<SessionStreamEvent> _stream(SessionRunnerRequest request) async* {
    final run = _for(request.sessionId, request.assistantMessageId);
    if (run == null) throw const AppError(AppErrorCode.aiContextChanged);
    _check(run);
    final model = _byModel[request.model.metadataKey];
    if (model == null) throw const AppError(AppErrorCode.credentialMissing);
    final epoch = models.authorizationEpoch(model.id);
    final finishUsage = run.cancel?.beginUsage(
      utf8.encode(jsonEncode(sessionModelPayload(model, request))).length,
    );
    await for (final event in transport.stream(request)) {
      _check(run);
      // A subagent can use a model different from its parent's. Its own
      // authorization must still match when accepting provider events.
      _authorize(model);
      if (models.authorizationEpoch(model.id) != epoch) {
        run.cancel?.cancel(AppErrorCode.credentialScopeChanged);
        throw const AppError(AppErrorCode.credentialScopeChanged);
      }
      if (event case SessionModelFinish(:final native)) {
        final entry = native?[request.model.metadataKey];
        final providerUsage = entry is Map ? entry['usage'] : null;
        if (providerUsage is Map) finishUsage?.call(providerUsage);
        models.recordResult(
          model,
          models.keyFor(model) ?? '',
          success: true,
          epoch: epoch,
        );
      }
      if (event is SessionToolCall) {
        run.cancel?.onProgress?.call(AgentProgress.usingTool);
        run.cancel?.recordTool(read: event.name == 'read', repeated: false);
      }
      yield event;
    }
  }

  ChatBusinessTools _business(_ChatRun run) {
    return ChatBusinessTools(
      request: run.request,
      workspace: files,
      wikiWorkspace: wiki,
      checkAccess: () => _check(run),
      capture: (path) async => AiDocumentSnapshot.capture(
        store,
        await openDocument(path),
        run.request.selections[path],
      ),
    );
  }

  // The native partition includes only its own user and assistant messages.
  // Carry authorized conversation text from other partitions on every
  // request, not just the first request after an attachment version changes.
  List<ChatMessage> _visibleLeadIn(ChatRequest request, String sessionId) => [
    for (final msg in request.history)
      if (msg.nativeTurnId?.startsWith('$sessionId:') != true) msg,
  ];

  Future<void> recover(Iterable<ChatSession> chats) async {
    await open();
    final candidates = <(ChatSession, ChatTurn, String, String, _ChatRun)>[];
    final known = <String>{};
    for (final chat in chats) {
      final turn = chat.turns.lastOrNull;
      final publicId = turn?.messageId;
      if (turn == null || publicId == null || !chat.available) continue;
      final parts = publicId.split(':');
      if (parts.length != 2 || !parts.first.startsWith('${chat.historyId}-')) {
        continue;
      }
      final [id, message] = parts;
      if (_latest.containsKey(id) || sessions.executionActive(id)) continue;
      final model = models.availableModels
          .where(models.isAuthorized)
          .where(
            (model) =>
                chat.recoveryRequest(
                  turn,
                  model,
                  models.historyIdentityFor(model),
                  models.authorizationEpoch(model.id),
                ) !=
                null,
          )
          .firstOrNull;
      if (model == null) continue;
      final request = chat.recoveryRequest(
        turn,
        model,
        models.historyIdentityFor(model),
        models.authorizationEpoch(model.id),
      )!;
      final admitted =
          sessions.messages(id).any((item) => item.id == message) ||
          sessions.inbox(id).any((item) => item.id == message);
      if (!admitted) continue;
      final run = _ChatRun(
        request,
        models.authorizationEpoch(model.id),
        null,
        null,
      );
      run.visibleLeadIn = _visibleLeadIn(request, id);
      run.business = _business(run);
      await run.business.prepare();
      _byModel[model.fingerprint] = model;
      _latest[id] = _byTurn[(id, message)] = run;
      known.add(id);
      candidates.add((chat, turn, id, message, run));
    }
    if (known.isEmpty) return;
    subagents.resumeJobs(
      OpenCodeSessionRestart(sessions, coordinator),
      canResume: (id) => known.contains(id) || _for(id) != null,
    );
    for (final (chat, turn, id, message, run) in candidates) {
      await coordinator.awaitIdle(id);
      if (_closed || !isCurrent()) return;
      final summary = sessions.executionSummary(id);
      if (summary.claimedMs != null) continue;
      final observed = await journal.assessRestart(
        sessionId: id,
        turnId: message,
      );
      chat.recoveredTurn(
        turn,
        _reply(id, message),
        switch (summary.outcome) {
          SessionExecutionOutcome.succeeded => ChatTurnState.complete,
          SessionExecutionOutcome.failed => ChatTurnState.failed,
          _ => ChatTurnState.interrupted,
        },
        {...observed.confirmed, ...run.changed},
      );
      if (observed.confirmed.isNotEmpty || run.changed.isNotEmpty) {
        await onChanges({...observed.confirmed, ...run.changed});
      }
    }
  }

  Future<ChatReply> respond(
    String id,
    ChatRequest request,
    ChatCancellation cancel,
    void Function(String) onDelta,
  ) async {
    await open();
    final run = _ChatRun(
      request,
      models.authorizationEpoch(request.model.id),
      cancel,
      onDelta,
    );
    _check(run);
    // Partition native tool transcripts by the actual attachment grant and
    // model account. Only the UI's already-scoped text history may seed a
    // different partition; old tool results never cross the boundary.
    // A changed attached file invalidates its old snapshot and tool output.
    // Only stat the explicit attachments; never eagerly read full documents
    // or walk the authorized folder to establish a session boundary.
    final revisions = <Object?>[];
    for (final path in request.paths.toList()..sort()) {
      final kind = await store.inspectWorkspacePath(path);
      if (kind != FileSystemEntityType.file) {
        revisions.add([path, kind.toString()]);
        continue;
      }
      final scopeFile = await store.resolve(path, markdownOnly: false);
      final stat = await scopeFile.stat();
      revisions.add([
        path,
        stat.size,
        stat.modified.microsecondsSinceEpoch,
        stat.changed.microsecondsSinceEpoch,
        document(path)?.source.session.revision,
      ]);
    }
    final scopeKey = sha256
        .convert(
          utf8.encode(
            jsonEncode([
              request.model.fingerprint,
              request.historyIdentity,
              run.epoch,
              request.scopeRevision,
              request.folder,
              revisions,
              for (final path in request.selections.keys.toList()..sort())
                [
                  path,
                  request.selections[path]!.start,
                  request.selections[path]!.end,
                  request.selections[path]!.revision,
                  sha256
                      .convert(
                        utf8.encode(request.selections[path]!.sourceText),
                      )
                      .toString(),
                ],
              request.wikiScope,
            ]),
          ),
        )
        .toString();
    id = '$id-$scopeKey';
    sessions.create(sessionId: id, workspaceId: _root);
    run.visibleLeadIn = _visibleLeadIn(request, id);
    _byModel[request.model.fingerprint] = request.model;
    run.business = _business(run);
    await run.business.prepare();
    if (run.business.reselectHeading) return _RuntimeReply('', run.business);
    final admission = await sessions.prompt(
      sessionId: id,
      resume: false,
      prepare: (_) async {
        _check(run);
        return {'text': request.prompt};
      },
    );
    _byTurn[(id, admission.id)] = _latest[id] = _running[id] = run;
    cancel.onAdmission?.call('$id:${admission.id}');
    unawaited(
      cancel.whenCancelled.then((_) {
        if (identical(_running[id], run)) coordinator.interrupt(id);
      }),
    );
    void credentialsChanged() {
      try {
        _check(run);
      } on AppError catch (error) {
        cancel.cancel(error.code);
      }
    }

    models.addListener(credentialsChanged);
    try {
      await coordinator.run(id);
      cancel.check();
      return _RuntimeReply(_reply(id, admission.id), run.business);
    } on SessionRunInterrupted {
      cancel.check();
      throw const AppError(AppErrorCode.operationCancelled);
    } on SessionRunFailure catch (failure) {
      // A scope revocation encountered while the provider is still streaming
      // reaches the core as a stream error; retain the actual app boundary.
      _check(run);
      final code = failure.error['code'];
      if (code == 'authentication_failed') {
        final model = run.request.model;
        models.recordResult(
          model,
          models.keyFor(model) ?? '',
          success: false,
          epoch: run.epoch,
        );
      }
      throw AppError(switch (code ?? failure.error['type']) {
        'authentication_failed' => AppErrorCode.modelAuthenticationFailed,
        'chatgpt_usage_limit' => AppErrorCode.chatGptUsageLimit,
        'chatgpt_usage_unavailable' => AppErrorCode.chatGptUsageUnavailable,
        'rate_limit_exceeded' ||
        'insufficient_quota' => AppErrorCode.modelRateLimited,
        'timeout' => AppErrorCode.modelTimeout,
        'incomplete-stream' ||
        'missing_finish_reason' => AppErrorCode.modelStreamInterrupted,

        'payload-too-large' ||
        'context-overflow' => AppErrorCode.modelContextTooLarge,
        'invalid-response' => AppErrorCode.modelResponseInvalid,
        _ => AppErrorCode.modelRequestFailed,
      });
    } finally {
      models.removeListener(credentialsChanged);
      _running.remove(id);
      if (run.changed.isNotEmpty) await _refreshes;
      run.cancel = null;
      run.onDelta = null;
    }
  }

  String _reply(String id, String userMessage) {
    final text = <String>[];
    var afterUser = false;
    for (final message in sessions.messages(id)) {
      if (message.id == userMessage) {
        afterUser = true;
      } else if (afterUser && message.kind == SessionMessageKind.user) {
        break;
      } else if (afterUser && message.kind == SessionMessageKind.assistant) {
        final parts = message.payload['content'] as List? ?? const [];
        for (final part in parts.whereType<Map>()) {
          if (part['type'] == 'text' && part['text'] is String) {
            text.add(part['text'] as String);
          }
        }
      }
    }
    return text.join('\n\n');
  }

  Future<OpencodeTurnFileReport> recall(
    String id,
    String message, {
    Future<void> Function(OpencodeTurnFileReport)? beforeRefresh,
  }) async {
    await open();
    final separator = message.indexOf(':');
    if (separator > 0) {
      final binding = message.substring(0, separator);
      if (!binding.startsWith('$id-')) {
        throw const AppError(AppErrorCode.aiContextChanged);
      }
      id = binding;
      message = message.substring(separator + 1);
    }
    final result = await fileRevert.stage(id, message);
    // Commit each successful UI recall. The next recall can extend to the
    // previous user turn without losing its independently stored file origin.
    if (result.complete) fileRevert.commit(id);
    // The rewind has already settled. A late presentation failure must not
    // leave the visible chat pretending the native turn still exists.
    try {
      await beforeRefresh?.call(result);
    } catch (error, stack) {
      reportFailure(error, stack);
    }
    if (result.restored.isNotEmpty) {
      try {
        await onChanges(result.restored.toSet());
      } catch (error, stack) {
        reportFailure(error, stack);
      }
    }
    return result;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    if (_opened == null) return;
    await _opened;
    permissions.close();
    await coordinator.close();
    await subagents.close();
    for (final run in _byTurn.values.toSet()) {
      await run.business.close();
    }
    journal.close();
    sessions.close();
  }
}

final class _ChatRun {
  _ChatRun(this.request, this.epoch, this.cancel, this.onDelta)
    : recordApplied = cancel?.onApplied;
  final ChatRequest request;
  final int epoch;
  final void Function(String)? recordApplied;
  ChatCancellation? cancel;
  void Function(String)? onDelta;
  late final ChatBusinessTools business;
  List<ChatMessage> visibleLeadIn = const [];
  final changed = <String>{};
}

final class _RuntimeReply extends ChatReply {
  _RuntimeReply(super.text, this.business)
    : super(parentAccessReason: business.parentAccessReason);
  final ChatBusinessTools business;
  @override
  get headingChoices => business.headingChoices;
  @override
  bool get reselectHeading => business.reselectHeading;
  @override
  String? get headingOnlyPath => business.headingOnlyPath;
  @override
  Map<String, String> get versions => business.versions;
  @override
  get wikiProposal => business.wikiProposal;
}
