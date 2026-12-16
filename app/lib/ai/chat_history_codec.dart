part of 'chat_session.dart';

enum HistoryProposalKind {
  markdown('markdown'),
  git('git'),
  wiki('wiki');

  const HistoryProposalKind(this.wire);
  final String wire;
}

/// Display-only receipt; it has no patch, command or executable owner.
class HistoryProposal {
  const HistoryProposal(this.kind, this.path, this.state);
  final HistoryProposalKind kind;
  final String? path;
  final AiEditProposalState state;
  bool get applied => state == AiEditProposalState.applied;
  bool get rejected => state == AiEditProposalState.rejected;
}

class _StoredTurn {
  const _StoredTurn({
    required this.modelLabel,
    required this.modelApiId,
    required this.modelDigest,
    required this.identity,
    required this.folderDigest,
    required this.versions,
    required this.replay,
    required this.proposals,
  });
  final String? modelLabel, modelApiId, modelDigest, identity, folderDigest;
  final Map<String, String> versions;
  final List<HistoryProposal> proposals;
  final bool replay;
}

String _newHistoryId() {
  final random = Random.secure();
  final bytes = List.generate(16, (_) => random.nextInt(256));
  return 'chat-${bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join()}';
}

String _historyDigest(String value) =>
    sha256.convert(utf8.encode(value)).toString();
String _modelDigest(ModelConfig model) =>
    _historyDigest(jsonEncode([model.provider.wire, model.fingerprint]));

const _states = {
  ChatTurnState.pending: 'pending',
  ChatTurnState.complete: 'complete',
  ChatTurnState.failed: 'failed',
  ChatTurnState.cancelled: 'cancelled',
  ChatTurnState.interrupted: 'interrupted',
};

const _errors = {
  AppErrorCode.modelRequestFailed: 'request_failed',
  AppErrorCode.modelAuthenticationFailed: 'authentication_failed',
  AppErrorCode.modelRateLimited: 'rate_limited',
  AppErrorCode.modelTimeout: 'timeout',
  AppErrorCode.modelStreamInterrupted: 'stream_interrupted',
  AppErrorCode.modelOutputLimit: 'output_limit',
  AppErrorCode.modelContextTooLarge: 'context_limit',
  AppErrorCode.modelResponseInvalid: 'invalid_response',
  AppErrorCode.modelStreamingRequired: 'stream_required',
  AppErrorCode.aiToolProtocol: 'tool_protocol',
  AppErrorCode.aiToolLimit: 'tool_limit',
  AppErrorCode.aiContextChanged: 'source_changed',
  AppErrorCode.chatReferenceInvalid: 'invalid_reference',
  AppErrorCode.credentialMissing: 'missing_credential',
  AppErrorCode.credentialScopeChanged: 'identity_changed',
};

Map<String, Object?> _encodeSession(ChatSession chat) => {
  'version': 2,
  'id': chat.historyId,
  'workspace': chat.workspace,
  if (chat._scopeRevision != 0) 'scopeRevision': chat._scopeRevision,
  'folder': chat.folder,
  'draft': chat.draft.text,
  'references': [...chat.references],
  'needsReselection': [
    ...{
      ...chat._expiredSelections,
      ...chat._selections.keys,
    }.where(chat._references.contains),
  ],
  'modelId': chat.pickedModel?.id ?? chat.restoredModelId,
  'modelApiId': chat.pickedModel?.model ?? chat.restoredModelApiId,
  'archived': chat._archived == true,
  'trashId': chat.trashId,
  'turns': [for (final turn in chat._turns) _encodeTurn(turn)],
};

