import 'dart:developer' as developer;
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Short-lived verification events. The sink accepts only fixed event names and
/// process-local integer identifiers, never provider IDs or model/tool content.
enum ChatGptEvidenceEvent {
  readReceived('read_markdown.received'),
  readSucceeded('read_markdown.succeeded'),
  outputAccepted('function_call_output.http_accepted'),
  completed('response.completed');

  const ChatGptEvidenceEvent(this.label);
  final String label;
}

typedef ChatGptEvidenceSink = void Function(
  ChatGptEvidenceEvent event,
  int operation,
  int round,
  int? call,
);

class ChatGptEvidence {
  ChatGptEvidence(this.sink) : operation = ++_nextOperation;
  static int _nextOperation = 0;
  final int operation;
  final ChatGptEvidenceSink sink;
  int _round = 0;
  final _calls = <String, int>{};
  final _pending = <String>{};

  static ChatGptEvidenceSink? get debugSink {
    if (!kDebugMode ||
        !Platform.isWindows ||
        Platform.environment['STARMD_OAUTH_EVIDENCE'] != '1') {
      return null;
    }
    return (event, operation, round, call) {
      developer.log(
        '${event.label} operation=$operation round=$round${call == null ? '' : ' call=$call'}',
        name: 'StarMD.ChatGPT',
      );
    };
  }

  void beginRound() => _round++;

  void received(String wireId) {
    final call = _calls.putIfAbsent(wireId, () => _calls.length + 1);
    sink(ChatGptEvidenceEvent.readReceived, operation, _round, call);
  }

  void succeeded(String wireId) {
    final call = _calls[wireId];
    if (call == null) return;
    _pending.add(wireId);
    sink(ChatGptEvidenceEvent.readSucceeded, operation, _round, call);
  }

  /// Called after the request body is closed and a 2xx SSE response is open.
  void accepted(List<Map<String, Object?>> input) {
    if (_pending.isEmpty) return;
    for (final item in input) {
      final id = item['call_id'];
      if (item['type'] == 'function_call_output' &&
          item['namespace'] == 'starmd' &&
          item['name'] == 'read_markdown' &&
          item['output'] is String &&
          _pending.remove(id)) {
        sink(
          ChatGptEvidenceEvent.outputAccepted,
          operation,
          _round,
          _calls[id],
        );
      }
    }
  }

  void completed() =>
      sink(ChatGptEvidenceEvent.completed, operation, _round, null);
}
