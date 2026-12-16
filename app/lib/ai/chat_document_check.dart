// Explicit document checks are a StarMD business workflow, not a second
// conversational runner. Ordinary chat never calls this code.
import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../core/errors/app_error.dart';
import '../files/document_store.dart';
import '../models/model_registry.dart';
import 'ai_scope.dart';
import 'audit_checkpoint_store.dart';
import 'chat_session.dart';
import 'context_budget.dart';
import 'model_http_transport.dart';
import 'reference_audit.dart';
import 'semantic_audit.dart';

Future<ChatReply> runDocumentCheck({
  required ChatRequest request,
  required AiDocumentSnapshot source,
  required DocumentStore store,
  required ModelRegistry models,
  required ModelHttpTransport transport,
  required ChatCancellation cancel,
  required Future<void> Function() validateScope,
  AuditCheckpointStore? auditCheckpoints,
  ContextBudget? auditBudget,
}) async {
  final audit = request.audit!;
  audit.bind(source);
  if (audit.local) {
    cancel.onProgress?.call(AgentProgress.reading);
    await Future<void>.delayed(Duration.zero);
    await validateScope();
    final local = audit.references ??= ReferenceAudit(source.content);
    if (!local.allRead && !local.readNext()) {
      throw const AppError(AppErrorCode.aiToolLimit);
    }
    if (local.allRead) {
      await Future<void>.delayed(Duration.zero);
      await validateScope();
      local.summarize();
    }
    return const ChatReply('');
  }
  final model = request.model;
  final epoch = models.authorizationEpoch(model.id);
  // The official DeepSeek catalog can omit the known context window.
  // A user declaration and the provider catalog still take precedence.
  final knownWindow =
      model.officialDeepSeekChat &&
          const {'deepseek-flash', 'deepseek-v4-pro'}.contains(model.model)
      ? 1000000
      : null;
  final limits =
      auditBudget ??
      ContextBudget.forModel(
        model.contextTokens ??
            models.metadata(model).contextTokens ??
            knownWindow,
      );
  var key = '';
  cancel.onProgress?.call(AgentProgress.reading);
  await Future<void>.delayed(Duration.zero);
  await validateScope();
  final question = request.prompt;
  List<Map<String, Object?>> packet(String data) => [
    {'role': 'system', 'content': SemanticAudit.instructions},
    {'role': 'user', 'content': '$question\n\nAuthorized data:\n$data'},
  ];
  final effort = request.effort;
  (int, int) measure(String data) {
    final encoded = jsonEncode(
      ModelHttpTransport.wirePayload(model, packet(data), const [], effort),
    );
    return (
      ContextBudget.estimateJson(encoded),
      ContextBudget.wireBytes(encoded),
    );
  }

  final checkpointStore = audit.checkpointStore ?? auditCheckpoints;
  final contentHash = sha256.convert(utf8.encode(source.content)).toString();
  final promptHash = AuditCheckpointStore.promptHash(question);
  final checkpointKey = checkpointStore == null
      ? null
      : AuditCheckpointStore.keyFor(
          workspaceRoot: store.root.absolute.path,
          relativePath: source.path,
          start: source.start,
          end: source.end,
          prompt: question,
        );
  if (audit.semantic == null &&
      checkpointStore != null &&
      checkpointKey != null) {
    final saved = await checkpointStore.load(checkpointKey);
    if (saved != null) {
      final restored = SemanticAudit.fromCheckpointJson(
        saved,
        text: source.content,
        path: source.path,
        contentHash: contentHash,
        promptHash: promptHash,
        inputLimit: limits.inputTokens,
        outputReserve: limits.responseTokens,
        estimate: (data) => measure(data).$1,
      );
      if (restored != null && !restored.complete && restored.canContinue) {
        audit.semantic = restored;
      } else {
        await checkpointStore.delete(checkpointKey);
      }
    }
  }
  final task = audit.semantic ??= SemanticAudit(
    source.content,
    inputLimit: limits.inputTokens,
    outputReserve: limits.responseTokens,
    estimate: (data) => measure(data).$1,
  );
  final maxSteps = audit.stepBudget.clamp(1, SemanticAudit.maxRequests);
  var steps = 0;
  var anyDispatched = false;
  while (steps < maxSteps && task.canContinue) {
    cancel.check();
    await validateScope();
    var dispatched = false;
    final bool progressed;
    try {
      progressed = await task.advance((data) async {
        final (tokens, bytes) = measure(data);
        limits.check(tokens);
        if (bytes > ModelHttpTransport.maxRequestBytes) {
          throw const AppError(AppErrorCode.modelContextTooLarge);
        }
        key = await models.requestKey(model);
        await validateScope();
        dispatched = true;
        anyDispatched = true;
        final answer = await transport.sendTurn(
          model: model,
          effort: effort,
          key: key,
          messages: packet(data),
          cancellation: cancel,
          tools: const [],
          outputTokens: limits.responseTokens,
          onDelta: (_) {},
        );
        await validateScope();
        return answer;
      }, dispatched: () => dispatched);
    } on AppError catch (error) {
      if (dispatched && error.code == AppErrorCode.modelAuthenticationFailed) {
        models.recordResult(model, key, success: false, epoch: epoch);
      }
      if (audit.autoContinue &&
          SemanticAudit.transientRetryCodes.contains(error.code) &&
          task.canContinue) {
        continue;
      }
      rethrow;
    }
    if (checkpointStore != null && checkpointKey != null) {
      if (task.complete || !task.canContinue) {
        await checkpointStore.delete(checkpointKey);
      } else if (task.nextOffset > 0 ||
          task.facts.isNotEmpty ||
          task.pending.isNotEmpty) {
        await checkpointStore.save(
          checkpointKey,
          task.toCheckpointJson(
            path: source.path,
            contentHash: contentHash,
            promptHash: promptHash,
          ),
        );
      }
    }
    if (!progressed && !task.exhausted && !task.noProgress) {
      throw const AppError(AppErrorCode.modelResponseInvalid);
    }
    steps++;
    if (!audit.autoContinue || task.complete || !progressed) break;
  }
  if (anyDispatched) {
    models.recordResult(model, key, success: true, epoch: epoch);
  }

  cancel.check();
  await validateScope();
  return const ChatReply('');
}
