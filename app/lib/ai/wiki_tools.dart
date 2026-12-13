import 'dart:convert';

import '../core/errors/app_error.dart';
import '../wiki/wiki_evidence.dart';
import '../wiki/wiki_store.dart';
import '../wiki/wiki_workspace.dart';
import 'ai_scope.dart';
import 'context_budget.dart';
import 'model_tool_protocol.dart';

typedef WikiSuggestion = ({String choice, String reason});

class WikiProposal {
  WikiProposal(this.scope, Map<String, WikiSuggestion> suggestions)
    : suggestions = Map.unmodifiable(suggestions);
  final String scope;
  final Map<String, WikiSuggestion> suggestions;
  bool applied = false;
}

class WikiTools {
  WikiTools(this.workspace, this.scope, this.documents);
  final WikiWorkspace workspace;
  final String scope;
  final List<AiDocumentSnapshot> documents;
  WikiReview? _review;
  final _choices = <String, WikiSuggestion>{};
  WikiProposal? proposal;
  static const str = {'type': 'string'};
  static const definitions = [
    ModelTool(
      'wiki_merge_prepare',
      'Prepare the authorized Wiki merge locally. Return session and counts.',
      {},
    ),
    ModelTool(
      'wiki_merge_conflicts',
      'Read one conflict with scoped evidence. offset continues an earlier next_offset.',
      {
        'session': str,
        'offset': {'type': 'integer', 'minimum': 0},
      },
      optional: {'offset'},
    ),
    ModelTool(
      'wiki_merge_propose',
      'Queue a suggestion for human review. Omit record, choice and reason to submit the automatic result or remaining conflicts for manual review.',
      {
        'session': str,
        'record': str,
        'choice': {
          'type': 'string',
          'enum': ['ours', 'theirs', 'delete'],
        },
        'reason': str,
      },
      optional: {'record', 'choice', 'reason'},
    ),
  ];
  Future<void> validate() async {
    if (await workspace.authorization() != scope) {
      throw const AppError(AppErrorCode.aiContextChanged);
    }
    await _review?.validate();
  }

  Future<void> close() async => _review?.cancel();
  Map<String, Object?>? _side(WikiRelation? row) {
    if (row == null) return null;
    String short(String v) =>
        contextPage(v, 0, limit: 160)['content'] as String;
    final doc = documents.where((d) => d.path == row.path).firstOrNull;
    final resolved = doc == null ? null : locateWikiEvidence(row, doc.raw);
    final hit = resolved?.paragraph;
    final allowed =
        doc != null &&
        hit != null &&
        hit.start >= doc.start &&
        hit.end <= doc.end;
    return {
      'concept': short(row.concept),
      'facet': short(row.facet),
      'claim': short(row.claim),
      'path': short(row.path),
      'evidence': allowed ? 'located' : 'unavailable',
      'semantic_review_required': true,
      if (allowed) 'excerpt': short(doc.raw.substring(hit.start, hit.end)),
    };
  }

  Future<String> execute(String name, Map<String, dynamic> args) async {
    String result(String status, [Map<String, Object?> body = const {}]) =>
        jsonEncode({'status': status, ...body});
    await validate();
    if (name == 'wiki_merge_prepare') {
      final session = _review ??= await workspace.prepare();
      await validate();
      return result('ok', {
        'session': session.id,
        'automatic': session.plan.automatic.length,
        'conflicts': session.plan.conflicts.length,
      });
    }
    final session = _review;
    if (session == null || session.id != args['session']) {
      return result('stale_session');
    }
    final conflicts = session.plan.conflicts;
    if (name == 'wiki_merge_conflicts') {
      final offset = args['offset'] ?? 0;
      if (offset is! int || offset < 0 || offset > conflicts.length) {
        return result('invalid_arguments');
      }
      if (offset == conflicts.length) return result('ok', {'next_offset': -1});
      final entry = conflicts.entries.elementAt(offset);
      return result('ok', {
        'record': entry.key,
        'base': _side(entry.value.base),
        'ours': _side(entry.value.ours),
        'theirs': _side(entry.value.theirs),
        'next_offset': offset + 1 == conflicts.length ? -1 : offset + 1,
      });
    }
    if (name != 'wiki_merge_propose') return result('tool_not_authorized');
    if (args.length != 1) {
      final id = args['record'],
          choice = args['choice'],
          reason = args['reason'];
      if (id is! String ||
          !conflicts.containsKey(id) ||
          !['ours', 'theirs', 'delete'].contains(choice) ||
          reason is! String ||
          reason.trim().isEmpty ||
          reason.length > 500) {
        return result('invalid_arguments');
      }
      _choices[id] = (choice: choice as String, reason: reason);
    }
    proposal = WikiProposal(scope, _choices);
    return result('queued_for_review', {
      'suggested': _choices.length,
      'conflicts': conflicts.length,
    });
  }
}
