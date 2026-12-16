// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// packages/ai/src/schema/{events,message}.ts and core/src/session/model-request.ts.
import 'session_store.dart';

typedef SessionModelStream = Stream<SessionStreamEvent> Function(
  SessionRunnerRequest request,
);

/// Native windows are provider operations, not text summaries.
enum SessionNativeCompactionMode { endpoint, trigger }

typedef SessionNativeCompactionResult = ({
  List<SessionModelMessage> messages,
  Map<String, Object?>? usage,
  num cost,
});

typedef SessionNativeCompactor = Future<SessionNativeCompactionResult> Function(
  SessionRunnerRequest request,
  SessionNativeCompactionMode mode,
);

final class SessionModelRef {
  const SessionModelRef({
    required this.providerId,
    required this.id,
    String? metadataKey,
  }) : metadataKey = metadataKey ?? providerId;

  final String providerId, id, metadataKey;
}

/// Canonical content parts, in order, scoped to their actual role. Native
/// metadata, when retained, is keyed by the provider's metadata key.
final class SessionModelMessage {
  const SessionModelMessage({required this.role, required this.content});
  final String role;
  final List<Map<String, Object?>> content;
}

final class SessionModelTool {
  const SessionModelTool({
    required this.name,
    required this.description,
    required this.parameters,
    this.providerExecuted = false,
  });
  final String name, description;
  final Map<String, Object?> parameters;
  final bool providerExecuted;
}

final class SessionRunnerRequest {
  const SessionRunnerRequest({
    required this.sessionId,
    required this.assistantMessageId,
    required this.agent,
    required this.model,
    required this.messages,
    required this.tools,
    required this.cancellation,
    this.toolsDisabled = false,
    this.effort,
    this.outputTokens,
  });
  final String sessionId, assistantMessageId, agent;
  final SessionModelRef model;
  final List<SessionModelMessage> messages;
  final List<SessionModelTool> tools;
  final SessionRunCancellation cancellation;
  final bool toolsDisabled;
  final String? effort;
  final int? outputTokens;
}

sealed class SessionStreamEvent {
  const SessionStreamEvent();
}

final class SessionTextStart extends SessionStreamEvent {
  const SessionTextStart({required this.id, this.native});
  final String id;
  final Map<String, Object?>? native;
}

final class SessionTextDelta extends SessionStreamEvent {
  const SessionTextDelta({required this.id, required this.text, this.native});
  final String id, text;
  final Map<String, Object?>? native;
}

final class SessionTextEnd extends SessionStreamEvent {
  const SessionTextEnd({required this.id, this.text, this.native});
  final String id;
  final String? text;
  final Map<String, Object?>? native;
}

final class SessionReasoningStart extends SessionStreamEvent {
  const SessionReasoningStart({required this.id, this.native});
  final String id;
  final Map<String, Object?>? native;
}

final class SessionReasoningDelta extends SessionStreamEvent {
  const SessionReasoningDelta({
    required this.id,
    required this.text,
    this.native,
  });
  final String id, text;
  final Map<String, Object?>? native;
}

final class SessionReasoningEnd extends SessionStreamEvent {
  const SessionReasoningEnd({required this.id, this.text, this.native});
  final String id;
  final String? text;
  final Map<String, Object?>? native;
}

final class SessionToolInputStart extends SessionStreamEvent {
  const SessionToolInputStart({
    required this.id,
    required this.name,
    this.namespace,
    this.providerExecuted = false,
    this.native,
  });
  final String id, name;
  final String? namespace;
  final bool providerExecuted;
  final Map<String, Object?>? native;
}

final class SessionToolInputDelta extends SessionStreamEvent {
  const SessionToolInputDelta({
    required this.id,
    required this.name,
    required this.text,
    this.namespace,
  });
  final String id, name, text;
  final String? namespace;
}

final class SessionToolInputEnd extends SessionStreamEvent {
  const SessionToolInputEnd({
    required this.id,
    required this.name,
    this.text,
    this.namespace,
    this.native,
  });
  final String id, name;
  final String? text, namespace;
  final Map<String, Object?>? native;
}

final class SessionToolInputError extends SessionStreamEvent {
  const SessionToolInputError({
    required this.id,
    required this.name,
    required this.raw,
    this.namespace,
  });
  final String id, name, raw;
  final String? namespace;
}

/// A protocol-confirmed call. An input fragment is never an invocation.
final class SessionToolCall extends SessionStreamEvent {
  const SessionToolCall({
    required this.id,
    required this.name,
    required this.input,
    this.providerExecuted = false,
    this.namespace,
    this.native,
  });
  final String id, name;

  /// The provider's confirmed, decoded JSON, before tool schema repair.
  final Object? input;

  /// The record-shaped transcript projection used by OpenCode's publisher.
  Map<String, Object?> get recordInput => switch (input) {
    final Map<String, Object?> value => value,
    final Map value when value.keys.every((key) => key is String) =>
      Map<String, Object?>.from(value),
    final value => {'value': value},
  };
  final bool providerExecuted;
  final String? namespace;
  final Map<String, Object?>? native;
}

final class SessionToolResult extends SessionStreamEvent {
  const SessionToolResult({
    required this.id,
    required this.name,
    this.content = const [],
    this.error,
    this.providerExecuted = true,
    this.namespace,
    this.native,
  });
  final String id, name;
  final List<Map<String, Object?>> content;
  final bool providerExecuted;
  final String? namespace;
  final Map<String, Object?>? error, native;
}

final class SessionModelFinish extends SessionStreamEvent {
  const SessionModelFinish({
    required this.reason,
    this.rawFinish,
    this.usage,
    this.cost = 0,
    this.native,
  });
  final String reason;
  final String? rawFinish;
  final Map<String, Object?>? usage, native;
  final num cost;
}

enum SessionModelErrorKind {
  interrupted('incomplete-stream'),
  malformed('invalid-response'),
  transport('provider.transport'),
  provider('provider.invalid-request'),
  payloadTooLarge('payload-too-large'),
  contextOverflow('context-overflow'),
  invalidReasoning('invalid-reasoning');

  const SessionModelErrorKind(this.wire);
  final String wire;
}

final class SessionModelStreamException implements Exception {
  const SessionModelStreamException({
    required this.kind,
    required this.message,
    this.retryable = false,
    this.code,
    this.retryAfterMs,
  });
  final SessionModelErrorKind kind;
  final String message;
  final bool retryable;
  final String? code;
  final int? retryAfterMs;
  Map<String, Object?> get error => {
    'type': kind.wire,
    'message': message,
    'code': ?code,
  };
}
