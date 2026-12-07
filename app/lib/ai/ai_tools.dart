import 'context_budget.dart';

import 'dart:convert';

import '../core/errors/app_error.dart';
import 'ai_scope.dart';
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
    this.wiki,
    this.sources,
    this.load,
    this.onMarkdownRead,
  });
  final List<AiDocumentSnapshot> documents;
  final Map<String, Object>? git;
  final List<String> gitPaths;
  final WikiTools? wiki;
  final WikiSourceTools? sources;
  final Set<String> folderPaths;
  final Future<AiDocumentSnapshot> Function(String path)? load;
  final void Function(String callId)? onMarkdownRead;
  final edits = <AiEditProposal>[];
  final gitProposals = <AiGitProposal>[];

  static const _string = {'type': 'string'};
  static const _read = ModelTool(
    'read_markdown',
    'Read an attached Markdown range or a Markdown path listed in workspace_folder.files.',
    {
      'path': _string,
      'offset': {'type': 'integer', 'minimum': 0},
    },
    optional: {'offset'},
  );
  static const _edit = ModelTool(
    'propose_markdown_edit',
    'Queue exact replacements in an authorized Markdown file or range for review. Does not save or modify it immediately.',
    {
      'path': _string,
      'edits': {
        'type': 'array',
        'minItems': 1,
        'maxItems': 8,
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
    'Read staged and unstaged diffs. Continue from next_offset_utf16 in the same section.',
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
    'Queue a saved whole-file attachment for the user to review and stage.',
    {'path': _string},
  );
  static const _commit = ModelTool(
    'git_commit',
    'Queue a local commit for the user to review. The app allows only staged changes to authorized whole-file attachments.',
    {'message': _string},
  );

  List<ModelTool> get definitions => [
    if (documents.isNotEmpty || folderPaths.isNotEmpty) ...[_read, _edit],
    if (sources != null) ...WikiSourceTools.definitions,
    if (wiki != null) ...WikiTools.definitions,
    if (git != null) ...[_status, _diff, _stage, _commit],
  ];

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
      if (WikiSourceTools.definitions.any((t) => t.name == call.name))
        return await sources!.execute(call.name, args);
      if (call.name.startsWith('wiki_merge_')) {
        return await wiki!.execute(call.name, args);
      }
      switch (call.name) {
        case 'read_markdown':
        case 'propose_markdown_edit':
          final path = args['path'] as String;
          var doc = documents.where((doc) => doc.path == path).firstOrNull;
          if (doc == null && folderPaths.contains(path)) {
            doc = await load!(path);
            documents.add(doc);
          }
          if (doc == null) return result('path_not_authorized');
          if (call.name == 'read_markdown') {
            final output = result('ok', {
              ...doc.toContext(),
              ...contextPage(doc.content, args['offset'] as int? ?? 0),
            });
            onMarkdownRead?.call(call.id);
            return output;
          }
          if (edits.any((edit) => edit.snapshot.path == path)) {
            return result('proposal_already_queued');
          }
          final changes = args['edits'] as List;
          if (changes.isEmpty || changes.length > 8) {
            return result('invalid_arguments');
          }
          edits.add(
            AiEditProposal.validateEdits(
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
            ).single,
          );
          return result('queued_for_review');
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
    } on AppError catch (e) {
      if (e.code != AppErrorCode.aiProposalInvalid) rethrow;
      return result('invalid_proposal');
    } on FormatException {
      return result('invalid_arguments');
    } on TypeError {
      return result('invalid_arguments');
    }
  }
}

Map<String, Object> diffPage(Map section, int offset, {int limit = 2048}) {
  final page = contextPage(section['diff'] as String, offset, limit: limit);
  final diff = page.remove('content')!;
  return {'paths': section['paths'] as List, ...page, 'diff': diff};
}
