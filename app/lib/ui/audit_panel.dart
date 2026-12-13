import 'dart:math';

import 'package:flutter/material.dart';

import '../ai/chat_session.dart';
import '../ai/debug_usage.dart';
import '../ai/reference_audit.dart';
import '../ai/semantic_audit.dart';
import '../core/errors/app_error.dart';
import '../l10n/audit_strings.dart';
import '../l10n/strings.dart';
import 'prototype_widgets.dart';

typedef AuditConfirmation = ({bool confirmed, bool autoContinue});

/// Confirms one read-only check and its first segment before dispatch.
Future<AuditConfirmation> confirmAudit(
  BuildContext context,
  ChatRequest request, {
  required bool local,
}) async {
  final s = _strings(context);
  if (request.paths.length != 1) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(s.auditChooseOne)));
    return (confirmed: false, autoContinue: false);
  }
  var autoContinue = request.audit?.autoContinue ?? false;
  final result = await showActionPanel<AuditConfirmation>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: Text(local ? s.auditLocal : s.auditSemantic),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            Text(_scope(context, s, request)),
            if (local)
              Text(s.auditLocalCost)
            else ...[
              ..._modelBudget(context, s, request),
              CheckboxListTile(
                key: const ValueKey('audit-auto-continue-checkbox'),
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                dense: true,
                value: autoContinue,
                title: Text(s.auditAutoContinueOption),
                onChanged: (value) =>
                    setState(() => autoContinue = value ?? false),
              ),
              if (autoContinue) Text(s.auditAutoContinueCost),
            ],
            Text(local ? s.auditSession : s.auditSemanticSession),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () =>
                Navigator.pop(context, (confirmed: false, autoContinue: false)),
            child: Text(s.get('cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, (
              confirmed: true,
              autoContinue: !local && autoContinue,
            )),
            child: Text(s.auditStart),
          ),
        ],
      ),
    ),
  );
  return result ?? (confirmed: false, autoContinue: false);
}

class AuditPanel extends StatelessWidget {
  const AuditPanel({
    super.key,
    required this.turn,
    required this.valid,
    this.onContinue,
    this.onAutoContinue,
  });

  final ChatTurn turn;
  final bool valid;
  final VoidCallback? onContinue;
  final VoidCallback? onAutoContinue;

