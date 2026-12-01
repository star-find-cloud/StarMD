import 'dart:io';

import 'package:flutter/material.dart';
import 'package:star_md_git_probe/star_md_git_probe.dart';
import 'package:starmd_editor_probe/editor_probe.dart';
import 'package:starmd_merge_probe/merge_probe.dart';

import 'flark_probe.dart';
import 'probe_strings.dart';

String resolveFixture(String base, String ours, String theirs) {
  final session = MergeSession.fromTexts(
    base: base,
    ours: ours,
    theirs: theirs,
  );
  final block = session.blocks.indexWhere((block) => block.conflict);
  session.resolve(block, Resolution.oursFirst);
  return session.finish()!;
}

class ExperimentPage extends StatelessWidget {
  const ExperimentPage({super.key});

  void _open(BuildContext context, Widget page) =>
      Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => page));

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(ProbeStrings.of(context).experiments)),
    body: ListView(
      padding: const EdgeInsets.all(16),
      children: [
        ListTile(
          leading: const Icon(Icons.edit_note_rounded),
          title: const Text('Markdown'),
          onTap: () =>
              _open(context, const EditorProbePage(fileName: 'Markdown')),
        ),
        ListTile(
          leading: const Icon(Icons.article_outlined),
          title: const Text('Flark'),
          onTap: () => _open(context, const FlarkProbePage()),
        ),
      ],
    ),
  );
}

class GitProbePage extends StatefulWidget {
  const GitProbePage({super.key});

  @override
  State<GitProbePage> createState() => _GitProbePageState();
}

class _GitProbePageState extends State<GitProbePage> {
  bool _running = false;
  String? _report;
  bool _failed = false;

  Future<void> _runGit() async {
    setState(() {
      _running = true;
      _report = null;
      _failed = false;
    });
    try {
      final fixture = await Directory.systemTemp.createTemp('starmd-p0-');
      final result = await runNativeGitProbe(
        fixtureDirectory: fixture,
        resolveText: resolveFixture,
      );
      if (mounted) setState(() => _report = '$result\n${fixture.path}');
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _running = false);
    }
  }

  void _open(Widget page) =>
      Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => page));

  @override
  Widget build(BuildContext context) {
    final strings = ProbeStrings.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Git')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ListTile(
            leading: const Icon(Icons.call_merge_rounded),
            title: Text(strings.mergeTitle),
            onTap: () => _open(const MergeProbePage()),
          ),
          ListTile(
            leading: const Icon(Icons.account_tree_outlined),
            title: Text(strings.gitTitle),
            onTap: _running ? null : _runGit,
          ),
          if (_running)
            LinearProgressIndicator(semanticsLabel: strings.running),
          if (_failed || _report != null)
            ListTile(
              title: Text(strings.result),
              subtitle: SelectableText(_failed ? strings.failed : _report!),
            ),
        ],
      ),
    );
  }
}
