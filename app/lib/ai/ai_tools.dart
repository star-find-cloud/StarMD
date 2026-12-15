import 'dart:convert';
import 'dart:math' as math;

import 'package:flark/flark.dart' show FlarkParseException;
import 'package:flutter/foundation.dart' show visibleForTesting;

import '../core/errors/app_error.dart';
import 'ai_scope.dart';
import 'context_budget.dart';
import 'directory_tools.dart';
import 'heading_index.dart';
import 'wiki_tools.dart';
import 'wiki_source_tools.dart';
import 'model_tool_protocol.dart';

enum AiGitProposalKind { stage, commit }

/// A tool can queue a review. Only the user's action can execute it.
class AiGitProposal {
  AiGitProposal.stage(String path)
    : kind = AiGitProposalKind.stage,
      path = path,
      message = null,
      allowedPaths = List.unmodifiable([path]);
  AiGitProposal.commit(this.message, List<String> paths)
    : kind = AiGitProposalKind.commit,
      path = null,
      allowedPaths = List.unmodifiable(paths);

  final AiGitProposalKind kind;
  final String? path, message;
  final List<String> allowedPaths;
  bool applied = false;
}

class AiTools {
  AiTools(
    this.documents,
    this.git,
    this.gitPaths, {
    this.folderPaths = const {},
    this.canRequestParentAccess = false,
    this.directories,
    this.wiki,
    this.sources,
    this.load,
    this.onMarkdownRead,
    this.requestedTitle,
    this.choice,
    // folderPageBytes is the former name of pageByteBudget.
    int? pageByteBudget,
    int? folderPageBytes,
    this.onUnreadRanges,
    this.folderScanPaths = const {},
  }) : pageByteBudget = pageByteBudget ?? folderPageBytes ?? defaultPageBytes;
  static const defaultPageBytes = 8192;

  static const proposalLimitStatus = 'proposal_limit_exceeded';
  static const batchDeferredStatus = 'page_budget_deferred';
  static const headingScopeHint =
      'Call locate_heading first to resolve the target heading before propose_markdown_edit.';

  /// Tools that answer from the captured Git state.
  static const gitTools = {'git_status', 'git_diff', 'git_stage', 'git_commit'};

  /// Smallest page worth a round trip once little window remains.
  static const minPageBytes = 2048;

  /// Smallest page allocated to one read inside a wide multi-file batch.
  static const minBatchPageBytes = 256;
  final List<AiDocumentSnapshot> documents;
  final Map<String, Object>? git;
  final List<String> gitPaths;
  final WikiTools? wiki;
  final WikiSourceTools? sources;
  final Set<String> folderPaths;
  final DirectoryTools? directories;
  final Future<AiDocumentSnapshot> Function(String path)? load;
  final void Function(String callId)? onMarkdownRead;
  final String? requestedTitle;
  final ({String path, HeadingCandidate heading})? choice;

  /// Wire bytes allowed for one page of every authorized read. A folder scan,
  /// an explicit edit and a directly attached document all use it. Only
  /// whole-document tracking is limited to [folderScanPaths]. The owner may
  /// lower it between rounds as the context fills.
  int pageByteBudget;
  final Set<String> folderScanPaths;
  final void Function(Map<String, List<(int, int)>>)? onUnreadRanges;
  // A read from offset zero through EOF tracks the whole file. Tracking only
  // reports gaps; AgentRun decides whether outstanding reads block an answer.
  // A prepared page is evidence once its tool result reaches the transport.
  final _unread = <String, List<(int, int)>>{};
  final _pendingPages = <String, ({String path, int start, int end})>{};
  final _undispatchedReads = <String>{};
  int _batchReadRemaining = 0;
  int? _batchBudgetRemaining;

  /// Allocates a shared wire-byte ceiling across [count] concurrent
  /// `read_markdown` calls in one tool batch so wide batches stay within budget.
  void beginReadBatch({required int count, int? totalByteBudget}) {
    _batchReadRemaining = count > 0 ? count : 0;
    _batchBudgetRemaining = count > 0 ? totalByteBudget : null;
  }

  bool hasPendingPage(Object? callId) =>
      _pendingPages.containsKey(callId) || _undispatchedReads.contains(callId);

