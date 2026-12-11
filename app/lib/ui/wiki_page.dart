import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'package:flutter/material.dart';

import '../ai/wiki_tools.dart';
import '../core/diagnostics/diagnostic_scope.dart';
import '../core/errors/app_error.dart';
import '../l10n/strings.dart';
import '../models/model_config.dart';
import '../wiki/wiki_bootstrap.dart';
import '../wiki/wiki_evidence.dart';
import '../wiki/wiki_check.dart';
import '../wiki/wiki_merge.dart';
import '../wiki/wiki_store.dart';
import '../wiki/wiki_workspace.dart';
import 'fields_dialog.dart';
import 'prototype_widgets.dart';
import 'wiki_source_page.dart';

class _RotatingIcon extends StatefulWidget {
  const _RotatingIcon(this.icon);
  final IconData icon;

  @override
  State<_RotatingIcon> createState() => _RotatingIconState();
}

class _RotatingIconState extends State<_RotatingIcon>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1400),
  )..repeat();

  @override
  Widget build(BuildContext context) => RotationTransition(
    key: const ValueKey('wikiBuildRotation'),
    turns: ReverseAnimation(_controller),
    child: Icon(widget.icon, size: 20),
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }
}

class WikiPage extends StatefulWidget {
  const WikiPage({
    super.key,
    required this.workspace,
    this.proposal,
    this.onProposalApplied,
    this.draft,
    this.bootstrap,
    this.startReview = false,
  });
  final WikiWorkspace workspace;
  final WikiProposal? proposal;
  final VoidCallback? onProposalApplied;
  final WikiBootstrap? bootstrap;
  final bool startReview;
  final String? Function(String)? draft;
  @override
  State<WikiPage> createState() => _WikiPageState();
}

