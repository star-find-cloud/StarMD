import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/merge/merge_repository.dart';

import 'isolated_workspace.dart';

class MergeFixture {
  MergeFixture(this.workspace);
  final IsolatedWorkspace workspace;
  String get root => workspace.store.root.path;
  late String ours, theirs;
  MergeRepository get service => MergeRepository(
    workspace.store,
    MergeDraftStore(File('${workspace.container.path}/metadata/merges.json')),
  );
  Future<String> git(List<String> args, {int exitCode = 0}) async {
    final r = await Process.run('git', [
      '-c',
      'user.name=Synthetic',
      '-c',
      'user.email=test@example.invalid',
      '-c',
      'commit.gpgSign=false',
      '-c',
      'core.autocrlf=false',
      '-C',
      root,
      ...args,
    ]);
    expect(
      r.exitCode,
      exitCode,
      reason: 'Fixture Git ${args.first}: ${r.stderr}',
    );
    return (r.stdout as String).trim();
  }

  Future<void> write(String path, String? text) async {
    final file = File('$root/$path');
    if (text == null) {
      if (await file.exists()) await file.delete();
    } else {
      await file.writeAsString(text);
    }
  }

  Future<void> diverge({
    Map<String, String?>? base,
    Map<String, String?>? left,
    Map<String, String?>? right,
  }) async {
    await git(['init', '-b', 'main']);
    await git(['config', 'core.autocrlf', 'false']);
    await write('.gitattributes', '* -text\n');
    for (final e in (base ?? {'a.md': '\ufeff# 标题\r\nbase\n尾  '}).entries) {
      await write(e.key, e.value);
    }
    await git(['add', '.']);
    await git(['commit', '-m', 'base']);
    await git(['branch', 'topic']);
    for (final e in (left ?? {'a.md': '\ufeff# 标题\r\n甲 👩‍💻\n尾  '}).entries) {
      await write(e.key, e.value);
    }
    await git(['add', '-A']);
    await git(['commit', '-m', 'ours']);
    ours = await git(['rev-parse', 'HEAD']);
    await git(['checkout', 'topic']);
    for (final e in (right ?? {'a.md': '\ufeff# 标题\r\n乙\n尾  '}).entries) {
      await write(e.key, e.value);
    }
    await git(['add', '-A']);
    await git(['commit', '-m', 'theirs']);
    theirs = await git(['rev-parse', 'HEAD']);
    await git(['checkout', 'main']);
    await git(['branch', '--set-upstream-to=topic', 'main']);
  }
}
