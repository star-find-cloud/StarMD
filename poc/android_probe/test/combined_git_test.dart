import 'dart:io';

import 'package:android_probe/main.dart' show resolveFixture;
import 'package:flutter_test/flutter_test.dart';
import 'package:star_md_git_probe/star_md_git_probe.dart';

void main() {
  test(
    'native conflict blobs flow through MergeSession into a Git commit',
    () async {
      final fixture = await Directory.systemTemp.createTemp('starmd-combined-');
      addTearDown(() => fixture.delete(recursive: true));
      final report = await runNativeGitProbe(
        fixtureDirectory: fixture,
        resolveText: resolveFixture,
      );
      Future<String> git(List<String> args) async {
        final r = await Process.run('git', [
          '-C',
          '${fixture.path}/clone',
          ...args,
        ]);
        expect(r.exitCode, 0, reason: r.stderr.toString());
        return r.stdout as String;
      }

      expect(await git(['show', 'HEAD:notes.md']), 'ourstheirs');
      final ancestry = (await git(['rev-list', '--parents', '-1', 'HEAD']))
          .trim()
          .split(' ');
      expect(ancestry, hasLength(3));
      expect(report, endsWith(ancestry.first));
      expect(await git(['ls-files', '-u']), isEmpty);
      expect(await git(['status', '--porcelain=v1']), isEmpty);
      await git(['fsck', '--full']);
    },
  );
}
