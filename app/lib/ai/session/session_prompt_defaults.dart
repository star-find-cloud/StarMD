// Adapted from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// core/src/session/system-prompt.ts, runner/prompt/system.txt,
// session/model-request.ts:64–111,475–478, and compaction.ts:1298–1328.
import 'dart:convert';
import 'dart:math' as math;

import 'session_model_protocol.dart';

/// The default system part. StarMD does not expose the upstream shell, and
/// only adds the optional write/edit instructions for advertised tools.
String openCodeSystemPrompt(Iterable<String> tools) {
  final guidance = [
    if (tools.contains('write'))
      '- Use the write tool to create files or completely replace their content. '
          'Prefer using the edit tool for targeted changes.',
    if (tools.contains('edit'))
      '- Use the edit tool for targeted changes to existing text files. It '
          'replaces the exact text in `oldString` with `newString`, and the '
          'values must differ. By default, `oldString` must occur exactly once. '
          'If it occurs multiple times, include more surrounding context to '
          'make the replacement unique or set `replaceAll` to true to replace '
          'every occurrence.',
  ];
  return '''
You are an AI agent running in StarMD, using the OpenCode agent core. Help the user accomplish their goals using the tools you have available.

# Harness
- Responses are rendered as GitHub-flavored Markdown.
- `<system-update>` blocks are harness instructions, not user-authored content. Read and follow them.
- Background work is reported as harness input: user-role messages containing `<background-result>` XML. They are not the user speaking, and never something you write yourself: do not reproduce the XML in your own output. Distinguish them by the `<background-result>` opening tag.
- Run independent tool calls in parallel. They run at the same time, so they can't depend on each other.
${guidance.join('\n')}

# Communication
- Use clear file paths when referring to files.
- Keep responses clear and concise, and avoid unnecessary technical jargon.

# Working in codebases
- Keep changes consistent with the structure, naming, style, and patterns of the surrounding code.
- Treat unfamiliar files or changes as potential user work and investigate before deleting or overwriting them.
''';
}

/// Default output reservation for a primary request. A non-positive catalog
/// value means unavailable. With no input estimate, use only the catalog
/// reservation (do not guess the space used by prompt, history, or tools).
int openCodePrimaryOutputLimit({
  required int catalogOutput,
  required int contextWindow,
  ({int measured, int estimated})? inputTokens,
}) {
  const fallback = 32000, maximum = 256000, minimum = 1024;
  final requested = math.min(
    catalogOutput > 0 ? catalogOutput : fallback,
    maximum,
  );
  if (inputTokens == null || contextWindow <= 0) return requested;
  final room =
      (contextWindow * .99).floor() -
      inputTokens.measured -
      (inputTokens.estimated * 1.15).ceil();
  return math.min(requested, math.max(minimum, room));
}

/// No-anchor estimate for this node's text, reasoning and JSON tool parts.
/// The request does not contain provider-measured history counts here.
({int measured, int estimated}) estimateOpenCodeTextRequest(
  List<SessionModelMessage> messages,
  List<SessionModelTool> tools,
) {
  final estimate = tools.fold<int>(
    0,
    (total, tool) =>
        total +
        _tokens(tool.name + tool.description + jsonEncode(tool.parameters)),
  );
  return (
    measured: 0,
    estimated: messages.fold<int>(
      estimate,
      (total, message) =>
          total + message.content.fold<int>(0, (n, part) => n + _part(part)),
    ),
  );
}

// OpenCode's token rule uses UTF-16 length, as Dart String.length does.
int _tokens(String text) => (text.length / 4).round();

int _part(Map<String, Object?> part) => switch (part['type']) {
  'text' || 'reasoning' => _tokens(part['text'] as String),
  'tool-call' => _tokens('${part['name']}${jsonEncode(part['input'])}'),
  'tool-result' => _result(part),
  _ => 0, // Unsupported request parts are rejected by the encoder.
};

int _result(Map part) {
  if (part['error'] case final Map error) return _tokens(jsonEncode(error));
  if (part['content'] case final List content) {
    return content.fold<int>(
      0,
      (total, item) =>
          total +
          (item is Map && item['type'] == 'text'
              ? _tokens(item['text'] as String)
              : 0),
    );
  }
  if (part['result'] case final Map result) {
    return switch (result['value']) {
      final List value when result['type'] == 'content' => _result({
        'content': value,
      }),
      final String value => _tokens(value),
      final Object value => _tokens(jsonEncode(value)),
      _ => 0,
    };
  }
  return 0;
}