Map<String, Object?> _encodeTurn(ChatTurn turn) {
  final request = turn.request;
  final reply = turn.reply;
  final stored = turn._stored;
  final versions =
      stored?.versions ?? reply?.versions ?? const <String, String>{};
  final proposals = stored != null
      ? turn.historyProposals
      : [
          if (reply?.wikiProposal case final wiki?)
            HistoryProposal(
              HistoryProposalKind.wiki,
              null,
              _binaryState(wiki.applied),
            ),
        ];
  final replay =
      stored?.replay ??
      (request.audit == null &&
          request.wikiScope == null &&
          request.selections.isEmpty &&
          reply?.reselectHeading != true &&
          reply?.headingChoices == null &&
          request.historyIdentity != null &&
          (request.paths.isEmpty ||
              turn.messageId != null ||
              versions.isNotEmpty ||
              ConversationNote.from(request) != null) &&
          versions.values.every(_validVersion.hasMatch));
  return {
    'prompt': request.prompt,
    'messageId': ?turn.messageId,
    if (turn.appliedPaths.isNotEmpty) 'appliedPaths': turn.appliedPaths,
    if (turn._moves.isNotEmpty)
      'moves': [
        for (final move in turn._moves)
          {
            'from': move.source,
            'to': move.destination,
            'directory': move.directory,
          },
      ],
    'response': turn.response,
    'state': _states[turn.state],
    if (turn.filesChanged) 'filesChanged': true,
    'at': turn.startedAt?.toUtc().toIso8601String(),
    if (turn._usage case final items? when items.isNotEmpty)
      'usage': [for (final item in items) item.toJson()],
    if (turn.state == ChatTurnState.failed)
      'error': _errors[turn.error] ?? 'request_failed',
    'attempt': turn.attempt,
    'folder': request.folder,
    'paths': request.paths.map(request._submission.current).toList(),
    'modelLabel': turn.displayModelName,
    'modelApiId': turn.displayModelApiId,
    'modelDigest': turn.usageModelKey,
    'identityDigest':
        stored?.identity ??
        (request.historyIdentity == null
            ? null
            : _historyDigest(request.historyIdentity!)),
    'folderDigest': turn._folderDigest,
    'replay': replay && !request._submission.revoked,
    if (request.accessRevoked) 'accessRevoked': true,
    'versions': {
      for (final v in versions.entries)
        if (_validVersion.hasMatch(v.value))
          request._submission.current(v.key): v.value,
    },
    'proposals': [
      for (final p in proposals)
        {'kind': p.kind.wire, 'path': p.path, 'state': p.state.wire},
    ],
  };
}

final _validVersion = RegExp(r'^\d+:\d+:\d+:[0-9a-f]{64}$');
final _validDigest = RegExp(r'^[0-9a-f]{64}$');
String? _digestField(dynamic value) {
  if (value == null || value is String && _validDigest.hasMatch(value)) {
    return value as String?;
  }
  throw const FormatException('Invalid identity or scope digest');
}

String? _pathField(dynamic value, {bool folder = false}) {
  if (value == null || folder && value == '') return value as String?;
  if (value is String &&
      DocumentStore.validRelativePath(value, markdownOnly: !folder)) {
    return value;
  }
  throw const FormatException('Invalid relative history path');
}

ChatSession _decodeSession(
  Map<String, dynamic> data,
  ChatSession Function(String workspace)? create,
) {
  final version = data['version'];
  if ((version != 1 && version != 2) ||
      data['id'] is! String ||
      !RegExp(r'^chat-[0-9a-f]{32}$').hasMatch(data['id'] as String)) {
    throw const FormatException('Unsupported conversation record');
  }
  final workspace = data['workspace'] as String;
  final chat = create?.call(workspace) ?? ChatSession(workspace);
  try {
    chat._historyId = data['id'] as String;
    chat._scopeRevision = (data['scopeRevision'] as int?) ?? 0;
    if (chat._scopeRevision < 0) {
      throw const FormatException('Invalid scope revision');
    }
    chat._folder = _pathField(data['folder'], folder: true);
    chat._references.addAll(
      (data['references'] as List).map((p) => _pathField(p)!),
    );
    chat._expiredSelections.addAll(
      (data['needsReselection'] as List).map((p) => _pathField(p)!),
    );
    if (!chat._expiredSelections.every(chat._references.contains)) {
      throw const FormatException('Invalid selection references');
    }
    chat._restoredModelId = data['modelId'] as String?;
    chat._restoredModelApiId = data['modelApiId'] as String?;
    chat._archived = data['archived'] as bool;
    chat._trashId = data['trashId'] as String?;
    chat.draft.text = data['draft'] as String;
    for (final entry in data['turns'] as List) {
      chat._turns.add(
        _decodeTurn(
          chat.workspace,
          entry as Map<String, dynamic>,
          version as int,
        ),
      );
    }
    return chat;
  } catch (_) {
    chat.dispose();
    rethrow;
  }
}

