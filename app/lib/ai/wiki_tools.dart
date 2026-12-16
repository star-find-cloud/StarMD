import '../core/errors/app_error.dart';
import '../wiki/wiki_evidence.dart';
import '../wiki/wiki_store.dart';
import '../wiki/wiki_workspace.dart';
import 'ai_scope.dart';
import 'context_budget.dart';

typedef WikiSuggestion = ({String choice, String reason});

class WikiProposal {
  WikiProposal(this.scope, Map<String, WikiSuggestion> suggestions)
    : suggestions = Map.unmodifiable(suggestions);
  final String scope;
  final Map<String, WikiSuggestion> suggestions;
  bool applied = false;
}

class WikiTools {
  WikiTools(this.workspace, this.scope);
  final WikiWorkspace workspace;
  final String scope;
  Future<WikiReview>? _preparing;
  WikiReview? _review;
  final _choices = <String, WikiSuggestion>{};
  WikiProposal? proposal;
  Future<void> validate() async {
    if (await workspace.authorization() != scope) {
      throw const AppError(AppErrorCode.aiContextChanged);
    }
    await _review?.validate();
  }

  Future<void> close() async => _review?.cancel();
  Map<String, Object?>? _side(WikiRelation? row, AiDocumentSnapshot? doc) {
    if (row == null) return null;
    String short(String v) =>
        contextPage(v, 0, limit: 160)['content'] as String;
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

  /// Concurrent calls in the same turn share the same private review and token.
  Future<Map<String, Object?>> prepare() async {
    await validate();
    final WikiReview review;
    try {
      review = _review ?? await (_preparing ??= workspace.prepare());
      _review = review;
    } finally {
      _preparing = null;
    }
    await validate();
    return {
      'status': 'ok',
      'session': review.id,
      'automatic': review.plan.automatic.length,
      'conflicts': review.plan.conflicts.length,
    };
  }

  Future<Map<String, Object?>> conflicts(
    String session,
    int offset,
    Future<AiDocumentSnapshot?> Function(String path) evidence,
  ) async {
    await validate();
    final review = _review;
    if (review == null || review.id != session) {
      return {'status': 'stale_session'};
    }
    final conflicts = review.plan.conflicts;
    if (offset > conflicts.length) return {'status': 'invalid_arguments'};
    if (offset == conflicts.length) return {'status': 'ok', 'next_offset': -1};
    final entry = conflicts.entries.elementAt(offset);
    final conflict = entry.value;
    final documents = <String, AiDocumentSnapshot?>{};
    for (final row in [conflict.base, conflict.ours, conflict.theirs]) {
      if (row != null && !documents.containsKey(row.path)) {
        documents[row.path] = await evidence(row.path);
      }
    }
    await validate();
    for (final doc in documents.values.nonNulls) {
      doc.validateMemory(doc.controller);
    }
    return {
      'status': 'ok',
      'record': entry.key,
      'base': _side(conflict.base, documents[conflict.base?.path]),
      'ours': _side(conflict.ours, documents[conflict.ours?.path]),
      'theirs': _side(conflict.theirs, documents[conflict.theirs?.path]),
      'next_offset': offset + 1 == conflicts.length ? -1 : offset + 1,
    };
  }

  Future<Map<String, Object?>> suggest(Map<String, Object?> args) async {
    await validate();
    final session = _review;
    if (session == null || session.id != args['session']) {
      return {'status': 'stale_session'};
    }
    final conflicts = session.plan.conflicts;
    if (args.length != 1) {
      final id = args['record'],
          choice = args['choice'],
          reason = args['reason'];
      if (id is! String ||
          !conflicts.containsKey(id) ||
          choice is! String ||
          reason is! String ||
          reason.trim().isEmpty) {
        return {'status': 'invalid_arguments'};
      }
      _choices[id] = (choice: choice, reason: reason);
    }
    proposal = WikiProposal(scope, _choices);
    return {
      'status': 'queued_for_review',
      'suggested': _choices.length,
      'conflicts': conflicts.length,
    };
  }
}
