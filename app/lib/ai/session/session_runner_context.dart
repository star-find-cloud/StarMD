// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// core/src/session/runner/to-llm-message.ts:123–254,274–310.
part of 'session_runner.dart';

SessionModelMessage _textMessage(String role, String text) =>
    SessionModelMessage(
      role: role,
      content: [
        {'type': 'text', 'text': text},
      ],
    );

Iterable<SessionModelMessage> _lowerHistory(
  List<SessionMessage> history,
  SessionModelRef model,
) sync* {
  for (final entry in history) {
    switch (entry.kind) {
      case SessionMessageKind.idle:
        break;
      case SessionMessageKind.synthetic:
        yield _textMessage('user', entry.payload['text'] as String);
      case SessionMessageKind.user:
        final text = entry.payload['text'] as String;
        final content = [
          for (final skill in (entry.payload['skills'] as List? ?? const []))
            if ((skill as Map)['text'] case final String text)
              {'type': 'text', 'text': text},
          if (text.isNotEmpty) {'type': 'text', 'text': text},
          ..._textAttachments(entry.payload['files'] as List? ?? const []),
        ];
        if (content.isNotEmpty) {
          yield SessionModelMessage(role: 'user', content: content);
        }
      case SessionMessageKind.assistant:
        yield* _lowerAssistant(entry.payload, model);
    }
  }
}

Iterable<Map<String, Object?>> _textAttachments(List<Object?> files) sync* {
  for (final file in files.cast<Map>()) {
    final directory = file['mime'] == 'application/x-directory';
    if (file['mime'] != 'text/plain' && !directory) {
      // Native file/media preparation belongs to the file/tool integration.
      // Do not silently omit an attachment or interpret an authorized URI as a path.
      throw SessionRunFailure(const {
        'type': 'provider.unsupported-operation',
        'message': 'This session adapter cannot prepare the requested media attachment.',
      });
    }
    final source = file['source'] as Map?;
    final name =
        file['name'] ??
        source?['uri'] ??
        (directory ? 'directory' : 'inline attachment');
    final content = utf8.decode(
      base64Decode(file['data'] as String),
      allowMalformed: true,
    );
    yield {
      'type': 'text',
      'text':
          '\n\n${[
            'Attached ${directory ? 'directory' : 'file'}: $name',
            if (file['description'] case final String description) 'Description: $description',
            if (!directory || content.isNotEmpty) ...['', content],
          ].join('\n')}',
    };
  }
}

Iterable<SessionModelMessage> _lowerAssistant(
  Map<String, Object?> assistant,
  SessionModelRef model,
) sync* {
  final source = assistant['model'] as Map;
  final sameProvider = source['providerID'] == model.providerId;
  final sameModel = sameProvider && source['id'] == model.id;
  final all = (assistant['content'] as List).cast<Map<String, Object?>>();
  final error = assistant['error'] as Map?;
  final cut = error != null || assistant['finish'] == null;
  final tail = cut ? all.lastOrNull : null;
  final keep = error == null || error['type'] == 'aborted'
      ? all
      : all.take(
          all.lastIndexWhere(
                (item) =>
                    item['type'] == 'tool' &&
                    item['executed'] != true &&
                    _ranTool(item),
              ) +
              1,
        );
  final items = [
    for (final item in keep)
      if (!cut ||
          item['type'] != 'tool' ||
          _ranTool(item) ||
          _isInputError(item))
        item,
  ];
  final parts = <Map<String, Object?>>[];
  final laterResults = <SessionModelMessage>[];
  for (final (index, item) in items.indexed) {
    final native = _nativeForModel(
      item,
      model,
      sameModel && !identical(item, tail),
    );
    switch (item['type']) {
      case 'text':
        final text = item['text'] as String;
        if ((cut ? text.trim() : text).isNotEmpty) {
          parts.add({'type': 'text', 'text': text, 'native': ?native});
        }
      case 'reasoning':
        final text = item['text'] as String;
        final reasoningNative = _nativeForModel(item, model, sameModel);
        if (cut &&
            !items
                .skip(index + 1)
                .any(
                  (after) =>
                      after['type'] == 'tool' ||
                      after['type'] == 'text' &&
                          (after['text'] as String).trim().isNotEmpty,
                )) {
          continue;
        }
        if (text.isNotEmpty ||
            reasoningNative != null && reasoningNative.isNotEmpty) {
          parts.add({
            'type': 'reasoning',
            'text': text,
            'native': ?reasoningNative,
          });
        }
      case 'tool':
        final state = item['state'] as Map;
        final hosted = item['executed'] == true;
        // A raw, partial input may be recorded, but its only model-visible
        // replay is a settled input error; no stored call is executed here.
        final input = state['input'];
        if (state['status'] == 'streaming' || state['status'] == 'running') {
          continue;
        }
        final id = item['id'];
        final name = item['name'];
        final callNative = _nativeForModel(item, model, sameModel);
        final resultNative = _nativeForModel(
          item,
          model,
          hosted ? sameProvider : sameModel,
        );
        parts.add({
          'type': 'tool-call',
          'id': id,
          'name': name,
          'input': input,
          'providerExecuted': hosted,
          'native': ?callNative,
        });
        final result = <String, Object?>{
          'type': 'tool-result',
          'id': id,
          'name': name,
          'providerExecuted': hosted,
          'native': ?resultNative,
          'content': state['content'] ?? const [],
          'error': ?state['error'],
        };
        if (hosted) {
          parts.add(result);
        } else {
          laterResults.add(
            SessionModelMessage(role: 'tool', content: [result]),
          );
        }
    }
  }
  if (parts.isNotEmpty) {
    yield SessionModelMessage(role: 'assistant', content: parts);
  }
  yield* laterResults;
}

Map<String, Object?>? _nativeForModel(
  Map<String, Object?> item,
  SessionModelRef model,
  bool keep,
) =>
    keep && item['native'] != null ? {model.metadataKey: item['native']} : null;

bool _ranTool(Map<String, Object?> item) =>
    (item['time'] as Map)['ran'] != null ||
    (item['state'] as Map)['status'] == 'completed';

bool _isInputError(Map<String, Object?> item) {
  final state = item['state'] as Map;
  return state['status'] == 'error' &&
      ((state['error'] as Map)['type'] as String).startsWith('tool.input');
}