class _WikiPageState extends State<WikiPage> {
  Strings get s =>
      Strings(Localizations.localeOf(context).languageCode == 'zh');
  WikiWorkspace get ws => widget.workspace;
  WikiReview? review;
  List<WikiRelation> rows = [];
  Map<String, String?> sources = {};
  final evidenceIndex = <String, Map<(String, String), List<WikiParagraph>>>{};
  final choices = <String, ({String label, WikiRelation? result})>{};
  bool busy = false, pending = false, published = false, applied = false;
  String? error;
  bool expired = false;
  String? snapshotVersion;
  bool get hasSnapshot => snapshotVersion != null;
  bool contentOpen = false;
  String? selectedGroup;
  bool loaded = false;
  WikiProposal? get proposal => expired ? null : widget.proposal;
  @override
  void initState() {
    super.initState();
    widget.bootstrap?.addListener(onBuildChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        run(() async {
          await reload();
          if (!pending && (widget.proposal != null || widget.startReview)) {
            await prepare();
          }
        });
      }
    });
  }

  @override
  void dispose() {
    widget.bootstrap?.removeListener(onBuildChanged);
    unawaited(review?.cancel());
    super.dispose();
  }

  void onBuildChanged() {
    if (!mounted) return;
    setState(() {});
    if (widget.bootstrap?.published != null && !busy) unawaited(run(reload));
  }

  Future<void> chooseBuildModel(WikiBootstrap job) async {
    final original = snapshotVersion;
    final model = await showActionPanel<ModelConfig>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(s.get(original == null ? 'wikiBuild' : 'wikiRebuild')),
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(s.get('wikiBuildConsent')),
          ),
          if (original != null)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Text(s.get('wikiReplaceHint')),
            ),
          for (final model in job.choices)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, model),
              child: Text('${model.name} · ${model.model}\n${model.endpoint}'),
            ),
          if (job.choices.isEmpty)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Text(s.get('wikiBuildNoModel')),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx),
            child: Text(s.get('cancel')),
          ),
        ],
      ),
    );
    if (model != null && mounted) {
      unawaited(job.start(authorized: model, original: original));
    }
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } catch (e, stack) {
      if (mounted) {
        DiagnosticScope.recordAction(context, e, stack);
        error = e is AppError
            ? s.error(e.code)
            : s.error(AppErrorCode.storageFailed);
        if (e is AppError && e.code == AppErrorCode.mergeStale) {
          expired = true;
          choices.clear();
          await review?.cancel();
          review = null;
          error = s.get('wikiStale');
        }
        await checkPending();
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> checkPending() async {
    pending = await ws.pending;
    published = pending && await ws.publicationOnDisk();
  }

  Future<void> loadSources(Iterable<WikiRelation> relations) async {
    final next = <String, String?>{};
    for (final path in relations.map((r) => r.path).toSet()) {
      try {
        final file = await ws.documents.resolve(path);
        next[path] =
            await file.exists() && await file.length() <= 4 * 1024 * 1024
            ? await file.readAsString()
            : null;
      } on FileSystemException {
        next[path] = null;
      } on FormatException {
        next[path] = null;
      } on AppError {
        next[path] = null;
      }
    }
    evidenceIndex.clear();
    for (final e in next.entries) {
      final index = <(String, String), List<WikiParagraph>>{};
      for (final paragraph in wikiParagraphs(e.value ?? '')) {
        (index[(paragraph.heading, paragraph.digest)] ??= []).add(paragraph);
      }
      evidenceIndex[e.key] = index;
    }
    sources = next;
  }

  Future<void> reload() async {
    await checkPending();
    snapshotVersion = await ws.snapshotDigest;
    rows = await ws.relations();
    await loadSources(rows);
    loaded = true;
  }

  Future<void> prepare() async {
    applied = false;
    final previous = review;
    review = null;
    await previous?.cancel();
    choices.clear();
    if (proposal case final suggestion?) {
      if (suggestion.scope != await ws.authorization()) {
        throw const AppError(AppErrorCode.mergeStale);
      }
    }
    final opened = await ws.prepare();
    if (!mounted) {
      await opened.cancel();
      return;
    }
    review = opened;
    await loadSources([
      for (final c in opened.plan.conflicts.values)
        ...[c.base, c.ours, c.theirs].nonNulls,
      ...opened.plan.automatic.values.nonNulls,
    ]);
  }

  Future<void> apply() async {
    final active = review!;
    final before = sources;
    await loadSources([
      for (final c in active.plan.conflicts.values)
        ...[c.base, c.ours, c.theirs].nonNulls,
      ...active.plan.automatic.values.nonNulls,
    ]);
    if (before.keys.any((key) => before[key] != sources[key])) {
      choices.clear();
      await active.cancel();
      review = null;
      throw const AppError(AppErrorCode.mergeStale);
    }
    await ws.apply(
      active,
      choices.map((id, choice) => MapEntry(id, choice.result)),
    );
    if (proposal case final accepted?) {
      accepted.applied = true;
      widget.onProposalApplied?.call();
    }
    review = null;
    applied = true;
    await reload();
  }

  Future<List<String>?> fields(List<String> labels, List<String> initial) =>
      showActionPanel<List<String>>(
        context: context,
        builder: (_) => FieldsDialog(
          labels: labels.map(s.get).toList(),
          initial: initial,
          cancel: s.get('cancel'),
          confirm: s.get('confirm'),
          validate: (v) => v.any((t) => t.trim().isEmpty)
              ? s.error(AppErrorCode.invalidInput)
              : null,
        ),
      );
  Future<T?> pick<T>(String title, List<T> items, String Function(T) label) =>
      showActionPanel<T>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: Text(s.get(title)),
          children: [
            for (final item in items)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, item),
                child: Text(label(item)),
              ),
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx),
              child: Text(s.get('cancel')),
            ),
          ],
        ),
      );
  Future<void> edit([WikiRelation? old]) async {
    final paths = await ws.documents.list();
    if (!mounted) return;
    final path = await pick('chooseDocument', paths, (p) => p);
    if (path == null || !mounted) return;
    final file = await ws.documents.resolve(path);
    if (await file.length() > 4 * 1024 * 1024) {
      throw const AppError(AppErrorCode.modelContextTooLarge);
    }
    final source = await file.readAsString();
    if (!mounted) return;
    final paragraph = await pick(
      'wikiParagraph',
      wikiParagraphs(source).toList(),
      (p) => source.substring(p.start, p.end),
    );
    if (paragraph == null || !mounted) return;
    final v = await fields(
      ['wikiConcept', 'wikiFacet', 'wikiClaim'],
      [old?.concept ?? '', old?.facet ?? '', old?.claim ?? ''],
    );
    if (v == null || !mounted) return;
    if (await file.readAsString() != source) {
      throw const AppError(AppErrorCode.fileChangedExternally);
    }
    contentOpen = true;
    await ws.edit(
      old,
      WikiRelation(
        old?.id ?? wikiId(),
        v[0],
        path,
        paragraph.digest,
        v[2],
        facet: v[1],
        headingPath: paragraph.heading,
      ),
    );
    await reload();
  }

  Future<void> remove(WikiRelation row) async {
    final yes = await showPanelDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(s.get('delete')),
        content: Text(row.claim),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: Text(s.get('cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(s.get('delete')),
          ),
        ],
      ),
    );
    if (yes != true) return;
    await ws.edit(row, null);
    await reload();
  }

  Future<void> deleteBuild(WikiBootstrap job) async {
    final original = snapshotVersion;
    if (original == null) return;
    final confirmed = await showPanelDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(s.get('wikiDeleteBuild')),
        content: Text(s.get('wikiDeleteHint')),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(s.get('cancel')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(s.get('wikiDeleteBuild')),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await ws.deleteSnapshot(original);
    job.clearResult();
    contentOpen = false;
    await reload();
  }

  Future<void> openSources(
    List<WikiRelation> selected, [
    WikiClaimGroup? group,
  ]) async {
    final original = snapshotVersion;
    final views = <WikiSourceView>[];
    for (final row in selected) {
      String? saved;
      bool? matchesBuild;
      try {
        final f = await ws.documents.resolve(row.path);
        if (await f.length() <= 4 * 1024 * 1024) {
          final bytes = await f.readAsBytes();
          saved = utf8.decode(bytes);
          if (row.check?.sourceDigest.isNotEmpty == true)
            matchesBuild =
                sha256.convert(bytes).toString() == row.check!.sourceDigest;
        }
      } on FileSystemException {
        saved = null;
      } on FormatException {
        saved = null;
      } on AppError {
        saved = null;
      }
      views.add((
        matchesBuild: matchesBuild,
        row: row,
        saved: saved,
        draft: widget.draft?.call(row.path),
      ));
    }
    if (!mounted) return;
    final verdict = await Navigator.push<WikiVerdict>(
      context,
      MaterialPageRoute(
        builder: (_) => WikiSourcePage(
          sources: views,
          group: group,
          resolve: group == null
              ? null
              : (status, id) async {
                  final conditional = status == WikiFinding.conditional;
                  final labels = conditional
                      ? [
                          for (final r in group.rows)
                            '${s.get('wikiScope')} · ${r.path} · ${r.claim}',
                        ]
                      : [s.get('wikiReason')];
                  final notes = await showActionPanel<List<String>>(
                    context: context,
                    builder: (_) => FieldsDialog(
                      labels: labels,
                      initial: List.filled(labels.length, ''),
                      cancel: s.get('cancel'),
                      confirm: s.get('confirm'),
                      validate: (v) =>
                          v.any((t) => t.trim().isEmpty || t.length > 2000)
                          ? s.error(AppErrorCode.invalidInput)
                          : null,
                    ),
                  );
                  if (notes == null) return null;
                  return (
                    status: status,
                    winner: id,
                    notes: {
                      for (final (i, r) in group.rows.indexed)
                        r.id: notes[conditional ? i : 0],
                    },
                  );
                },
        ),
      ),
    );
    if (verdict != null && group != null && original != null) {
      selectedGroup = group.signature;
      await ws.decide(
        original,
        group,
        verdict.status,
        verdict.notes,
        accepted: verdict.winner,
      );
      await reload();
    }
  }

  Widget evidence(WikiRelation row) {
    final source = sources[row.path];
    final matches =
        evidenceIndex[row.path]?[(row.headingPath, row.digest)] ?? [];
    final excerpt = matches.length == 1 ? matches.single : null;
    final status = switch (matches.length) {
      1 => 'wikiLocated',
      0 => 'wikiMissing',
      _ => 'wikiAmbiguous',
    };
    final caption = Theme.of(context).textTheme.bodySmall
        ?.copyWith(color: context.secondaryText);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(row.path, style: const TextStyle(fontWeight: FontWeight.w600)),
        Text(s.get(status), style: caption),
        if (excerpt != null)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Text(source!.substring(excerpt.start, excerpt.end)),
          ),
        Text(s.get('wikiSemantic'), style: caption),
        TextButton(
          onPressed: busy ? null : () => run(() => openSources([row])),
          child: Text(s.get('wikiOpenSource')),
        ),
      ],
    );
  }

  void choose(String id, String side) {
    final plan = review!.plan;
    final group = plan.groups.where((g) => g.contains(id)).firstOrNull ?? {id};
    setState(() {
      for (final member in group) {
        final c = plan.conflicts[member]!;
        choices[member] = (
          label: 'wikiChoice_$side',
          result: switch (side) {
            'ours' => c.ours,
            'theirs' => c.theirs,
            _ => null,
          },
        );
      }
    });
  }

  Widget conflict(String id, WikiConflict c) {
    final suggested = proposal?.suggestions[id];
    final decision = choices[id];
    Widget option(String label, IconData icon, VoidCallback callback) {
      final selected = decision?.label == label;
      return Semantics(
        selected: selected,
        child: OutlinedButton.icon(
          onPressed: busy ? null : callback,
          style: OutlinedButton.styleFrom(
            minimumSize: const Size(0, 48),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            backgroundColor: selected
                ? context.foreground
                : context.surfaceColor,
            foregroundColor: selected
                ? context.surfaceColor
                : context.foreground,
            side: BorderSide(
              color: selected ? context.foreground : context.ruleColor,
            ),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
            ),
          ),
          icon: Icon(selected ? Icons.check : icon, size: 18),
          label: Text(s.get(label)),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: PrototypePanel(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              (c.ours ?? c.theirs ?? c.base)!.concept,
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.bold),
            ),
            SelectableText(id, style: Theme.of(context).textTheme.bodySmall),
            for (final e in {
              'wikiBase': c.base,
              'wikiOurs': c.ours,
              'wikiTheirs': c.theirs,
            }.entries) ...[
              Divider(height: 24, color: context.ruleColor),
              Text(
                s.get(e.key),
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              if (e.value case final row?) ...[
                Text('${row.concept} · ${row.facet}'),
                Text(row.claim),
                const SizedBox(height: 6),
                evidence(row),
              ] else
                Text(s.get('wikiDeleted')),
            ],
            if (suggested != null)
              TextButton(
                onPressed: busy ? null : () => choose(id, suggested.choice),
                child: Text(
                  '${s.get("wikiAdopt")} · ${s.get("wikiChoice_${suggested.choice}")}\n${suggested.reason}',
                ),
              ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                option('wikiChoice_ours', Icons.undo, () => choose(id, 'ours')),
                option(
                  'wikiChoice_theirs',
                  Icons.redo,
                  () => choose(id, 'theirs'),
                ),
                option(
                  'wikiChoice_delete',
                  Icons.delete_outline,
                  () => choose(id, 'delete'),
                ),
                if (!review!.plan.groups.any((g) => g.contains(id)))
                  option(
                    'wikiEditClaim',
                    Icons.edit_outlined,
                    () => run(() async {
                      final row = decision?.result ?? c.ours ?? c.theirs!;
                      final v = await fields(['wikiClaim'], [row.claim]);
                      if (v != null && mounted) {
                        choices[id] = (
                          label: 'wikiEditClaim',
                          result: WikiRelation(
                            row.id,
                            row.concept,
                            row.path,
                            row.digest,
                            v.single,
                            facet: row.facet,
                            headingPath: row.headingPath,
                          ),
                        );
                      }
                    }),
                  ),
              ],
            ),
            if (decision != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    '${s.get("wikiSelected")} · ${s.get(decision.label)}\n${decision.result?.claim ?? s.get("wikiDeleted")}',
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget heading(String label) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Semantics(
      header: true,
      child: Text(
        label,
        style: Theme.of(context).textTheme.titleLarge
            ?.copyWith(fontWeight: FontWeight.bold),
      ),
    ),
  );

  Widget notice(IconData icon, String message, {bool rotating = false}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: PrototypePanel(
          color: context.panelColor,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (rotating && !MediaQuery.disableAnimationsOf(context))
                _RotatingIcon(icon)
              else
                Icon(icon, size: 20),
              const SizedBox(width: 10),
              Expanded(child: Text(message)),
            ],
          ),
        ),
      );

  Widget action(
    IconData icon,
    String title,
    String hint,
    VoidCallback callback,
  ) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
    leading: Icon(icon, color: context.foreground),
    title: Text(s.get(title), style: TextStyle(fontWeight: FontWeight.w600)),
    subtitle: Text(s.get(hint), style: TextStyle(color: context.secondaryText)),
    trailing: const Icon(Icons.chevron_right, size: 20),
    onTap: busy ? null : callback,
  );

  Widget relation(WikiRelation row) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Material(
      color: context.surfaceColor,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: context.ruleColor),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: busy ? null : () => run(() => edit(row)),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 8, 14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${row.concept} · ${row.facet}',
                      style: Theme.of(context).textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.bold),
                    ),
                  ),
                  IconButton(
                    constraints: const BoxConstraints(
                      minWidth: 48,
                      minHeight: 48,
                    ),
                    tooltip: s.get('delete'),
                    icon: const Icon(Icons.delete_outline, size: 20),
                    onPressed: busy ? null : () => run(() => remove(row)),
                  ),
                ],
              ),
              Text(row.claim, style: Theme.of(context).textTheme.bodyLarge),
              Divider(height: 24, color: context.ruleColor),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(Icons.link, size: 18, color: context.secondaryText),
                  const SizedBox(width: 8),
                  Expanded(child: evidence(row)),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );

  List<Widget> library() {
    final groups = WikiClaimGroup.from(rows);
    final checks = {
      for (final g in groups)
        for (final r in g.rows) r.id: g.status,
    };
    final job = widget.bootstrap;
    final empty = loaded && rows.isEmpty && !busy && error == null;
    final canOfferBuild = job != null && !hasSnapshot && !job.running;
    final primaryBuild =
        canOfferBuild && job.choices.any(job.models.isAuthorized);
    final buildButton = ButtonStyle(
      minimumSize: const WidgetStatePropertyAll(Size(0, 48)),
      shape: WidgetStatePropertyAll(
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ),
    );
    return [
      if (job?.running == true)
        notice(
          Icons.sync,
          s
              .get('wikiBuildProgress')
              .replaceAll('{done}', '${job!.processed}')
              .replaceAll('{total}', '${job.total}'),
          rotating: true,
        ),
      if (job != null &&
          !job.running &&
          job.stopped &&
          job.published == null &&
          job.error == null)
        notice(Icons.stop_circle_outlined, s.get('wikiStopped')),
      if (job != null && !job.running && job.error != null)
        notice(Icons.error_outline, s.error(job.error!)),
      if (job != null && (job.running || job.hasGrant))
        TextButton(
          onPressed: job.withdraw,
          child: Text(s.get('wikiBuildStop')),
        ),
      if (job?.published case final count?)
        notice(
          Icons.check_circle_outline,
          s.get('wikiBuildComplete').replaceAll('{count}', '$count'),
        ),
      if ((empty && job?.running != true) || canOfferBuild) ...[
        PrototypePanel(
          color: context.panelColor,
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Align(
                alignment: Alignment.centerLeft,
                child: Icon(Icons.menu_book_outlined, size: 30),
              ),
              const SizedBox(height: 16),
              heading(s.get(hasSnapshot ? 'wikiEmpty' : 'wikiStart')),
              Text(
                s.get(hasSnapshot ? 'wikiEmptyHint' : 'wikiIntro'),
                style: Theme.of(context).textTheme.bodyMedium
                    ?.copyWith(color: context.secondaryText, height: 1.5),
              ),
              if (canOfferBuild) ...[
                const SizedBox(height: 16),
                if (primaryBuild)
                  FilledButton.icon(
                    style: buildButton,
                    onPressed: busy ? null : () => chooseBuildModel(job),
                    icon: const Icon(Icons.auto_stories_outlined),
                    label: Text(s.get('wikiBuild')),
                  )
                else ...[
                  Text(
                    s.get(
                      job.choices.isEmpty
                          ? 'wikiBuildNoModel'
                          : 'wikiBuildAuthorizationHint',
                    ),
                    style: TextStyle(color: context.secondaryText),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton.icon(
                    style: buildButton,
                    onPressed: busy ? null : () => chooseBuildModel(job),
                    icon: const Icon(Icons.auto_stories_outlined),
                    label: Text(s.get('wikiBuild')),
                  ),
                ],
              ],
            ],
          ),
        ),
        const SizedBox(height: 18),
      ],
      if (job != null && loaded && hasSnapshot)
        Wrap(
          spacing: 8,
          children: [
            OutlinedButton.icon(
              onPressed: busy || job.running
                  ? null
                  : () => chooseBuildModel(job),
              icon: const Icon(Icons.refresh),
              label: Text(s.get('wikiRebuild')),
            ),
            TextButton.icon(
              onPressed: busy || job.running || job.hasGrant
                  ? null
                  : () => run(() => deleteBuild(job)),
              icon: const Icon(Icons.delete_outline),
              label: Text(s.get('wikiDeleteBuild')),
            ),
          ],
        ),
      for (final historical in [false, true])
        if (groups.any((g) => g.reviewable && g.status.manual == historical))
          ExpansionTile(
            key: PageStorageKey(('wikiChecks', historical)),
            initiallyExpanded:
                historical && groups.any((g) => g.signature == selectedGroup),
            title: Text(
              s.get(historical ? 'wikiPastDecisions' : 'wikiCheckList'),
            ),
            children: [
              for (final g in groups.where(
                (g) => g.reviewable && g.status.manual == historical,
              ))
                ExpansionTile(
                  key: PageStorageKey((
                    g.rows.first.concept,
                    g.rows.first.facet,
                  )),
                  initiallyExpanded: g.signature == selectedGroup,
                  title: Text(
                    '${g.rows.first.concept} · ${g.rows.first.facet}',
                  ),
                  subtitle: Text(s.get('wiki_${g.status.code}')),
                  children: [
                    for (final r in g.rows)
                      ListTile(
                        title: Text(r.claim),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            evidence(r),
                            if (r.check?.signature == g.signature)
                              Text(
                                [
                                  r.check!.scope,
                                  r.check!.version,
                                  r.check!.note,
                                ].where((v) => v.isNotEmpty).join(' · '),
                              ),
                            if (r.check?.selected == true &&
                                g.status == WikiFinding.accepted)
                              Text(s.get('wikiSelect')),
                            TextButton(
                              onPressed: busy
                                  ? null
                                  : () => run(
                                      () => openSources([
                                        r,
                                        g.rows.firstWhere(
                                          (other) => other.path != r.path,
                                        ),
                                      ], g),
                                    ),
                              child: Text(s.get('wikiCompare')),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
            ],
          ),
      if (hasSnapshot)
        ExpansionTile(
          key: ValueKey((snapshotVersion, contentOpen)),
          initiallyExpanded: contentOpen,
          onExpansionChanged: (value) => contentOpen = value,
          title: Text(s.get('wikiViewBuild')),
          children: [
            if (rows.isEmpty) Text(s.get('wikiEmptyHint')),
            for (final row in rows) ...[
              Text(
                [
                  s.get('wiki_${checks[row.id]!.code}'),
                  if (checks[row.id] == WikiFinding.accepted &&
                      row.check?.selected == true)
                    s.get('wikiSelectedClaim'),
                  row.check?.scope ?? '',
                  row.check?.version ?? '',
                  if (row.check?.status == checks[row.id])
                    row.check?.note ?? '',
                ].where((v) => v.isNotEmpty).join(' · '),
              ),
              relation(row),
            ],
          ],
        ),
      Card.outlined(
        color: context.surfaceColor,
        margin: EdgeInsets.zero,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: context.ruleColor),
        ),
        child: Column(
          children: [
            action(
              Icons.add_link,
              'wikiRegister',
              'wikiRegisterHint',
              () => run(edit),
            ),
            Divider(height: 1, color: context.ruleColor),
            action(
              Icons.difference_outlined,
              'wikiReview',
              'wikiReviewHint',
              () => run(prepare),
            ),
          ],
        ),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final active = review;
    return PopScope(
      canPop: !busy,
      child: Scaffold(
        appBar: AppBar(
          backgroundColor: context.surfaceColor,
          scrolledUnderElevation: 0,
          title: Text(
            s.get('wikiTitle'),
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 680),
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                children: [
                  if (busy || (!loaded && error == null))
                    const LinearProgressIndicator(),
                  if (error != null) notice(Icons.error_outline, error!),
                  if (pending) ...[
                    notice(
                      Icons.pending_actions_outlined,
                      s.get(
                        published ? 'wikiPublishedPending' : 'wikiUnpublished',
                      ),
                    ),
                    OutlinedButton(
                      onPressed: busy
                          ? null
                          : () => run(() async {
                              await ws.recover();
                              await review?.cancel();
                              review = null;
                              await reload();
                            }),
                      child: Text(s.get('wikiResume')),
                    ),
                  ],
                  if (applied && !pending)
                    notice(Icons.check_circle_outline, s.get('wikiApplied')),
                  if (active != null && !pending) ...[
                    heading(s.get('wikiReview')),
                    notice(
                      Icons.difference_outlined,
                      s
                          .get('wikiSummary')
                          .replaceAll(
                            '{automatic}',
                            '${active.plan.automatic.length}',
                          )
                          .replaceAll(
                            '{conflicts}',
                            '${active.plan.conflicts.length}',
                          ),
                    ),
                    if (active.plan.automatic.isNotEmpty)
                      ExpansionTile(
                        title: Text(s.get('wikiAutomatic')),
                        children: [
                          for (final e in active.plan.automatic.entries)
                            ListTile(
                              title: Text(e.value?.concept ?? e.key),
                              subtitle: e.value == null
                                  ? Text(s.get('wikiDeleted'))
                                  : Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(e.value!.claim),
                                        evidence(e.value!),
                                      ],
                                    ),
                            ),
                        ],
                      ),
                    for (final e in active.plan.conflicts.entries)
                      conflict(e.key, e.value),
                    FilledButton(
                      onPressed:
                          busy || choices.length != active.plan.conflicts.length
                          ? null
                          : () => run(apply),
                      child: Text(s.get('wikiApply')),
                    ),
                    TextButton(
                      onPressed: busy
                          ? null
                          : () => run(() async {
                              await active.cancel();
                              review = null;
                              choices.clear();
                              await reload();
                            }),
                      child: Text(s.get('cancel')),
                    ),
                  ] else if (!pending && (loaded || error != null))
                    ...library(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
