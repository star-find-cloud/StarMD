import 'dart:async';
import 'dart:typed_data';
import 'dart:io' show Platform;

import '../wiki/wiki_store.dart';
import '../wiki/wiki_workspace.dart';
import 'wiki_page.dart';
import 'prototype_widgets.dart';

import 'dart:ui' show AppExitResponse;

import 'package:diff_match_patch/diff_match_patch.dart' as dmp;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';

import '../core/diagnostics/diagnostic_scope.dart';
import '../core/errors/app_error.dart';
import '../editor/source_text_controller.dart';
import '../files/document_store.dart';
import '../git/repository_service.dart';
import '../l10n/strings.dart';
import '../merge/merge_repository.dart';
import '../merge/merge_session.dart';
import 'fields_dialog.dart';

part 'merge_cells.dart';

class MergePage extends StatefulWidget {
  const MergePage({super.key, required this.repository});
  final MergeRepository repository;
  @override
  State<MergePage> createState() => _MergePageState();
}

class _MergePageState extends State<MergePage> {
  List<MergeFileSnapshot> files = [];
  MergeDocument? document;
  String? failedPath;
  AppErrorCode? error;
  bool busy = false, leaving = false;
  int active = 0;
  List<int> get navigation {
    final blocks = document?.session.blocks ?? [];
    final conflicts = [
      for (var i = 0; i < blocks.length; i++)
        if (blocks[i].conflict) i,
    ];
    if (conflicts.isNotEmpty) return conflicts;
    final changes = [
      for (var i = 0; i < blocks.length; i++)
        if (blocks[i].ours != blocks[i].base ||
            blocks[i].theirs != blocks[i].base)
          i,
    ];
    return changes.isEmpty ? [0] : changes;
  }

  final anchors = <String, GlobalKey>{};
  Timer? backupTimer;
  Future<void> pendingBackup = Future.value();
  late final AppLifecycleListener lifecycle;
  Strings get s =>
      Strings(Localizations.localeOf(context).languageCode == 'zh');
  @override
  void initState() {
    super.initState();
    lifecycle = AppLifecycleListener(
      onExitRequested: () async {
        if (busy) return AppExitResponse.cancel;
        try {
          await flush();
          return AppExitResponse.exit;
        } catch (_) {
          return AppExitResponse.cancel;
        }
      },
      onPause: () {
        unawaited(saveBackup());
      },
    );
    unawaited(run(refresh));
  }

  @override
  void dispose() {
    backupTimer?.cancel();
    lifecycle.dispose();
    super.dispose();
  }

  Future<void> refresh() async {
    final next = await widget.repository.files();
    if (mounted) setState(() => files = next);
  }

  Future<void> run(Future<void> Function() action) async {
    if (busy) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await action();
    } on AppError catch (e, stack) {
      if (mounted) {
        DiagnosticScope.recordAction(context, e, stack);
        setState(() => error = e.code);
      }
    } catch (e, stack) {
      if (mounted) {
        DiagnosticScope.recordAction(context, e, stack);
        setState(() => error = AppErrorCode.gitFailed);
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> saveBackup() async {
    backupTimer?.cancel();
    final doc = document;
    if (doc == null || doc.applied || doc.prepared) return;
    final next = widget.repository.backup(doc);
    pendingBackup = next;
    try {
      await next;
    } on AppError catch (e, stack) {
      if (mounted) {
        DiagnosticScope.recordAction(context, e, stack);
        setState(() => error = e.code);
      }
    }
  }

  Future<void> flush() async {
    await saveBackup();
    await pendingBackup;
  }

  void changed(void Function(MergeSession) command) {
    if (busy || document!.prepared) return;
    setState(() {
      command(document!.session);
      active = active.clamp(0, document!.session.blocks.length - 1);
      if (!navigation.contains(active)) active = navigation.first;
    });
    backupTimer?.cancel();
    backupTimer = Timer(const Duration(milliseconds: 250), () {
      unawaited(saveBackup());
    });
  }

  Future<void> select(MergeFileSnapshot file) async {
    await flush();
    if (Platform.isWindows && file.path == wikiSnapshotPath && mounted) {
      final repo = widget.repository;
      await Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (_) => WikiPage(
            workspace: WikiWorkspace(repo.store, repo.drafts.file.parent),
            startReview: true,
          ),
        ),
      );
      await refresh();
      return;
    }
    final next = await widget.repository.open(file);
    if (mounted) {
      setState(() {
        document = next;
        active = navigation.first;
        failedPath = null;
        anchors.clear();
      });
    }
  }

