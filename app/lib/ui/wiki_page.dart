import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../ai/wiki_tools.dart';
import '../core/errors/app_error.dart';
import '../l10n/strings.dart';
import '../models/model_config.dart';
import '../wiki/wiki_bootstrap.dart';
import '../wiki/wiki_evidence.dart';
import '../wiki/wiki_merge.dart';
import '../wiki/wiki_store.dart';
import '../wiki/wiki_workspace.dart';
import 'fields_dialog.dart';

class WikiPage extends StatefulWidget {
  const WikiPage({
    super.key,
    required this.workspace,
    this.proposal,
    this.bootstrap,
    this.startReview = false,
  });
  final WikiWorkspace workspace;
  final WikiProposal? proposal;
  final WikiBootstrap? bootstrap;
  final bool startReview;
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
  final choices = <String, WikiRelation?>{};
  bool busy = false, pending = false, published = false, applied = false;
  String? error;
  bool expired = false;
  bool hasSnapshot = true;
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
    final model = await showDialog<ModelConfig>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(s.get('wikiBuild')),
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Text(s.get('wikiBuildConsent')),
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
    if (model != null && mounted) unawaited(job.start(authorized: model));
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } catch (e) {
      if (mounted) {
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
    hasSnapshot = await ws.hasSnapshot;
    rows = await ws.relations();
    await loadSources(rows);
  }

  Future<void> prepare() async {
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
    await ws.apply(active, choices);
    proposal?.applied = true;
    review = null;
    applied = true;
    await reload();
  }

  Future<List<String>?> fields(List<String> labels, List<String> initial) =>
      showDialog<List<String>>(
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
      showDialog<T>(
        context: context,
        builder: (ctx) => SimpleDialog(
          title: Text(s.get(title)),
          children: [
            for (final item in items)
              SimpleDialogOption(
                onPressed: () => Navigator.pop(ctx, item),
                child: Text(label(item)),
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
    final yes = await showDialog<bool>(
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

  String evidence(WikiRelation row) {
    final source = sources[row.path];
    final matches =
        evidenceIndex[row.path]?[(row.headingPath, row.digest)] ?? [];
    final excerpt = matches.length == 1 ? matches.single : null;
    return [
      row.path,
      switch (matches.length) {
        1 => s.get('wikiLocated'),
        0 => s.get('wikiMissing'),
        _ => s.get('wikiAmbiguous'),
      },
      if (excerpt != null) source!.substring(excerpt.start, excerpt.end),
      s.get('wikiSemantic'),
    ].join('\n');
  }

  void choose(String id, String side) {
    final plan = review!.plan;
    final group = plan.groups.where((g) => g.contains(id)).firstOrNull ?? {id};
    setState(() {
      for (final member in group) {
        final c = plan.conflicts[member]!;
        choices[member] = switch (side) {
          'ours' => c.ours,
          'theirs' => c.theirs,
          _ => null,
        };
      }
    });
  }

  Widget conflict(String id, WikiConflict c) {
    final suggested = proposal?.suggestions[id];
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableText(id),
            for (final e in {
              'wikiBase': c.base,
              'wikiOurs': c.ours,
              'wikiTheirs': c.theirs,
            }.entries)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(s.get(e.key)),
                subtitle: Text(
                  e.value == null
                      ? s.get('wikiDeleted')
                      : '${e.value!.concept} · ${e.value!.facet}\n${e.value!.claim}\n${evidence(e.value!)}',
                ),
              ),
            if (suggested != null)
              TextButton(
                onPressed: busy ? null : () => choose(id, suggested.choice),
                child: Text(
                  '${s.get("wikiAdopt")} · ${s.get("wikiChoice_${suggested.choice}")}\n${suggested.reason}',
                ),
              ),
            Wrap(
              spacing: 8,
              children: [
                for (final side in ['ours', 'theirs', 'delete'])
                  TextButton(
                    onPressed: busy ? null : () => choose(id, side),
                    child: Text(s.get('wikiChoice_$side')),
                  ),
                if (!review!.plan.groups.any((g) => g.contains(id)))
                  TextButton(
                    onPressed: busy
                        ? null
                        : () => run(() async {
                            final row = choices[id] ?? c.ours ?? c.theirs!;
                            final v = await fields(
                              ['wikiClaim'],
                              [choices[id]?.claim ?? row.claim],
                            );
                            if (v != null && mounted) {
                              choices[id] = WikiRelation(
                                row.id,
                                row.concept,
                                row.path,
                                row.digest,
                                v.single,
                                facet: row.facet,
                                headingPath: row.headingPath,
                              );
                            }
                          }),
                    child: Text(s.get('wikiEditClaim')),
                  ),
              ],
            ),
            if (choices.containsKey(id))
              Text(
                '${s.get("wikiSelected")} · ${choices[id]?.claim ?? s.get("wikiDeleted")}',
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final active = review;
    return PopScope(
      canPop: !busy,
      child: Scaffold(
        appBar: AppBar(title: Text(s.get('wikiTitle'))),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.all(16),
            children: [
              if (busy) const LinearProgressIndicator(),
              if (error != null) Text(error!),
              if (pending) ...[
                Text(
                  s.get(published ? 'wikiPublishedPending' : 'wikiUnpublished'),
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
              if (applied) Text(s.get('wikiApplied')),
              if (active != null && !pending) ...[
                Text(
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
              ] else if (!pending) ...[
                if (widget.bootstrap case final job?) ...[
                  if (job.running)
                    Text(
                      s
                          .get('wikiBuildProgress')
                          .replaceAll('{done}', '${job.processed}')
                          .replaceAll('{total}', '${job.total}'),
                    ),
                  if (!job.running && job.error != null)
                    Text(s.error(job.error!)),
                  if (job.hasGrant)
                    TextButton(
                      onPressed: job.withdraw,
                      child: Text(s.get('wikiBuildStop')),
                    ),
                  if (job.published case final count?)
                    Text(
                      s
                          .get('wikiBuildComplete')
                          .replaceAll('{count}', '$count'),
                    ),
                  if (!hasSnapshot && !job.running)
                    OutlinedButton(
                      onPressed: busy ? null : () => chooseBuildModel(job),
                      child: Text(s.get('wikiBuild')),
                    ),
                ],
                Wrap(
                  spacing: 12,
                  children: [
                    OutlinedButton(
                      onPressed: busy ? null : () => run(edit),
                      child: Text(s.get('wikiRegister')),
                    ),
                    OutlinedButton(
                      onPressed: busy ? null : () => run(prepare),
                      child: Text(s.get('wikiReview')),
                    ),
                  ],
                ),
                for (final row in rows)
                  ListTile(
                    title: Text('${row.concept} · ${row.facet}'),
                    subtitle: Text('${row.claim}\n${evidence(row)}'),
                    onTap: busy ? null : () => run(() => edit(row)),
                    trailing: IconButton(
                      tooltip: s.get('delete'),
                      icon: const Icon(Icons.delete_outline),
                      onPressed: busy ? null : () => run(() => remove(row)),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