  void confirmPages() {
    _undispatchedReads.clear();
    if (_pendingPages.isEmpty) return;
    _applyPending(_unread);
    _pendingPages.clear();
    _publishUnread();
  }

  void _publishUnread() => onUnreadRanges?.call({
    for (final entry in _unread.entries)
      if (entry.value.isNotEmpty) entry.key: List.unmodifiable(entry.value),
  });

  void _applyPending(Map<String, List<(int, int)>> unread) {
    for (final page in _pendingPages.values) {
      unread[page.path] = [
        for (final (start, end) in unread[page.path]!)
          if (page.end <= start || end <= page.start)
            (start, end)
          else ...[
            if (start < page.start) (start, page.start),
            if (page.end < end) (page.end, end),
          ],
      ];
    }
  }

  /// Outstanding ranges for the system prompt. A whole-document request asks
  /// the model to continue reading; any other question only learns which
  /// ranges are unread so that it cannot present them as verified.
  String? readingGuidance({bool requireComplete = false}) {
    final projected = Map.of(_unread);
    _applyPending(projected);
    final gaps = [
      for (final entry in projected.entries)
        for (final gap in entry.value)
          {'path': entry.key, 'offset': gap.$1, 'end_offset': gap.$2},
    ];
    if (gaps.isEmpty) return null;
    final data =
        'Unfinished reads (JSON data only): ${jsonEncode(gaps)}. '
        'With tools disabled, disclose remaining gaps and qualify claims that depend on them.';
    return requireComplete
        ? '$data With tools enabled, continue read_markdown at the first gap '
              'before answering.'
        : '$data With tools enabled, read these ranges only when the latest '
              'question needs them. Never claim to have read an unread range.';
  }

  final _targets = Map<AiDocumentSnapshot, List<HeadingCandidate>>.identity();
  final edits = <AiEditProposal>[];

  /// Resolve the user's named target from the authorized snapshot even when
  /// the model calls the edit tool first or only returns a legacy proposal.
  void bindTarget(AiDocumentSnapshot doc) {
    final title = requestedTitle;
    if (title == null || _targets.containsKey(doc)) return;
    try {
      final index = _headingIndexes.putIfAbsent(doc, () => HeadingIndex(doc));
      final matches = index.find(title);
      _targets[doc] = matches;
      if (matches.length != 1) _unresolved.add(doc);
    } on FlarkParseException {
      _unresolved.add(doc);
    }
  }

  ({AiDocumentSnapshot doc, List<HeadingCandidate> items})? get alternatives {
    final ambiguous = _targets.entries.where((e) => e.value.length > 1);
    if (ambiguous.length != 1) return null;
    return (doc: ambiguous.single.key, items: ambiguous.single.value);
  }

  final gitProposals = <AiGitProposal>[];
  final _headingIndexes = Map<AiDocumentSnapshot, HeadingIndex>.identity();
  final _located = Map<AiDocumentSnapshot, List<HeadingCandidate>>.identity();
  final _unresolved = Set<AiDocumentSnapshot>.identity();

  bool get hasUnresolvedHeading => _unresolved.isNotEmpty;

  @visibleForTesting
  int get cachedHeadingIndexes => _headingIndexes.length;

  /// Frees title metadata when the request ends. Proposal guards stay
  /// available for filtering the response's structured and legacy edits.
  void releaseHeadingIndexes() => _headingIndexes.clear();

  /// Validates every replacement against the request's successful locates.
  bool allowsHeadingEdit(AiEditProposal proposal) {
    final doc = proposal.snapshot;
    if (_unresolved.contains(doc)) return false;
    final bound = choice;
    if (bound != null && doc.path != bound.path) return false;
    final required = bound?.heading ?? _targets[doc]?.singleOrNull;
    if (required != null &&
        !proposal.edits.every(
          (edit) =>
              edit.start >= doc.start + required.start &&
              edit.end <= doc.start + required.end,
        )) {
      return false;
    }
    final sections = _located[doc];
    // A heading the user named, or a confirmed choice, has to be resolved
    // before an edit. A request that does not name one is an ordinary edit.
    if (required == null && requestedTitle != null && sections == null) {
      return false;
    }
    return sections == null ||
        proposal.edits.every(
          (edit) => sections.any(
            (section) =>
                edit.start >= doc.start + section.start &&
                edit.end <= doc.start + section.end,
          ),
        );
  }