  Future<bool> confirm(String text) async =>
      await showPanelDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          content: Text(text),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(s.get('cancel')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(s.get('confirm')),
            ),
          ],
        ),
      ) ??
      false;
  Future<void> apply() async {
    final doc = document!;
    await flush();
    var prompt = s
        .get('mergeApplyPrompt')
        .replaceAll('{path}', doc.snapshot.path);
    if (RegExp(
      r'^(<<<<<<<|=======|>>>>>>>)',
      multiLine: true,
    ).hasMatch(doc.session.preview ?? '')) {
      prompt += '\n${s.get('mergeMarkers')}';
    }
    if (!mounted || !await confirm(prompt)) return;
    await widget.repository.apply(doc);
    await refresh();
  }

  Future<void> finish() async {
    await flush();
    final plan = await widget.repository.commitPlan();
    if (!mounted) return;
    final values = await showPanelDialog<List<String>>(
      context: context,
      builder: (context) => FieldsDialog(
        labels: ['name', 'email', 'message'].map(s.get).toList(),
        cancel: s.get('cancel'),
        confirm: s.get('confirm'),
        validate: (v) => RepositoryService.validCommit(v[0], v[1], v[2])
            ? null
            : s.error(AppErrorCode.invalidInput),
      ),
    );
    if (!mounted || values == null) return;
    if (!await confirm(
      s
          .get('mergeCommitPrompt')
          .replaceAll('{ours}', plan.head)
          .replaceAll('{theirs}', plan.theirs)
          .replaceAll('{tree}', plan.tree),
    )) {
      return;
    }
    await widget.repository.commit(plan, values[0], values[1], values[2]);
    if (mounted) {
      setState(() => leaving = true);
      Navigator.pop(context, true);
    }
  }

  Future<void> back() async {
    await flush();
    if (mounted) {
      setState(() => leaving = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.pop(context);
      });
    }
  }

  Future<void> fullResult({
    required bool readOnly,
    bool markdown = false,
  }) async {
    final doc = document!;
    final result = await showPanelDialog<String>(
      context: context,
      builder: (context) => _FullResult(
        value: doc.session.preview,
        readOnly: readOnly,
        strings: s,
        markdown: markdown,
      ),
    );
    if (result != null && mounted && document == doc && !doc.prepared) {
      changed((session) => session.editFullText(result));
    }
  }

  void jump(int next) {
    setState(() => active = next);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || document == null) return;
      final key = blockKey(next);
      final context = anchors[key]?.currentContext;
      if (context != null) Scrollable.ensureVisible(context, alignment: .1);
    });
  }

  String blockKey(int i) {
    final b = document!.session.blocks[i];
    return '${document!.snapshot.path}:${b.baseStartLine}:${b.baseEndLine}:$i';
  }

  @override
  Widget build(BuildContext context) {
    final doc = document;
    final session = doc?.session;
    final editable = !busy && doc != null && !doc.prepared;
    return PopScope(
      canPop: leaving,
      onPopInvokedWithResult: (popped, _) {
        if (!popped && !busy) unawaited(run(back));
      },
      child: Scaffold(
        appBar: AppBar(
          title: Text(s.get('merge')),
          leading: IconButton(
            tooltip: MaterialLocalizations.of(context).backButtonTooltip,
            onPressed: busy ? null : () => run(back),
            icon: const Icon(Icons.arrow_back),
          ),
          actions: [
            IconButton(
              tooltip: s.get('undo'),
              onPressed: editable && session!.canUndo
                  ? () => changed((m) => m.undo())
                  : null,
              icon: const Icon(Icons.undo),
            ),
            IconButton(
              tooltip: s.get('redo'),
              onPressed: editable && session!.canRedo
                  ? () => changed((m) => m.redo())
                  : null,
              icon: const Icon(Icons.redo),
            ),
          ],
        ),
        body: Column(
          children: [
            if (busy) const LinearProgressIndicator(),
            if (error != null)
              Padding(
                padding: const EdgeInsets.all(10),
                child: Text(s.error(error!)),
              ),
            if (error == AppErrorCode.mergeCleanupRequired)
              TextButton(
                onPressed: busy
                    ? null
                    : () => run(() async {
                        await widget.repository.recoverCleanup();
                        if (mounted && context.mounted) {
                          setState(() => leaving = true);
                          Navigator.pop(context, true);
                        }
                      }),
                child: Text(s.get('mergeCleanup')),
              ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final wide = constraints.maxWidth >= 900;
                  return SingleChildScrollView(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 4,
                          children: [
                            for (final file in files)
                              OutlinedButton(
                                onPressed: busy
                                    ? null
                                    : () => run(() async {
                                        setState(() => failedPath = file.path);
                                        await select(file);
                                      }),
                                child: Text(file.path),
                              ),
                            TextButton(
                              onPressed: busy ? null : () => run(refresh),
                              child: Text(s.get('refresh')),
                            ),
                            FilledButton(
                              onPressed: busy || files.isNotEmpty
                                  ? null
                                  : () => run(finish),
                              child: Text(s.get('mergeCommit')),
                            ),
                          ],
                        ),
                        if (!busy && error == null && files.isEmpty)
                          Text(s.get('mergeNoConflicts')),
                        if (failedPath != null &&
                            error == AppErrorCode.mergeStale)
                          TextButton(
                            onPressed: busy
                                ? null
                                : () => run(() async {
                                    if (!await confirm(
                                      s.get('mergeDiscardPrompt'),
                                    )) {
                                      return;
                                    }
                                    await widget.repository.drafts.discard(
                                      widget
                                          .repository
                                          .store
                                          .root
                                          .absolute
                                          .path,
                                      failedPath!,
                                    );
                                    await refresh();
                                    final file = files
                                        .where((f) => f.path == failedPath)
                                        .firstOrNull;
                                    if (file != null) await select(file);
                                  }),
                            child: Text(s.get('mergeDiscardDraft')),
                          ),
                        if (doc != null) ...[
                          const Divider(),
                          SelectableText(
                            doc.snapshot.path,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                          if (doc.applied)
                            Text(s.get('mergeApplied'))
                          else if (doc.prepared)
                            Text(s.get('mergeFrozen')),
                          Wrap(
                            spacing: 4,
                            children: [
                              TextButton(
                                onPressed: busy
                                    ? null
                                    : () => fullResult(readOnly: true),
                                child: Text(s.get('mergePreview')),
                              ),
                              TextButton(
                                onPressed: busy
                                    ? null
                                    : () => fullResult(
                                        readOnly: true,
                                        markdown: true,
                                      ),
                                child: Text(s.get('mergeMarkdownPreview')),
                              ),
                              TextButton(
                                onPressed: editable
                                    ? () => fullResult(readOnly: false)
                                    : null,
                                child: Text(s.get('mergeEditFull')),
                              ),
                              TextButton(
                                onPressed: busy ? null : () => run(flush),
                                child: Text(s.get('mergeBackup')),
                              ),
                              FilledButton(
                                onPressed:
                                    busy ||
                                        doc.applied ||
                                        session!.unresolved != 0
                                    ? null
                                    : () => run(apply),
                                child: Text(s.get('mergeApply')),
                              ),
                            ],
                          ),
                          Row(
                            children: [
                              IconButton(
                                tooltip: s.get('mergePrevious'),
                                onPressed: navigation.indexOf(active) > 0
                                    ? () => jump(
                                        navigation[navigation.indexOf(active) -
                                            1],
                                      )
                                    : null,
                                icon: const Icon(Icons.chevron_left),
                              ),
                              Expanded(
                                child: Text(
                                  s
                                      .get('mergeProgress')
                                      .replaceAll(
                                        '{current}',
                                        '${navigation.indexOf(active) + 1}',
                                      )
                                      .replaceAll(
                                        '{total}',
                                        '${navigation.length}',
                                      )
                                      .replaceAll(
                                        '{unresolved}',
                                        '${session!.unresolved}',
                                      ),
                                  textAlign: TextAlign.center,
                                ),
                              ),
                              IconButton(
                                tooltip: s.get('mergeNext'),
                                onPressed:
                                    navigation.indexOf(active) + 1 <
                                        navigation.length
                                    ? () => jump(
                                        navigation[navigation.indexOf(active) +
                                            1],
                                      )
                                    : null,
                                icon: const Icon(Icons.chevron_right),
                              ),
                            ],
                          ),
                          // One scroll surface aligns rows across all three panes. Blank
                          // layout space never becomes text, a selection or exported data.
                          for (final i
                              in wide
                                  ? List.generate(
                                      session.blocks.length,
                                      (i) => i,
                                    )
                                  : [active])
                            block(i, wide, editable),
                        ],
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget block(int index, bool wide, bool editable) {
    final session = document!.session;
    final b = session.blocks[index];
    int line(String? Function(MergeBlock) side) =>
        1 +
        session.blocks
            .take(index)
            .fold(
              0,
              (sum, b) =>
                  sum + RegExp(r'\r\n|\r|\n').allMatches(side(b) ?? '').length,
            );
    Widget side(String key, String? value, int line) => _MergeSide(
      label: s
          .get('mergeRange')
          .replaceAll('{side}', s.get(key))
          .replaceAll('{line}', '$line'),
      text: value,
      base: b.base,
      firstLine: line,
      strings: s,
    );
    final ours = side('mergeOurs', b.ours, line((b) => b.ours));
    final theirs = side('mergeTheirs', b.theirs, line((b) => b.theirs));
    final result = _MergeInput(
      key: ValueKey('result-${blockKey(index)}'),
      value: b.result,
      enabled: editable,
      label: s
          .get('mergeRange')
          .replaceAll('{side}', s.get('mergeResult'))
          .replaceAll('{line}', '${line((b) => b.result)}'),
      missing: s.get('mergeMissing'),
      empty: s.get('mergeEmpty'),
      firstLine: line((b) => b.result),
      onChanged: (text) => changed((m) => m.edit(index, text)),
    );
    return Padding(
      key: anchors.putIfAbsent(blockKey(index), GlobalKey.new),
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (!wide && index > 0)
            _MergeSide(
              label: s.get('mergeContext'),
              text: session.blocks[index - 1].result,
              base: session.blocks[index - 1].result,
              firstLine:
                  line((b) => b.result) -
                  RegExp(r'\r\n|\r|\n')
                      .allMatches(session.blocks[index - 1].result ?? '')
                      .length,
              strings: s,
            ),
          ExpansionTile(
            title: Text('${s.get('mergeBase')} · ${b.baseStartLine + 1}'),
            children: [
              _MergeSide(
                label: s.get('mergeBase'),
                text: b.base,
                base: b.base,
                firstLine: b.baseStartLine + 1,
                strings: s,
              ),
            ],
          ),
          if (wide)
            _MergeConnections(
              enabled: b.conflict,
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: ours),
                  const SizedBox(width: 10),
                  Expanded(child: result),
                  const SizedBox(width: 10),
                  Expanded(child: theirs),
                ],
              ),
            )
          else ...[
            ours,
            theirs,
            result,
            if (index + 1 < session.blocks.length)
              _MergeSide(
                label: s.get('mergeContext'),
                text: session.blocks[index + 1].result,
                base: session.blocks[index + 1].result,
                firstLine:
                    line((b) => b.result) +
                    RegExp(r'\r\n|\r|\n').allMatches(b.result ?? '').length,
                strings: s,
              ),
          ],
          if (b.conflict)
            Wrap(
              spacing: 2,
              children: [
                for (final choice in <Resolution, String>{
                  Resolution.ours: 'mergeOurs',
                  Resolution.theirs: 'mergeTheirs',
                  if (b.ours != null && b.theirs != null) ...{
                    Resolution.oursFirst: 'mergeOursFirst',
                    Resolution.theirsFirst: 'mergeTheirsFirst',
                  },
                  Resolution.manual: 'mergeManual',
                  Resolution.unresolved: 'mergeReset',
                }.entries)
                  TextButton(
                    key: ValueKey('merge-$index-${choice.key.name}'),
                    onPressed: editable
                        ? () => changed((m) => m.resolve(index, choice.key))
                        : null,
                    child: Text(s.get(choice.value)),
                  ),
                Icon(
                  b.status == Resolution.unresolved
                      ? Icons.pending_outlined
                      : Icons.check_circle_outline,
                  semanticLabel: s.get(
                    b.status == Resolution.unresolved
                        ? 'mergeReset'
                        : 'mergeManual',
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }
}