  @override
  Widget build(BuildContext context) {
    final s = _strings(context);
    final request = turn.request;
    final audit = request.audit!;
    final local = audit.references;
    final semantic = audit.semantic;
    final active = turn.state == ChatTurnState.pending;
    final expired = !valid || audit.invalid;
    final allRead = local?.allRead ?? semantic?.allRead ?? false;
    final exhausted = local?.exhausted ?? semantic?.exhausted ?? false;
    final total = local?.totalUnits ?? semantic?.totalUnits;
    final next = local?.nextOffset ?? semantic?.nextOffset ?? 0;
    final covered = local?.coveredUnits ?? next;
    final path = request.paths.single;
    final selected = request.selections.containsKey(path);
    final pending = local?.pendingCount ?? semantic?.pending.length ?? 0;
    final summary = semantic?.summary ?? semantic?.provisional;
    final number = MaterialLocalizations.of(context).formatDecimal;
    final nextEnd = expired ? next : semantic?.nextEnd ?? next;
    final status = switch ((expired, active, audit.complete, allRead)) {
      (true, _, _, _) => s.auditInvalid,
      (_, true, _, true) => s.auditSummarizing,
      (_, true, _, _) => s.auditReading,
      (_, _, _, true) when semantic?.provisional != null => s.auditReadPending,
      (_, _, true, _) when semantic != null => s.auditReadWithReport,
      (_, _, true, _) => s.auditComplete,
      (_, _, _, true) => s.auditSummaryIncomplete,
      _ => s.auditIncomplete,
    };

    return Material(
      type: MaterialType.transparency,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 6,
        children: [
          Text(
            audit.local ? s.auditLocal : s.auditSemantic,
            style: Theme.of(context).textTheme.titleSmall,
          ),
          Text(_scope(context, s, request)),
          // ChatPage shows the specific size error. Preflight never created
          // progress that could expire, even though continuation is blocked.
          if (turn.error != AppErrorCode.aiEditorLimit) Text(status),
          if (!expired) ...[
            if (active) const LinearProgressIndicator(),
            if (active && nextEnd > next)
              Text(s.auditCurrent(s.auditRange(number(next), number(nextEnd))))
            else if (active && !allRead)
              Text(s.auditCurrentStart(number(next))),
            if (turn.state == ChatTurnState.cancelled) Text(s.auditStopped),
            if (turn.state == ChatTurnState.failed) Text(s.auditFailed),
            if (DebugUsage.active != null && semantic?.rejection != null)
              Text(
                'Debug · ${semantic!.rejection!.name} · UTF-16 ${semantic.responseUnits ?? 0}',
              ),
            if (!active && audit.stalled) Text(s.auditStalled),
            if (!active && exhausted) Text(s.auditLimit),
            if (total != null)
              Text(s.auditCoverage(number(covered), number(total))),
            if (local != null && pending > 0)
              Text(s.auditPending(number(pending))),
            if (!audit.complete && !active && !allRead && audit.canContinue)
              Text(
                covered == 0 ? s.auditNoCoverage : s.auditNext(number(next)),
              ),
            if (total != null)
              _AuditScope(
                selected: selected,
                local: local,
                semanticEnd: next,
                total: total,
              ),
            if (audit.local) Text(s.auditLocalSyntax),
            if (local != null && audit.complete)
              _PagedAuditReport(
                count: local.findings.length,
                item: (index) {
                  final finding = local.findings[index];
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    spacing: 2,
                    children: [
                      SelectableText(
                        s.auditFindingSource(
                          number(finding.line),
                          finding.target,
                          selected: selected,
                        ),
                      ),
                      Text(
                        s.auditFindingResult(
                          finding.status,
                          selected: selected,
                        ),
                      ),
                    ],
                  );
                },
                empty: s.auditNoFindings,
              ),
            if (summary != null)
              _PagedAuditReport(
                title: s.auditConclusions,
                count: 1,
                item: (_) => SelectableText(summary),
              ),
            if (semantic != null && semantic.facts.isNotEmpty)
              _PagedAuditReport(
                title: allRead ? s.auditEvidence : s.auditObservations,
                count: semantic.facts.length,
                item: (index) => SelectableText(semantic.facts[index]),
              ),
            if (semantic != null && semantic.pending.isNotEmpty)
              ..._questions(context, s, semantic),
          ],
          if (audit.local)
            Text(s.auditLocalCost)
          else
            ..._modelBudget(
              context,
              s,
              request,
              semantic: semantic,
              showCost: !active && !expired && audit.canContinue,
            ),
          if (!expired && !audit.complete)
            Text(audit.local ? s.auditSession : s.auditSemanticSession),
          if (!active && !expired && audit.canContinue && onContinue != null)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                OutlinedButton(
                  onPressed: onContinue,
                  child: Text(
                    allRead
                        ? (audit.local
                              ? s.auditRetrySummary
                              : s.auditRetryPaidSummary)
                        : audit.local
                        ? s.auditContinue
                        : turn.state == ChatTurnState.failed
                        ? s.auditRetryPaidSection
                        : s.auditContinuePaid,
                  ),
                ),
                if (!audit.local && !allRead && onAutoContinue != null)
                  FilledButton.tonal(
                    key: const ValueKey('audit-auto-continue-btn'),
                    onPressed: onAutoContinue,
                    child: Text(s.auditAutoContinuePaid),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}

class _AuditScope extends StatelessWidget {
  const _AuditScope({
    required this.selected,
    required this.local,
    required this.semanticEnd,
    required this.total,
  });

  final bool selected;
  final ReferenceAudit? local;
  final int semanticEnd, total;

  @override
  Widget build(BuildContext context) {
    final s = _strings(context);
    final number = MaterialLocalizations.of(context).formatDecimal;
    final covered =
        local?.covered ?? [if (semanticEnd > 0) (start: 0, end: semanticEnd)];
    final gaps =
        local?.gaps ??
        [if (semanticEnd < total) (start: semanticEnd, end: total)];
    String label(AuditRange range) =>
        s.auditRange(number(range.start), number(range.end));
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: Text(s.auditViewScope),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      expandedAlignment: Alignment.centerLeft,
      children: [
        Text(selected ? s.auditSelectedOffsets : s.auditDocumentOffsets),
        for (final read in covered) Text(s.auditRead(label(read))),
        for (final gap in gaps) Text(s.auditUnread(label(gap))),
      ],
    );
  }
}

Iterable<Widget> _questions(
  BuildContext context,
  Strings s,
  SemanticAudit task,
) sync* {
  final number = MaterialLocalizations.of(context).formatDecimal;
  for (final earlier in [false, true]) {
    final items = task.pending
        .where((q) => task.introducedNow(q) != earlier)
        .toList();
    if (items.isEmpty) continue;
    yield _PagedAuditReport(
      key: ValueKey(earlier),
      title: s.auditQuestions(number(items.length), earlier: earlier),
      count: items.length,
      item: (index) {
        final question = items[index];
        final origin = task.originOf(question);
        final range = origin == null
            ? null
            : s.auditRange(number(origin.start), number(origin.end));
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 2,
          children: [
            Text(s.auditOrigin(range)),
            if (earlier) ...[
              Text(s.auditRecheck(task.revisited(question))),
              Text(s.auditEarlierQuote(task.allRead)),
            ],
            SelectableText(question),
          ],
        );
      },
    );
  }
}

class _PagedAuditReport extends StatefulWidget {
  const _PagedAuditReport({
    super.key,
    this.title,
    required this.count,
    required this.item,
    this.empty,
  });

