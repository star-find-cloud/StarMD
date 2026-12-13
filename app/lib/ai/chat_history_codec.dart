part of 'chat_session.dart';

enum HistoryProposalKind {
  markdown('markdown'),
  git('git'),
  wiki('wiki');

  const HistoryProposalKind(this.wire);
  final String wire;
}

String _reviewStatus(AiEditProposalState state) => switch (state) {
  AiEditProposalState.pending => 'edit proposed',
  AiEditProposalState.applied => 'edit applied to draft',
  AiEditProposalState.rejected => 'edit rejected',
};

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
  final model = request.modelOrNull;
  final reply = turn.reply;
  final stored = turn._stored;
  final versions =
      stored?.versions ?? reply?.versions ?? const <String, String>{};
  final restoredStates = {
    for (final edit in turn._restoredProposals) edit.snapshot.path: edit.state,
  };
  final proposals = stored != null
      ? [
          for (final item in stored.proposals)
            item.kind == HistoryProposalKind.markdown &&
                    item.path != null &&
                    restoredStates.containsKey(item.path)
                ? HistoryProposal(
                    item.kind,
                    item.path,
                    restoredStates[item.path]!,
                  )
                : item,
        ]
      : [
          for (final edit in reply?.proposals ?? <AiEditProposal>[])
            HistoryProposal(
              HistoryProposalKind.markdown,
              edit.snapshot.path,
              edit.state,
            ),
          for (final edit in reply?.gitProposals ?? <AiGitProposal>[])
            HistoryProposal(
              HistoryProposalKind.git,
              edit.path,
              _binaryState(edit.applied),
            ),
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
          !request.includeGit &&
          request.wikiScope == null &&
          request.selections.isEmpty &&
          reply?.reselectHeading != true &&
          reply?.headingChoices == null &&
          request.historyIdentity != null &&
          (request.paths.isEmpty && request.folder == null ||
              versions.isNotEmpty ||
              ConversationNote.from(request) != null) &&
          versions.values.every(_validVersion.hasMatch));
  return {
    'prompt': request.prompt,
    'response': turn.response,
    'state': _states[turn.state],
    'at': turn.startedAt?.toUtc().toIso8601String(),
    if (turn.state == ChatTurnState.failed)
      'error': _errors[turn.error] ?? 'request_failed',
    'attempt': turn.attempt,
    'folder': request.folder,
    'paths': request.paths,
    'modelLabel': turn.displayModelName,
    'modelApiId': turn.displayModelApiId,
    'modelDigest':
        stored?.modelDigest ?? (model == null ? null : _modelDigest(model)),
    'identityDigest':
        stored?.identity ??
        (request.historyIdentity == null
            ? null
            : _historyDigest(request.historyIdentity!)),
    'folderDigest':
        stored?.folderDigest ??
        (request.folder == null ? null : request._folderFingerprint),
    'replay': replay && !request._submission.revoked,
    'versions': {
      for (final v in versions.entries)
        if (_validVersion.hasMatch(v.value)) v.key: v.value,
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
  request._submission.attempts = attempt;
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