AiEditProposalState _binaryState(bool applied) =>
    applied ? AiEditProposalState.applied : AiEditProposalState.pending;

ChatPathChange _decodeMove(Object? value) {
  if (value is! Map ||
      value['from'] is! String ||
      value['to'] is! String ||
      value['directory'] is! bool) {
    throw const FormatException('Invalid conversation path move');
  }
  final source = value['from'] as String;
  final target = value['to'] as String;
  if (!DocumentStore.validRelativePath(source) ||
      !DocumentStore.validRelativePath(target) ||
      source == target) {
    throw const FormatException('Invalid conversation path move');
  }
  return (
    source: source,
    destination: target,
    directory: value['directory'] as bool,
  );
}

ChatTurn _decodeTurn(String workspace, Map<String, dynamic> data, int version) {
  final state = _states.entries
      .where((s) => s.value == data['state'])
      .firstOrNull
      ?.key;
  if (state == null) throw const FormatException('Unknown conversation state');
  final versions = Map<String, String>.from(data['versions'] as Map);
  if (!versions.values.every(_validVersion.hasMatch)) {
    throw const FormatException('Invalid document fingerprint');
  }
  for (final path in versions.keys) {
    _pathField(path);
  }
  final receipts = <HistoryProposal>[];
  for (final item in data['proposals'] as List) {
    final kind = HistoryProposalKind.values
        .where((k) => k.wire == item['kind'])
        .firstOrNull;
    if (kind == null) throw const FormatException('Unknown proposal receipt');
    final decision = version == 1
        ? _binaryState(item['applied'] as bool)
        : AiEditProposalState.values
              .where((s) => s.wire == item['state'])
              .firstOrNull;
    if (decision == null ||
        (kind != HistoryProposalKind.markdown &&
            decision == AiEditProposalState.rejected)) {
      throw const FormatException('Unknown proposal state');
    }
    receipts.add(HistoryProposal(kind, _pathField(item['path']), decision));
  }
  final request = ChatRequest(
    workspace: workspace,
    model: null,
    prompt: data['prompt'] as String,
    folder: _pathField(data['folder'], folder: true),
    paths: [for (final p in data['paths'] as List) _pathField(p)!],
  );
  final attempt = data['attempt'] as int;
  request._submission
    ..attempts = attempt
    ..revoked = data['accessRevoked'] == true;
  return ChatTurn._restore(
      request,
      attempt,
      DateTime.tryParse(data['at'] as String? ?? '')?.toLocal(),
      _StoredTurn(
        modelLabel: data['modelLabel'] as String?,
        modelApiId: data['modelApiId'] as String?,
        modelDigest: _digestField(data['modelDigest']),
        identity: _digestField(data['identityDigest']),
        folderDigest: _digestField(data['folderDigest']),
        versions: Map.unmodifiable(versions),
        replay: data['replay'] as bool,
        proposals: List.unmodifiable(receipts),
      ),
    )
    .._messageId = data['messageId'] as String?
    .._paths.addAll((data['appliedPaths'] as List? ?? const []).cast<String>())
    .._moves.addAll((data['moves'] as List? ?? const []).map(_decodeMove))
    .._usage = switch (data['usage']) {
      final List items =>
        items.map(TokenUsage.restore).whereType<TokenUsage>().toList(),
      _ => null,
    }
    .._fileOperation = data['filesChanged'] == true
        ? ChatFileOperation.changed
        : null
    .._state = state == ChatTurnState.pending
        ? ChatTurnState.interrupted
        : state
    .._error = state == ChatTurnState.failed
        ? _errors.entries
                  .where((e) => e.value == data['error'])
                  .firstOrNull
                  ?.key ??
              AppErrorCode.modelRequestFailed
        : null
    .._response = data['response'] as String;
}
