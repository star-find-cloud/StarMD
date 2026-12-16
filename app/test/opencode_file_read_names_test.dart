import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/ai/file_tools/opencode_file_read_names.dart';

void main() {
  late Directory root;
  String path(String name) => p.joinAll([root.path, ...name.split('/')]);

  setUp(
    () async => root = await Directory.systemTemp.createTemp('read-names-'),
  );
  tearDown(() => root.delete(recursive: true));

  Future<void> put(String name) async {
    final file = File(path(name));
    await file.parent.create(recursive: true);
    await file.writeAsString('file contents are not part of name resolution');
  }

  Future<FileSystemEntityType> inspectWithoutLinks(String target) async {
    final names = p.split(p.relative(target, from: root.path));
    var current = root.path;
    if (names.length == 1 && names.single == '.') {
      return FileSystemEntity.type(root.path, followLinks: false);
    }
    var type = FileSystemEntityType.notFound;
    for (final name in names) {
      current = p.join(current, name);
      type = await FileSystemEntity.type(current, followLinks: false);
      if (type == FileSystemEntityType.link ||
          type == FileSystemEntityType.notFound) {
        return type;
      }
    }
    return type;
  }

  Future<OpenCodeReadNames> find(
    String name, {
    FutureOr<bool> Function(String)? listParent,
    FutureOr<bool> Function(String)? correct,
    FutureOr<bool> Function(String)? suggest,
    Future<FileSystemEntityType> Function(String)? inspect,
    void Function()? check,
  }) => findOpenCodeReadNames(
    workspaceRoot: root.path,
    missingPath: path(name),
    canListParent: listParent ?? (_) => true,
    canCorrect: correct ?? (_) => true,
    canSuggest: suggest ?? (_) => true,
    inspect: inspect ?? inspectWithoutLinks,
    check: check,
  );

  // plugin/read.ts:132–155,207–216,335–339; tool-read.test.ts:964–1035.
  test(
    'recovers a unique same-folder file using all four lookalikes',
    () async {
      final candidates = <String>{};
      final actual = path(
        'folder/report\u00a0\u2018draft\u2019\u202fconfirmed.md',
      );
      await put('folder/report\u00a0\u2018draft\u2019\u202fconfirmed.md');
      final parents = <String>{};
      final result = await find(
        "folder/report 'draft' confirmed.md",
        listParent: (folder) async {
          parents.add(folder);
          return true;
        },
        correct: (name) async {
          candidates.add(name);
          return true;
        },
        suggest: (_) => fail('a corrected file does not need suggestions'),
      );
      expect(parents, {path('folder')});
      expect(candidates, {actual});
      expect(result.corrected, actual);
      expect(result.suggestions, isEmpty);
    },
  );

  test(
    'a revoked or denied correction does not leak as a suggestion',
    () async {
      await put('report\u202ffinal.txt');
      final calls = <String>[];
      final denial = await find(
        'report final.txt',
        correct: (candidate) {
          calls.add(candidate);
          return false;
        },
        suggest: (_) =>
            fail('do not turn a denied correction into a suggestion'),
      );
      expect(denial.corrected, isNull);
      expect(denial.suggestions, isEmpty);
      expect(calls, [path('report\u202ffinal.txt')]);

      var permitted = true;
      final revoked = await find(
        'report final.txt',
        correct: (_) => permitted,
        inspect: (target) async {
          final type = await inspectWithoutLinks(target);
          if (target.endsWith('\u202ffinal.txt')) permitted = false;
          return type;
        },
      );
      expect(revoked.corrected, isNull);
      expect(revoked.suggestions, isEmpty);
    },
  );

  // tool-read.test.ts:1039–1071.
  test(
    'two normalized file names remain ambiguous even when one is denied',
    () async {
      await put('report\u00a0final.txt');
      await put('report\u202ffinal.txt');
      var considered = 0;
      final names = await find(
        'report final.txt',
        correct: (candidate) {
          considered++;
          return candidate == path('report\u202ffinal.txt');
        },
      );
      expect(names.corrected, isNull);
      expect(names.suggestions, isEmpty);
      expect(considered, 0);
    },
  );

  test(
    'does not correct a directory, an existing file, or case alone',
    () async {
      await Directory(path('report\u00a0final')).create();
      await put('existing report.md');
      await put('existing\u00a0report.md');
      await put('ReadMe.md');
      Future<OpenCodeReadNames> noCorrection(String name) =>
          find(name, correct: (_) => fail('not a recoverable alternate'));
      expect((await noCorrection('report final')).suggestions, isEmpty);
      expect((await noCorrection('existing report.md')).suggestions, isEmpty);
      final caseOnly = await noCorrection('readme.md');
      expect(caseOnly.corrected, isNull);
      if (await inspectWithoutLinks(path('readme.md')) ==
          FileSystemEntityType.notFound) {
        expect(caseOnly.suggestions, [path('ReadMe.md')]);
      } else {
        expect(caseOnly.suggestions, isEmpty);
      }
    },
  );

  // tool-read.test.ts:883–933; only already-authorized names can be disclosed.
  test(
    'suggests authorized same-stem, containing and typo names in source order',
    () async {
      for (final name in [
        'acnfig.ts',
        'cconfig.ts',
        'config.yaml',
        'config.json',
        'unrelated.md',
      ]) {
        await put('project/$name');
      }
      await put('config.ts'); // Never enumerated from the requested folder.
      final hinted = <String>{};
      final names = await find(
        'project/config.ts',
        suggest: (name) async {
          hinted.add(name);
          return name != path('project/config.yaml');
        },
      );
      expect(names.corrected, isNull);
      expect(names.suggestions, [
        path('project/config.json'),
        path('project/cconfig.ts'),
        path('project/acnfig.ts'),
      ]);
      expect(hinted, contains(path('project/config.yaml')));
      expect(hinted, isNot(contains(path('config.ts'))));
      expect(hinted, isNot(contains(path('project/unrelated.md'))));
    },
  );

  test(
    'no read grant for parent or an outside path means no inspection',
    () async {
      await put('secure/report\u00a0final.txt');
      final denied = await find(
        'secure/report final.txt',
        listParent: (path) => false,
        inspect: (_) => fail('denied parent must not be inspected or listed'),
        correct: (_) => fail('denied parent must not reveal file existence'),
        suggest: (_) => fail('denied parent must not reveal filenames'),
      );
      expect(denied.corrected, isNull);
      expect(denied.suggestions, isEmpty);

      final outside = await findOpenCodeReadNames(
        workspaceRoot: root.path,
        missingPath: p.join(root.parent.path, 'outside.txt'),
        canListParent: (_) => fail('no outside permission query'),
        canCorrect: (_) => fail('no outside correction'),
        canSuggest: (_) => fail('no outside suggestions'),
        inspect: (_) => fail('no outside lookup'),
      );
      expect(outside.corrected, isNull);
      expect(outside.suggestions, isEmpty);
    },
  );

  test(
    'never corrects symlinks or enumerates a parent that is a link',
    () async {
      final outside = await Directory.systemTemp.createTemp('symlink-read-');
      addTearDown(() => outside.delete(recursive: true));
      final external = File(p.join(outside.path, 'report\u00a0final.txt'));
      await external.writeAsString('not in this workspace');
      await Link(path('report\u00a0final.txt')).create(external.path);
      await Link(path('linked-folder')).create(outside.path);
      final linkedFile = await find(
        'report final.txt',
        correct: (_) => fail('a link is not a correction'),
      );
      expect(linkedFile.corrected, isNull);
      expect(linkedFile.suggestions, isEmpty);

      final linkedParent = await find(
        'linked-folder/report final.txt',
        correct: (_) => fail('must not discover files under the symlink'),
        suggest: (_) => fail('must not list files under the symlink'),
      );
      expect(linkedParent.corrected, isNull);
      expect(linkedParent.suggestions, isEmpty);
    },
    skip: Platform.isWindows
        ? 'Creating symlinks may require developer mode or elevated privileges.'
        : false,
  );

  test(
    'cancellation after asynchronous parent approval stops resolution',
    () async {
      await put('folder/report\u00a0final.txt');
      final cancelled = StateError('fixture cancelled');
      var stopped = false;
      await expectLater(
        find(
          'folder/report final.txt',
          listParent: (_) async {
            stopped = true;
            return true;
          },
          check: () {
            if (stopped) throw cancelled;
          },
          inspect: (_) => fail('no inspection after cancellation'),
        ),
        throwsA(same(cancelled)),
      );
    },
  );
}