  /// Where an old_text has to be unique for [doc]: UTF-16 ranges relative to
  /// the authorized text. They are the confirmed choice or the uniquely named
  /// heading, cut down to the sections located in this request. Null means no
  /// heading was resolved, so the whole authorized text is searched.
  List<({int start, int end})>? _editScope(AiDocumentSnapshot doc) {
    final bound = choice;
    final required = bound?.heading ?? _targets[doc]?.singleOrNull;
    final sections = _located[doc];
    if (required == null) {
      return sections
          ?.map((section) => (start: section.start, end: section.end))
          .toList();
    }
    final ranges = [
      for (final section in [...?sections, required])
        if (required.start < section.end && section.start < required.end)
          (
            start: math.max(required.start, section.start),
            end: math.min(required.end, section.end),
          ),
    ];
    // Nothing is inside both, so the containment check rejects the proposal.
    return ranges.isEmpty ? null : ranges;
  }

  static const _string = {'type': 'string'};
  final bool canRequestParentAccess;
  String? _parentAccessReason;
  String? get parentAccessReason => _parentAccessReason;

  static const _parentAccess = ModelTool(
    'request_parent_access',
    'Ask the user to grant this chat access to the immediate parent folder and its subfolders. '
        'Give a brief plain-text reason in the user’s language naming the needed resource. '
        'This ends the turn immediately. Only the user can grant access for future messages.',
    {'reason': _string},
  );
  static const _read = ModelTool(
    'read_markdown',
    'Read one page of an attached or folder-authorized file. offset and end_offset are UTF-16 indices; end_offset is exclusive and optional.',
    {
      'path': _string,
      'offset': {'type': 'integer', 'minimum': 0},
      'end_offset': {'type': 'integer', 'minimum': 0},
    },
    optional: {'offset', 'end_offset'},
  );
  static const _locate = ModelTool(
    'locate_heading',
    'Locate an exact title. Narrow by confirmed parent_path or line.',
    {
      'path': _string,
      'title': {'type': 'string', 'minLength': 1, 'maxLength': 512},
      'cursor': {'type': 'integer', 'minimum': 0},
      'parent_path': {'type': 'array', 'items': _string, 'maxItems': 5},
      'line': {'type': 'integer', 'minimum': 1},
    },
    optional: {'cursor', 'parent_path', 'line'},
  );
  static const _edit = ModelTool(
    'propose_markdown_edit',
    'Propose exact replacements. A file takes at most '
        '${AiEditProposal.maxEditsPerFile} replacements and '
        '${AiEditProposal.maxProposalBytes ~/ 1024} KiB of old and new text in one call; '
        'send a large change in several calls.',
    {
      'path': _string,
      'edits': {
        'type': 'array',
        'minItems': 1,
        'maxItems': AiEditProposal.maxEditsPerFile,
        'items': {
          'type': 'object',
          'properties': {'old_text': _string, 'new_text': _string},
          'required': ['old_text', 'new_text'],
          'additionalProperties': false,
        },
      },
    },
  );
  static const _status = ModelTool(
    'git_status',
    'List staged and unstaged changes in authorized whole-file attachments.',
    {},
  );
  static const _diff = ModelTool(
    'git_diff',
    'Read a diff page. section is index or worktree; pass offset with section to continue that section.',
    {
      'section': {
        'type': 'string',
        'enum': ['index', 'worktree'],
      },
      'offset': {'type': 'integer', 'minimum': 0},
    },
    optional: {'section', 'offset'},
  );
  static const _stage = ModelTool(
    'git_stage',
    'Queue a saved attachment for the user to review and stage.',
    {'path': _string},
  );
  static const _commit = ModelTool(
    'git_commit',
    'Queue a local commit of the staged changes for the user to review.',
    {'message': _string},
  );

  List<ModelTool> get definitions => [
    if (canRequestParentAccess) _parentAccess,
    ...?directories?.available,
    if (documents.isNotEmpty || folderPaths.isNotEmpty) ...[
      _read,
      _locate,
      _edit,
    ],
    if (sources != null) ...WikiSourceTools.definitions,
    if (wiki != null) ...WikiTools.definitions,
    if (git != null && !gitRetired) ...[_status, _diff, _stage, _commit],
  ];

