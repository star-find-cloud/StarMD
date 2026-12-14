import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;

import '../git/repository_service.dart';
import '../l10n/strings.dart';
import 'git_diff_art.dart';
import 'prototype_widgets.dart';

part 'git_diff_preview.dart';

class GitChangesPage extends StatefulWidget {
  const GitChangesPage({
    super.key,
    required this.strings,
    required this.workspace,
    required this.repository,
    required this.error,
    required this.busy,
    required this.locked,
    required this.onBack,
    required this.onRefresh,
    required this.onChange,
  });

  final Strings strings;
  final String workspace;
  final RepositorySnapshot? repository;
  final String? error;
  final bool busy, locked;
  final VoidCallback onBack, onRefresh;
  final void Function(String path, bool staged) onChange;

  @override
  State<GitChangesPage> createState() => _GitChangesPageState();
}

class _GitChangesPageState extends State<GitChangesPage> {
  bool _onlyChanges = false;
  bool _numbers = true;
  final _collapsed = <(bool, String)>{};
  Strings get s => widget.strings;

  @override
  Widget build(BuildContext context) {
    final colors = GitDiffPalette.of(context);
    final repo = widget.repository;
    final gutter = MediaQuery.sizeOf(context).width <= 365 ? 12.0 : 18.0;
    final error =
        widget.error ?? (repo == null && !widget.busy ? s.get('noRepo') : null);
    return ColoredBox(
      color: colors.page,
      child: Column(
        children: [
          ColoredBox(
            color: colors.paper,
            child: SafeArea(
              bottom: false,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 860),
                  child: _header(colors, gutter),
                ),
              ),
            ),
          ),
          if (widget.busy)
            LinearProgressIndicator(
              minHeight: 1,
              color: colors.accent,
              backgroundColor: colors.rule,
            )
          else
            Divider(height: 1, thickness: 1, color: colors.rule),
          Expanded(
            child: SafeArea(
              top: false,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 860),
                  child: SelectionArea(
                    child: CustomScrollView(
                      slivers: [
                        SliverPadding(
                          padding: EdgeInsets.fromLTRB(gutter, 14, gutter, 28),
                          sliver: SliverMainAxisGroup(
                            slivers: [
                              if (error != null)
                                SliverToBoxAdapter(
                                  child: Text(
                                    error,
                                    style: TextStyle(color: colors.ink),
                                  ),
                                )
                              else if (repo != null) ...[
                                ..._group(repo, false, colors),
                                const SliverToBoxAdapter(
                                  child: SizedBox(height: 19),
                                ),
                                ..._group(repo, true, colors),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _header(GitDiffPalette colors, double gutter) {
    final branch = widget.repository?.branch;
    const panel = GitDiffPalette.panel;
    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 4, 8, 0),
          child: SizedBox(
            height: 60,
            child: Row(
              children: [
                SizedBox.square(
                  dimension: 44,
                  child: IconButton(
                    tooltip: MaterialLocalizations.of(context)
                        .backButtonTooltip,
                    onPressed: widget.onBack,
                    icon: Icon(Icons.arrow_back, size: 22, color: colors.ink),
                  ),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Text(
                    s.get('changes'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 21,
                      fontWeight: FontWeight.w700,
                      letterSpacing: -.4,
                      color: colors.ink,
                    ),
                  ),
                ),
                SizedBox.square(
                  dimension: 44,
                  child: IconButton(
                    tooltip: s.get('refresh'),
                    color: colors.ink,
                    disabledColor: colors.track,
                    onPressed: widget.busy ? null : widget.onRefresh,
                    icon: const Icon(Icons.refresh, size: 23),
                  ),
                ),
                SizedBox.square(
                  dimension: 44,
                  child: PopupMenuButton<bool>(
                    key: const ValueKey('git-display-options'),
                    tooltip: s.get('gitDisplayOptions'),
                    icon: Icon(Icons.more_horiz, size: 23, color: colors.ink),
                    position: PopupMenuPosition.under,
                    color: panel.paper,
                    surfaceTintColor: panel.paper,
                    constraints: const BoxConstraints.tightFor(width: 206),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(15),
                      side: BorderSide(color: panel.rule),
                    ),
                    onSelected: (value) => setState(() => _numbers = value),
                    itemBuilder: (context) => [
                      PopupMenuItem(
                        key: const ValueKey('git-line-numbers'),
                        value: !_numbers,
                        child: Semantics(
                          toggled: _numbers,
                          child: Row(
                            children: [
                              Icon(Icons.tag, size: 20, color: panel.ink),
                              const SizedBox(width: 9),
                              Expanded(
                                child: Text(
                                  s.get('gitShowNumbers'),
                                  style: TextStyle(
                                    fontSize: 14,
                                    color: panel.ink,
                                  ),
                                ),
                              ),
                              _switchTrack(panel, _numbers),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.fromLTRB(gutter, 0, gutter, 15),
          child: Row(
            children: [
              Icon(
                Icons.folder_open_outlined,
                size: 17,
                color: colors.secondary,
              ),
              const SizedBox(width: 8),
              Flexible(
                child: Text(
                  widget.workspace,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 14, color: colors.secondary),
                ),
              ),
              if (branch != null) ...[
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Text(
                    '/',
                    style: TextStyle(color: colors.track, fontSize: 15),
                  ),
                ),
                Flexible(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 9,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: colors.soft,
                      borderRadius: BorderRadius.circular(7),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const GitBranchIcon(),
                        const SizedBox(width: 5),
                        Flexible(
                          child: Text(
                            branch,
                            overflow: TextOverflow.ellipsis,
                            maxLines: 1,
                            style: TextStyle(
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                              fontFamily: 'Consolas',
                              height: 19 / 13,
                              color: colors.accent,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Iterable<Widget> _group(
    RepositorySnapshot repo,
    bool staged,
    GitDiffPalette colors,
  ) sync* {
    final paths = staged ? repo.staged : repo.unstaged;
    final changes = staged ? repo.stagedChanges : repo.worktreeChanges;
    yield SliverToBoxAdapter(
      child: Padding(
        padding: const EdgeInsets.only(bottom: 6),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 44),
          child: Row(
            children: [
              Text(
                s.get(staged ? 'staged' : 'unstaged'),
                style: TextStyle(
                  color: colors.ink,
                  fontSize: 17,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(width: 8),
              Container(
                constraints: const BoxConstraints(minWidth: 22),
                padding: const EdgeInsets.symmetric(horizontal: 6),
                decoration: BoxDecoration(
                  color: colors.quiet,
                  borderRadius: BorderRadius.circular(7),
                ),
                child: Text(
                  MaterialLocalizations.of(context).formatDecimal(paths.length),
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 12,
                    height: 21 / 12,
                    fontWeight: FontWeight.w600,
                    color: colors.secondary,
                  ),
                ),
              ),
              if (!staged) ...[
                const SizedBox(width: 6),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: Semantics(
                      toggled: _onlyChanges,
                      child: InkWell(
                        key: const ValueKey('git-only-changes'),
                        onTap: () =>
                            setState(() => _onlyChanges = !_onlyChanges),
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 44),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  s.get('gitOnlyChanges'),
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: colors.secondary,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 9),
                              _switchTrack(colors, _onlyChanges),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
    if (paths.isEmpty) {
      yield SliverToBoxAdapter(
        child: Padding(
          padding: staged
              ? const EdgeInsets.only(top: 22, bottom: 26)
              : const EdgeInsets.only(top: 10, bottom: 15),
          child: Column(
            children: [
              if (staged) ...[const GitEmptyTray(), const SizedBox(height: 12)],
              Text(
                s.get(
                  staged
                      ? 'gitEmptyIndex'
                      : repo.staged.isEmpty
                      ? 'noWorktreeChanges'
                      : 'gitAllStaged',
                ),
                style: TextStyle(
                  color: colors.muted,
                  fontSize: 14,
                  height: 1.5,
                ),
              ),
            ],
          ),
        ),
      );
    }
    for (final path in paths) {
      final id = (staged, path);
      if (path != paths.first) {
        yield const SliverToBoxAdapter(child: SizedBox(height: 12));
      }
      yield _FileCard(
        key: ValueKey('${staged ? 'staged' : 'unstaged'}:$path'),
        path: path,
        staged: staged,
        change: changes[path]!,
        strings: s,
        numbers: _numbers,
        compact: _onlyChanges,
        collapsed: _collapsed.contains(id),
        onToggle: () => setState(() {
          if (!_collapsed.remove(id)) _collapsed.add(id);
        }),
        onAction: widget.busy || widget.locked
            ? null
            : () => widget.onChange(path, staged),
      );
    }
  }
}

Widget _switchTrack(GitDiffPalette colors, bool on) => Container(
  width: 34,
  height: 20,
  padding: const EdgeInsets.all(2.5),
  alignment: on ? Alignment.centerRight : Alignment.centerLeft,
  decoration: BoxDecoration(
    color: on ? colors.accent : colors.track,
    borderRadius: BorderRadius.circular(15),
  ),
  child: DecoratedBox(
    decoration: BoxDecoration(
      color: on ? colors.onAccent : colors.paper,
      shape: BoxShape.circle,
    ),
    child: const SizedBox.square(dimension: 15),
  ),
);
