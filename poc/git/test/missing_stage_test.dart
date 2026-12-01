import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:git2dart/git2dart.dart';

// Standard Git constructs the conflicts independently from the reader under test.
void main() {
  test(
    'native Index distinguishes absent sides from zero-byte blobs',
    () async {
      final dir = await Directory.systemTemp.createTemp(
        'starmd_partial_index_',
      );
      addTearDown(() => dir.delete(recursive: true));
      Future<String> git(List<String> args, {int expectedExit = 0}) async {
        final proc = await Process.run('git', [
          '-c',
          'user.name=Probe',
          '-c',
          'user.email=probe@example.invalid',
          '-c',
          'commit.gpgSign=false',
          '-c',
          'core.autocrlf=false',
          '-C',
          dir.path,
          ...args,
        ]);
        expect(proc.exitCode, expectedExit, reason: proc.stderr.toString());
        return proc.stdout.toString();
      }

      final removed = File('${dir.path}/removed.md');
      final added = File('${dir.path}/added.md');
      await git(['init', '-b', 'main']);
      await removed.writeAsString('original');
      await git(['add', 'removed.md']);
      await git(['commit', '-m', 'base']);
      await git(['switch', '-c', 'topic']);
      await removed.writeAsString('');
      await added.writeAsString('new');
      await git(['add', 'removed.md', 'added.md']);
      await git(['commit', '-m', 'theirs']);
      await git(['switch', 'main']);
      await git(['rm', 'removed.md']);
      await added.writeAsString('ours');
      await git(['add', 'added.md']);
      await git(['commit', '-m', 'ours']);
      await git(['merge', 'topic'], expectedExit: 1);
      final stageListing = await git(['ls-files', '-u']);
      expect(stageListing, contains(' 2\tadded.md'));
      expect(stageListing, contains(' 1\tremoved.md'));
      final repo = Repository.open(dir.path);
      final index = repo.index;
      try {
        void verify(String path, List<String?> expected) {
          final triple = index.conflict(path);
          final entries = [triple.ancestor, triple.our, triple.their];
          for (int i = 0; i < entries.length; i++) {
            final entry = entries[i];
            if (entry == null) {
              expect(expected[i], isNull);
              expect(stageListing, isNot(contains(' ${i + 1}\t$path')));
              continue;
            }
            final oid = entry.oid;
            final blob = Blob.lookup(repo: repo, oid: oid);
            try {
              expect(entry.stage, i + 1);
              expect(stageListing, contains('${oid.sha} ${i + 1}\t$path'));
              expect(blob.contentBytes, expected[i]!.codeUnits);
            } finally {
              blob.free();
              oid.free();
              entry.free();
            }
          }
        }

        verify('added.md', [null, 'ours', 'new']);
        verify('removed.md', ['original', null, '']);
      } finally {
        index.free();
        repo.free();
      }
    },
  );
}