  bool _gitRetired = false;
  bool get gitRetired => _gitRetired;

  /// A worktree write cannot grant read access to the new paths, or to
  /// replacement files subsequently placed at the old paths.
  void retireDirectory(String path) =>
      retirePaths((file) => file.startsWith('$path/'));

  void retirePaths(bool Function(String) affected) {
    folderPaths.removeWhere(affected);
    documents.removeWhere((doc) => affected(doc.path));
    edits.removeWhere((edit) => affected(edit.snapshot.path));
    _targets.removeWhere((doc, _) => affected(doc.path));
    _unresolved.removeWhere((doc) => affected(doc.path));
    _pendingPages.removeWhere((_, page) => affected(page.path));
    _unread.removeWhere((file, _) => affected(file));
    _publishUnread();
    sources?.retirePaths(affected);
    if (git != null && gitPaths.any(affected)) {
      _gitRetired = true;
      gitProposals.removeWhere(
        (proposal) => proposal.allowedPaths.any(affected),
      );
    }
  }

  /// Folder files are captured on first use, then shared with edit review.
  Future<String> execute(ModelToolCall call) async {
    String result(String status, [Map<String, Object> value = const {}]) =>
        jsonEncode({'status': status, ...value});
    final tool = definitions
        .where((tool) => tool.name == call.name)
        .firstOrNull;
    if (tool == null) return result('tool_not_authorized');
    try {
      final args = jsonDecode(call.arguments) as Map<String, dynamic>;
      if (!tool.properties.keys
              .where((k) => !tool.optional.contains(k))
              .every(args.containsKey) ||
          !args.keys.every(tool.properties.containsKey)) {
        return result('invalid_arguments');
      }
      if (directories?.available.any((t) => t.name == call.name) == true) {
        final queued = edits.length + gitProposals.length;
        final response = await directories!.execute(call.name, args);
        final removed = queued - edits.length - gitProposals.length;
        if (removed <= 0) return response;
        return jsonEncode({
          ...jsonDecode(response) as Map<String, dynamic>,
          'invalidated_proposals': removed,
        });
      }
      if (WikiSourceTools.definitions.any((t) => t.name == call.name)) {
        return await sources!.execute(call.name, args);
      }
      if (call.name.startsWith('wiki_merge_')) {
        return await wiki!.execute(call.name, args);
      }
      switch (call.name) {
        case 'request_parent_access':
          final reason = args['reason'];
          if (reason is! String || reason.trim().isEmpty) {
            return result('invalid_arguments');
          }
          _parentAccessReason = reason.trim();
          return result('awaiting_user_consent');
        case 'read_markdown':
        case 'locate_heading':
        case 'propose_markdown_edit':
          final path = args['path'] as String;
          var doc = documents.where((doc) => doc.path == path).firstOrNull;
          if (doc == null && folderPaths.contains(path)) {
            doc = await load!(path);
            documents.add(doc);
            bindTarget(doc);
          }
          if (doc == null) return result('path_not_authorized');
          doc.validateMemory(doc.controller);
          if (call.name == 'locate_heading') {
            return jsonEncode(_locateHeading(doc, args));
          }
          if (call.name == 'read_markdown') {
            final offset = args['offset'] as int? ?? 0;
            final end = args['end_offset'] as int?;
            var budget = pageByteBudget;
            final batched =
                _batchReadRemaining > 0 && _batchBudgetRemaining != null;
            if (batched) {
              final slots = _batchReadRemaining--;
              final remaining = _batchBudgetRemaining!;
              if (remaining < minBatchPageBytes) {
                return result(batchDeferredStatus, {
                  'path': path,
                  'offset_utf16': offset,
                  'hint': 'Shared context budget for this batch is full. Continue reading this range in the next turn.',
                });
              }
              final share = remaining ~/ slots;
              budget = math.min(budget, math.max(minBatchPageBytes, share));
            }
            // A prior locate_heading never shrinks later pages. An explicit
            // end_offset bounds the page inside _readPage.
            final scan = folderScanPaths.contains(path);
            final page = _readPage(
              doc.content,
              offset,
              end,
              byteBudget: budget,
            );
            if (batched) {
              var consumed = utf8
                  .encode(jsonEncode(jsonEncode(page['content'])))
                  .length;
              if (page.containsKey('following_context')) {
                consumed += utf8
                    .encode(jsonEncode(jsonEncode(page['following_context'])))
                    .length;
              }
              _batchBudgetRemaining = math.max(
                0,
                _batchBudgetRemaining! - consumed,
              );
            }
            if (scan &&
                offset == 0 &&
                (end == null || end == doc.content.length) &&
                doc.content.isNotEmpty &&
                !_unread.containsKey(path)) {
              _unread[path] = [(0, doc.content.length)];
              _publishUnread();
            }
            if (_unread[path]?.isNotEmpty == true) {
              _pendingPages[call.id] = (
                path: path,
                start: offset,
                end: offset + (page['content'] as String).length,
              );
            }
            _undispatchedReads.add(call.id);
            final output = result('ok', {...doc.contextMetadata(), ...page});
            onMarkdownRead?.call(call.id);
            return output;
          }
          final changes = args['edits'] as List;
          if (changes.isEmpty) return result('invalid_arguments');
          if (changes.length > AiEditProposal.maxEditsPerFile) {
            return result(proposalLimitStatus, {
              'hint': AiEditProposal.limitHint,
            });
          }
          final proposal = AiEditProposal.validateEdits(
            [
              for (final edit in changes)
                if (edit is Map &&
                    edit.length == 2 &&
                    edit.containsKey('old_text') &&
                    edit.containsKey('new_text'))
                  {'path': path, ...edit}
                else
                  throw const FormatException(),
            ],
            [doc],
            scopedRanges: {path: ?_editScope(doc)},
          ).single;
          if (!allowsHeadingEdit(proposal)) {
            return result('heading_scope_unresolved', {
              'hint': headingScopeHint,
            });
          }
          return result(
            proposal.queueInto(edits)
                ? 'queued_for_review'
                : 'proposal_already_queued',
          );
        case 'git_status':
          return result('ok', {
            'staged': (git!['index'] as Map)['paths'] as List,
            'unstaged': (git!['worktree'] as Map)['paths'] as List,
          });
        case 'git_diff':
          final section = args['section'];
          if (section != null && !git!.containsKey(section) ||
              section == null && args.containsKey('offset')) {
            return result('invalid_arguments');
          }
          return result('ok', {
            for (final entry in git!.entries)
              if (section == null || entry.key == section)
                entry.key: diffPage(
                  entry.value as Map,
                  args['offset'] as int? ?? 0,
                ),
          });
        case 'git_stage':
          final path = args['path'] as String;
          if (!gitPaths.contains(path)) return result('path_not_authorized');
          if (gitProposals.any((action) => action.path == path)) {
            return result('proposal_already_queued');
          }
          if (documents.singleWhere((d) => d.path == path).dirty ||
              edits.any((e) => e.snapshot.path == path)) {
            return result('save_document_first');
          }
          if (!((git!['worktree'] as Map)['paths'] as List).contains(path)) {
            return result('no_unstaged_change');
          }
          gitProposals.add(AiGitProposal.stage(path));
          return result('queued_for_review');
        case 'git_commit':
          final message = (args['message'] as String).trim();
          if (message.isEmpty ||
              message.length > 4000 ||
              message.contains('\u0000')) {
            return result('invalid_arguments');
          }
          if (gitProposals.any(
            (action) => action.kind == AiGitProposalKind.commit,
          )) {
            return result('proposal_already_queued');
          }
          gitProposals.add(AiGitProposal.commit(message, gitPaths));
          return result('queued_for_review');
        default:
          return result('tool_not_authorized');
      }
    } on AiProposalLimitExceeded {
      return result(proposalLimitStatus, {'hint': AiEditProposal.limitHint});
    } on AiProposalOutOfScope {
      return result('heading_scope_unresolved', {'hint': headingScopeHint});
    } on AppError catch (e) {
      if (e.code != AppErrorCode.aiProposalInvalid) rethrow;
      return result('invalid_proposal');
    } on FormatException {
      return result('invalid_arguments');
    } on TypeError {
      return result('invalid_arguments');
    }
  }

