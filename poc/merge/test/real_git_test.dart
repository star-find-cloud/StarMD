import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd_merge_probe/merge_session.dart';

void main() {
  test(
    'independent merge result matches the Git merge-file oracle byte for byte',
    () {
      final fixture = Directory.systemTemp.createTempSync('starmd-oracle-');
      addTearDown(() => fixture.deleteSync(recursive: true));
      const base = '\ufeff# guide\r\nfirst\r\nmiddle\r\nlast';
      final ours = base.replaceFirst('first', '青 🐈');
      final theirs = base.replaceFirst('last', 'last  ');
      for (final item in {
        'base': base,
        'ours': ours,
        'theirs': theirs,
      }.entries) {
        File.fromUri(
          fixture.uri.resolve(item.key),
        ).writeAsStringSync(item.value);
      }
      final oracle = Process.runSync(
        'git',
        ['merge-file', '-p', 'ours', 'base', 'theirs'],
        workingDirectory: fixture.path,
        stdoutEncoding: null,
      );
      expect(oracle.exitCode, 0, reason: oracle.stderr.toString());
      final s = MergeSession.fromTexts(base: base, ours: ours, theirs: theirs);
      expect(utf8.encode(s.finish()!), oracle.stdout as List<int>);
    },
  );
  test(
    'Git conflict stages → edited session → staged result and two-parent commit',
    () {
      final repo = Directory.systemTemp.createTempSync('starmd-merge-');
      addTearDown(() => repo.deleteSync(recursive: true));
      String git(List<String> args, {int code = 0}) {
        final r = Process.runSync(
          'git',
          [
            '-c',
            'core.autocrlf=false',
            '-c',
            'commit.gpgSign=false',
            '-c',
            'user.name=Probe',
            '-c',
            'user.email=probe@example.invalid',
            ...args,
          ],
          workingDirectory: repo.path,
          stdoutEncoding: utf8,
          stderrEncoding: utf8,
        );
        expect(r.exitCode, code, reason: '$args\n' + r.stderr.toString());
        return r.stdout as String;
      }

      const path = 'design.md';
      final file = File.fromUri(repo.uri.resolve(path));
      void commit(String content) {
        file.writeAsStringSync(content);
        git(['add', '--', path]);
        git(['commit', '-qm', 'edit']);
      }

      git(['init', '-q', '-b', 'main']);
      commit('# 指南\r\n旧\r\n<<<<<<< 示例');
      git(['branch', 'topic']);
      commit('# 指南\r\n我方\r\n<<<<<<< 示例');
      final ours = git(['rev-parse', 'HEAD']).trim();
      git(['switch', '-q', 'topic']);
      commit('# 指南\r\n对方\r\n<<<<<<< 示例');
      final theirs = git(['rev-parse', 'HEAD']).trim();
      git(['switch', '-q', 'main']);
      git(['merge', '--no-ff', '--no-edit', 'topic'], code: 1);
      final unmerged = git(['ls-files', '-u', '--', path]);
      final stages = <int, String>{};
      for (final line in const LineSplitter().convert(unmerged)) {
        final match = RegExp(
          r'^100644 ([a-f0-9]+) ([123])\tdesign\.md$',
        ).firstMatch(line)!;
        stages[int.parse(match.group(2)!)] = git([
          'cat-file',
          'blob',
          match.group(1)!,
        ]);
      }
      expect(stages.keys, unorderedEquals([1, 2, 3]));
      file.writeAsStringSync('no markers or source versions here');
      final session = MergeSession.fromTexts(
        base: stages[1],
        ours: stages[2],
        theirs: stages[3],
      );
      expect(session.unresolved, 1);
      final i = session.blocks.indexWhere((b) => b.conflict);
      session.edit(i, '综合 👩‍💻\r\n');
      session.resolve(i, Resolution.manual);
      const expected = '# 指南\r\n综合 👩‍💻\r\n<<<<<<< 示例';
      expect(session.finish(), expected);
      file.writeAsStringSync(session.finish()!);
      git(['add', '--', path]);
      expect(git(['ls-files', '-u']), isEmpty);
      git(['commit', '-qm', 'resolve']);
      expect(
        git([
          'rev-list',
          '--parents',
          '-n',
          '1',
          'HEAD',
        ]).trim().split(' ').skip(1),
        [ours, theirs],
      );
      expect(git(['show', 'HEAD:$path']), expected);
      expect(git(['status', '--porcelain']), isEmpty);
      git(['fsck', '--full']);
    },
  );
}