  final String? title, empty;
  final int count;
  final Widget Function(int index) item;

  @override
  State<_PagedAuditReport> createState() => _PagedAuditReportState();
}

class _PagedAuditReportState extends State<_PagedAuditReport> {
  static const _pageSize = 12;
  int _page = 0;

  @override
  Widget build(BuildContext context) {
    final s = _strings(context);
    final number = MaterialLocalizations.of(context).formatDecimal;
    final pages = max(1, (widget.count + _pageSize - 1) ~/ _pageSize);
    final page = min(_page, pages - 1);
    final end = min(widget.count, (page + 1) * _pageSize);
    return ExpansionTile(
      tilePadding: EdgeInsets.zero,
      title: Text(widget.title ?? s.auditReport),
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      expandedAlignment: Alignment.centerLeft,
      children: [
        for (var index = page * _pageSize; index < end; index++)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: widget.item(index),
          ),
        if (widget.count == 0 && widget.empty != null) Text(widget.empty!),
        if (pages > 1)
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              IconButton(
                onPressed: page == 0
                    ? null
                    : () => setState(() => _page = page - 1),
                icon: const Icon(Icons.chevron_left),
                tooltip: s.auditPreviousPage,
              ),
              Text(s.auditPage(number(page + 1), number(pages))),
              IconButton(
                onPressed: page + 1 >= pages
                    ? null
                    : () => setState(() => _page = page + 1),
                icon: const Icon(Icons.chevron_right),
                tooltip: s.auditNextPage,
              ),
            ],
          ),
      ],
    );
  }
}

Strings _strings(BuildContext context) =>
    Strings(Localizations.localeOf(context).languageCode == 'zh');

String _scope(BuildContext context, Strings s, ChatRequest request) {
  final path = request.paths.single;
  final selection = request.selections[path];
  if (selection == null) return s.auditWhole(path);
  final number = MaterialLocalizations.of(context).formatDecimal;
  return s.auditSelection(
    path,
    s.auditRange(number(selection.start), number(selection.end)),
  );
}

List<Widget> _modelBudget(
  BuildContext context,
  Strings s,
  ChatRequest request, {
  SemanticAudit? semantic,
  bool showCost = true,
}) {
  final number = MaterialLocalizations.of(context).formatDecimal;
  final used = semantic?.requests ?? 0;
  final limit = SemanticAudit.maxRequests;
  return [
    Text(s.auditModel(request.model.name, request.model.model)),
    Text(s.auditRequests(number(used), number(limit), number(limit - used))),
    if (semantic != null)
      Text(
        s.auditTokens(
          number(semantic.inputTokens),
          number(semantic.outputTokens),
          number(semantic.unknownUsage),
        ),
      ),
    Text(
      s.auditTokenBudget(
        number(semantic?.chargedInputTokens ?? 0),
        number(semantic?.chargedOutputTokens ?? 0),
        number(SemanticAudit.maxInputTokens),
        number(SemanticAudit.maxOutputTokens),
      ),
    ),
    if (showCost) Text(s.auditCost(request.model.chatGptSubscription)),
  ];
}
