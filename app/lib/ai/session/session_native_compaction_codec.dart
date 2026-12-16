// OpenCode v2.5.0: protocols/utils/responses-compaction.ts and open-responses.ts.
import 'dart:convert';

import 'session_model_protocol.dart';

typedef _Map = Map<String, Object?>;

List<Map<String, Object?>> encodeSessionNativeWindow(
  List<SessionModelMessage> messages,
) => [
  for (final m in messages) {'role': m.role, 'content': m.content},
];

List<SessionModelMessage>? decodeSessionNativeWindow(
  Object? raw, {
  required SessionModelRef model,
}) {
  if (raw is! List) return null;
  final messages = <SessionModelMessage>[];
  var hasCheckpoint = false;
  for (final entry in raw) {
    final map = _object(entry);
    final role = map?['role'];
    final content = map?['content'];
    if ((role != 'user' && role != 'assistant') ||
        content is! List ||
        content.isEmpty) {
      return null;
    }
    final parts = <_Map>[];
    for (final entry in content) {
      final part = _object(entry);
      if (part == null) return null;
      switch (part['type']) {
        case 'compaction':
          if (role != 'assistant' ||
              part['provider'] != model.providerId ||
              !_nonempty(part['encrypted']) ||
              !_optionalString(part['id'])) {
            return null;
          }
          hasCheckpoint = true;
          parts.add({
            'type': 'compaction',
            'provider': model.providerId,
            if (part['id'] != null) 'id': part['id'],
            'encrypted': part['encrypted'],
          });
        case 'text':
        case 'reasoning':
          if (part['text'] is! String ||
              part['type'] == 'reasoning' && role != 'assistant') {
            return null;
          }
          final native = _object(_object(part['native'])?[model.metadataKey]);
          if (part['native'] != null && native == null) return null;
          if (native != null &&
              (!_optionalString(native['itemId']) ||
                  !_optionalString(native['reasoningEncryptedContent']) ||
                  !_validPhase(native['phase']))) {
            return null;
          }
          parts.add({
            'type': part['type'],
            'text': part['text'],
            if (native != null)
              'native': {
                model.metadataKey: {
                  for (final field in [
                    'itemId',
                    'phase',
                    'reasoningEncryptedContent',
                  ])
                    if (native[field] != null) field: native[field],
                },
              },
          });
        case 'media':
          final wire = checkedCompactionMedia(part['wire']);
          if (role != 'user' || wire == null) return null;
          parts.add({'type': 'media', 'wire': wire});
        default:
          return null;
      }
    }
    messages.add(SessionModelMessage(role: role as String, content: parts));
  }
  return hasCheckpoint ? messages : null;
}

List<SessionModelMessage>? decodeResponsesCompactionOutput(
  Object? raw,
  SessionModelRef model,
) {
  if (raw is! List) return null;
  final result = <SessionModelMessage>[];
  for (final rawItem in raw) {
    final item = _object(rawItem);
    if (item == null ||
        !_optionalString(item['id']) ||
        !_validPhase(item['phase'])) {
      return null;
    }
    final metadata = {
      model.metadataKey: {
        if (item['id'] != null) 'itemId': item['id'],
        if (item['phase'] != null) 'phase': item['phase'],
        if (item['encrypted_content'] != null)
          'reasoningEncryptedContent': item['encrypted_content'],
      },
    };
    switch (item['type']) {
      case 'compaction':
        result.add(
          SessionModelMessage(
            role: 'assistant',
            content: [
              {
                'type': 'compaction',
                'provider': model.providerId,
                if (item['id'] != null) 'id': item['id'],
                'encrypted': item['encrypted_content'],
              },
            ],
          ),
        );
      case 'reasoning':
        final summary = item['summary'];
        if (summary is! List ||
            !_optionalString(item['encrypted_content']) ||
            summary.any((value) => _object(value)?['text'] is! String)) {
          return null;
        }
        result.add(
          SessionModelMessage(
            role: 'assistant',
            content: [
              if (summary.isEmpty)
                {'type': 'reasoning', 'text': '', 'native': metadata}
              else
                for (final part in summary)
                  {
                    'type': 'reasoning',
                    'text': _object(part)!['text'],
                    'native': metadata,
                  },
            ],
          ),
        );
      case 'message':
        final role = item['role'];
        if (role == 'developer') continue;
        final content = item['content'];
        if ((role != 'user' && role != 'assistant') ||
            content is! List ||
            content.isEmpty) {
          return null;
        }
        final parts = <_Map>[];
        for (final value in content) {
          final part = _object(value);
          if (part == null) return null;
          if ((part['type'] == 'input_text' || part['type'] == 'output_text') &&
              part['text'] is String) {
            parts.add({
              'type': 'text',
              'text': part['text'],
              'native': metadata,
            });
          } else {
            final media = checkedCompactionMedia(part);
            if (role != 'user' || media == null) return null;
            parts.add({'type': 'media', 'wire': media});
          }
        }
        result.add(SessionModelMessage(role: role as String, content: parts));
      default:
        return null;
    }
  }
  return decodeSessionNativeWindow(
    encodeSessionNativeWindow(result),
    model: model,
  );
}

Map<String, Object?>? checkedCompactionMedia(Object? raw) {
  final part = _object(raw);
  if (part == null) return null;
  final detail = part['detail'];
  if (detail != null && !{'auto', 'low', 'high', 'original'}.contains(detail)) {
    return null;
  }
  if (part['type'] == 'input_image' && _providerUrl(part['image_url'])) {
    return {
      'type': 'input_image',
      'image_url': part['image_url'],
      'detail': ?detail,
    };
  }
  if (part['type'] != 'input_file' || !_optionalString(part['filename'])) {
    return null;
  }
  final url = part['file_url'];
  final data = part['file_data'];
  if (!(url != null && data == null && _providerUrl(url) ||
      url == null && data is String && _base64OrDataUrl(data))) {
    return null;
  }
  return {
    'type': 'input_file',
    if (url != null) 'file_url': url else 'file_data': data,
    if (part['filename'] != null) 'filename': part['filename'],
    'detail': ?detail,
  };
}

bool _providerUrl(Object? value) {
  if (value is! String) return false;
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'https' && uri.host.isNotEmpty && uri.userInfo.isEmpty ||
          uri.scheme == 'data' && _base64OrDataUrl(value));
}

bool _base64OrDataUrl(String value) {
  try {
    if (value.startsWith('data:')) return UriData.parse(value).isBase64;
    return value.isNotEmpty && base64.decode(value).isNotEmpty;
  } on FormatException {
    return false;
  }
}

_Map? _object(Object? value) => value is Map<String, Object?> ? value : null;
bool _validPhase(Object? value) =>
    value == null || value == 'commentary' || value == 'final_answer';
bool _optionalString(Object? value) => value == null || value is String;
bool _nonempty(Object? value) => value is String && value.trim().isNotEmpty;