  Map<String, Object> _locateHeading(
    AiDocumentSnapshot doc,
    Map<String, dynamic> args,
  ) {
    final title = args['title'] as String;
    final cursor = args['cursor'] as int? ?? 0;
    final line = args['line'] as int?;
    final parent = (args['parent_path'] as List?)?.cast<String>();
    if (title.trim().isEmpty ||
        title.length > HeadingIndex.maxTitleLength ||
        cursor < 0 ||
        (line != null && line < 1) ||
        (parent != null &&
            (parent.length > 5 ||
                parent.any(
                  (title) =>
                      title.trim().isEmpty ||
                      title.length > HeadingIndex.maxTitleLength,
                )))) {
      throw const FormatException();
    }
    final HeadingIndex index;
    try {
      index = _headingIndexes.putIfAbsent(doc, () => HeadingIndex(doc));
    } on FlarkParseException {
      _unresolved.add(doc);
      return {'status': 'heading_index_unavailable', 'body_read': false};
    }
    final all = index.find(title);
    if (all.length > 1 && choice == null && parent == null && line == null) {
      _targets.putIfAbsent(doc, () => all);
    }
    final bound = choice;
    final selected =
        bound != null &&
        bound.path == doc.path &&
        all.any((h) => h.start == bound.heading.start);
    final matches = line == null && parent == null
        ? (selected ? [bound.heading] : all)
        : all.where((heading) {
            if (line != null && heading.line != line) return false;
            if (parent == null) return true;
            if (parent.length != heading.parents.length) return false;
            return parent.indexed.every(
              (item) =>
                  HeadingIndex.normalize(item.$2) ==
                  HeadingIndex.normalize(heading.parents[item.$1]),
            );
          }).toList();
    if (cursor > matches.length || (cursor != 0 && cursor == matches.length)) {
      throw const FormatException();
    }
    if (matches.length == 1) {
      final located = _located.putIfAbsent(doc, () => []);
      if (!located.contains(matches.single)) located.add(matches.single);
    } else {
      _unresolved.add(doc);
    }
    final end = math.min(cursor + 5, matches.length);
    return {
      'status': switch (matches.length) {
        0 => 'heading_not_found',
        1 => 'ok',
        _ => 'heading_ambiguous',
      },
      ...doc.contextMetadata(),
      'body_read': false,
      'total_matches': matches.length,
      'next_cursor': end < matches.length ? end : -1,
      'candidates': [for (var i = cursor; i < end; i++) matches[i].toJson()],
    };
  }
}

