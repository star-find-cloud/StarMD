import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:star_md_git_probe/star_md_git_probe.dart';

void main() {
  test(
    'native merge and local clone agree with the standard Git client',
    () async {
      final dir = await Directory.systemTemp.createTemp('starmd_git_test_');
      addTearDown(() => dir.delete(recursive: true));
      final report = await runNativeGitProbe(fixtureDirectory: dir);
      final origin = '${dir.path}/origin';
      final clone = '${dir.path}/clone';
      Future<String> git(String path, List<String> arguments) async {
        final run = await Process.run('git', ['-C', path, ...arguments]);
        expect(run.exitCode, 0, reason: '${arguments.first}: ${run.stderr}');
        return (run.stdout as String).trim();
      }

      final head = await git(clone, ['rev-parse', 'HEAD']);
      expect(report, contains(head));
      expect(await git(origin, ['rev-parse', 'HEAD']), head);
      final parents = (await git(origin, [
        'rev-list',
        '--parents',
        '-1',
        'HEAD',
      ])).split(' ');
      expect(parents, hasLength(3));
      expect(
        await git(origin, ['show', '-s', '--format=%s', parents[1]]),
        'ours',
      );
      expect(await git(origin, ['rev-parse', 'refs/heads/topic']), parents[2]);
      expect(await git(clone, ['show', 'HEAD:notes.md']), 'both');
      for (final repo in [origin, clone]) {
        expect(await git(repo, ['status', '--porcelain=v1']), isEmpty);
        expect(await git(repo, ['ls-files', '-u']), isEmpty);
        await git(repo, ['fsck', '--full']);
      }
    },
  );
}
