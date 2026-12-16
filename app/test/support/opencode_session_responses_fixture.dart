import 'dart:convert';
import 'dart:io';

/// OpenAI Responses frames used by the Node 3 HTTPS integration fixture.
/// The fixture writes provider wire data, not already normalized tool events.
void writeOpenCodeResponseFrame(
  HttpResponse response,
  Map<String, Object?> frame,
) {
  response.write('data: ${jsonEncode(frame)}\n\n');
}

void startOpenCodeResponse(HttpResponse response, String id) {
  writeOpenCodeResponseFrame(response, {
    'type': 'response.created',
    'response': {
      'id': id,
      'model': 'synthetic',
      'status': 'in_progress',
      'output': [],
    },
  });
}

void writeOpenCodeHostedSearch(HttpResponse response, {required int index}) {
  const item = {
    'type': 'web_search_call',
    'id': 'ws_provider',
    'action': {'type': 'search', 'query': 'synthetic report'},
  };
  writeOpenCodeResponseFrame(response, {
    'type': 'response.output_item.added',
    'output_index': index,
    'item': {...item, 'status': 'in_progress'},
  });
  writeOpenCodeResponseFrame(response, {
    'type': 'response.output_item.done',
    'output_index': index,
    'item': {...item, 'status': 'completed'},
  });
}

void writeOpenCodeResponseCall(
  HttpResponse response, {
  required int index,
  required String name,
  required String arguments,
  required bool completed,
  String? callId,
  String? namespace,
}) {
  final itemId = 'fc_$index';
  final item = {
    'type': 'function_call',
    'id': itemId,
    'call_id': callId ?? 'call_$index',
    'name': name,
    if (namespace != null) 'namespace': namespace,
  };
  writeOpenCodeResponseFrame(response, {
    'type': 'response.output_item.added',
    'output_index': index,
    'item': {...item, 'arguments': '', 'status': 'in_progress'},
  });
  writeOpenCodeResponseFrame(response, {
    'type': 'response.function_call_arguments.delta',
    'output_index': index,
    'item_id': itemId,
    'delta': arguments,
  });
  if (completed) {
    writeOpenCodeResponseFrame(response, {
      'type': 'response.function_call_arguments.done',
      'output_index': index,
      'item_id': itemId,
      'arguments': arguments,
    });
    writeOpenCodeResponseFrame(response, {
      'type': 'response.output_item.done',
      'output_index': index,
      'item': {...item, 'arguments': arguments, 'status': 'completed'},
    });
  }
}

void finishOpenCodeResponse(
  HttpResponse response,
  String text, {
  String? streamedText,
  bool withDoneItem = true,
  bool incomplete = false,
}) {
  const id = 'msg_provider';
  writeOpenCodeResponseFrame(response, {
    'type': 'response.output_item.added',
    'output_index': 0,
    'item': {
      'type': 'message',
      'id': id,
      'role': 'assistant',
      'status': 'in_progress',
      'content': [],
    },
  });
  writeOpenCodeResponseFrame(response, {
    'type': 'response.output_text.delta',
    'output_index': 0,
    'content_index': 0,
    'item_id': id,
    'delta': streamedText ?? text,
  });
  final item = {
    'type': 'message',
    'id': id,
    'role': 'assistant',
    'status': 'completed',
    'content': [
      {'type': 'output_text', 'text': text, 'annotations': []},
    ],
  };
  if (withDoneItem) {
    writeOpenCodeResponseFrame(response, {
      'type': 'response.output_item.done',
      'output_index': 0,
      'item': item,
    });
  }
  writeOpenCodeResponseFrame(response, {
    'type': incomplete ? 'response.incomplete' : 'response.completed',
    'response': {
      'id': 'resp_next',
      'model': 'synthetic',
      'status': incomplete ? 'incomplete' : 'completed',
      if (incomplete) 'incomplete_details': {'reason': 'max_output_tokens'},
      'output': [item],
      'usage': {
        'input_tokens': 14,
        'output_tokens': 7,
        'total_tokens': 21,
        'input_tokens_details': {'cached_tokens': 5},
        'output_tokens_details': {'reasoning_tokens': 2},
      },
    },
  });
}