Map<String, Object> _readPage(
  String text,
  int offset,
  int? endOffset, {
  int? byteBudget,
}) {
  const fallbackUnits = 2048;
  final end = endOffset ?? text.length;
  if (end < offset || end > text.length) throw const FormatException();
  // Validate the caller's requested end even when the first page stops early.
  if (endOffset != null) contextPage(text, end, limit: 0);
  // A byte budget sets the first guess; the loop below finds the real size.
  var limit = math.min(end - offset, byteBudget ?? fallbackUnits);
  var page = contextPage(text, offset, limit: limit);
  if (byteBudget != null) {
    // The page JSON is itself serialized as a string in the wire payload.
    while (limit > 2) {
      final size = utf8.encode(jsonEncode(jsonEncode(page['content']))).length;
      if (size <= byteBudget) break;
      limit = math.max(2, limit * byteBudget ~/ size);
      page = contextPage(text, offset, limit: limit);
    }
  }
  final next = page['next_offset_utf16'] as int;
  if (endOffset != null) page['read_end_offset_utf16'] = end;
  if (next == end) page['next_offset_utf16'] = -1;
  if (endOffset != null && next >= 0 && next < end) {
    // Look ahead so exact markers split across pages can be matched using
    // the page tail. Cursor and body coverage still refer to content alone.
    page['following_context'] = contextPage(
      text,
      next,
      limit: math.min(64, end - next),
    )['content']!;
  }
  return page;
}

Map<String, Object> diffPage(Map section, int offset, {int limit = 2048}) {
  final page = contextPage(section['diff'] as String, offset, limit: limit);
  final diff = page.remove('content')!;
  return {'paths': section['paths'] as List, ...page, 'diff': diff};
}
