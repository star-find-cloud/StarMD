import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/merge/merge_session.dart';

import 'support/isolated_workspace.dart';
import 'support/merge_fixture.dart';

void main() => mergeRepositoryTests();
void mergeRepositoryTests({bool native = false}) {
  void check(String name, Future<void> Function(MergeFixture) action) {
    Future<void> body() async {
      final w = await IsolatedWorkspace.create();
      try {
        await action(MergeFixture(w));
      } finally {
        await w.dispose();
      }
    }

    if (native) {
      testWidgets(name, (tester) async {
        await tester.runAsync(body);
      });
    } else {
      test(name, body);
    }
  }

  Matcher error(AppErrorCode code) =>
      isA<AppError>().having((e) => e.code, 'code', code);
  check(
    'real stages, Unicode exact Index, restored history and verified two-parent commit',
    (f) async {
      await f.diverge();
      final service = f.service;
      final plan = await service.plan();
      expect(plan.head, f.ours);
      expect(plan.theirs, f.theirs);
      await service.start(plan);
      final files = await service.files();
      expect(files, hasLength(1));
      final snap = files.single;
      expect(snap.supported, true);
      final unmerged = await f.git(['ls-files', '-u', '--', 'a.md']);
      for (var i = 0; i < 3; i++) {
        expect(unmerged, contains('${snap.stages[i]!.oid} ${i + 1}\ta.md'));
      }
      final doc = await service.open(snap);
      for (var i = 0; i < doc.session.blocks.length; i++) {
        if (doc.session.blocks[i].conflict) {
          doc.session.resolve(i, Resolution.oursFirst);
        }
      }
      final result = doc.session.finish();
      expect(result, startsWith('\ufeff'));
      expect(result, contains('甲 👩‍💻\n乙\n'));
      await service.backup(doc);
      final restored = await f.service.open((await f.service.files()).single);
      expect(restored.session.canUndo, true);
      restored.session.undo();
      expect(restored.session.unresolved, 1);
      restored.session.redo();
      await f.service.apply(restored);
      expect(await f.git(['ls-files', '-u', '--', 'a.md']), isEmpty);
      final indexResult = await Process.run('git', [
        '-C',
        f.root,
        'show',
        ':a.md',
      ], stdoutEncoding: null);
      expect(indexResult.stdout, utf8.encode(result!));
      expect(await File('${f.root}/a.md').readAsBytes(), utf8.encode(result));
      final commit = await service.commitPlan();
      final id = await service.commit(
        commit,
        'Synthetic',
        'test@example.invalid',
        'resolved',
      );
      expect(
        await f.git(['rev-list', '--parents', '-n', '1', 'HEAD']),
        '$id ${f.ours} ${f.theirs}',
      );
      expect(await service.inProgress(), false);
      expect(await f.git(['status', '--porcelain=v1']), isEmpty);
      await f.git(['fsck', '--full']);
      // Simulate process exit between durable commit and native state cleanup.
      await File('${f.root}/.git/MERGE_HEAD').writeAsString('${f.theirs}\n');
      await File('${f.root}/.git/MERGE_MSG')
          .writeAsString('interrupted cleanup\n');
      await expectLater(
        service.commitPlan(),
        throwsA(error(AppErrorCode.mergeCleanupRequired)),
      );
      await service.recoverCleanup();
      expect(await f.git(['rev-parse', 'HEAD']), id);
      expect(await service.inProgress(), false);
      final evidence = Platform.environment['STARMDS_EVIDENCE'];
      if (evidence != null) {
        await File('$evidence/merge-result.json').writeAsString(
          jsonEncode({
            'pid': pid,
            'inputStages': unmerged,
            'resultBytes': utf8.encode(result),
            'commit': id,
            'parents': [f.ours, f.theirs],
            'fsck': 'passed',
            'cleanupRetainedCommit': true,
          }),
        );
      }
    },
  );
  check('Index lock failure retains exact Result and retries after reopening', (
    f,
  ) async {
    await f.diverge();
    final service = f.service;
    await service.start(await service.plan());
    final doc = await service.open((await service.files()).single);
    for (var i = 0; i < doc.session.blocks.length; i++) {
      if (doc.session.blocks[i].conflict) {
        doc.session.resolve(i, Resolution.theirs);
      }
    }
    final lock = File('${f.root}/.git/index.lock');
    await lock.writeAsString('external lock');
    await expectLater(
      service.apply(doc),
      throwsA(error(AppErrorCode.mergeIndexUpdateFailed)),
    );
    expect(
      await File('${f.root}/a.md').readAsBytes(),
      utf8.encode(doc.session.finish()!),
    );
    expect(await f.git(['ls-files', '-u']), isNotEmpty);
    await lock.delete();
    final restored = await f.service.open((await f.service.files()).single);
    expect(restored.prepared, true);
    await f.service.apply(restored);
    expect(await f.git(['ls-files', '-u']), isEmpty);
    await f.service.apply(restored); // Idempotent post-stage recovery.
  });
  check(
    'external disk/stage edits and stale commit confirmations preserve all data',
    (f) async {
      await f.diverge();
      final service = f.service;
      await service.start(await service.plan());
      final doc = await service.open((await service.files()).single);
      for (var i = 0; i < doc.session.blocks.length; i++) {
        if (doc.session.blocks[i].conflict) {
          doc.session.resolve(i, Resolution.ours);
        }
      }
      await f.write('a.md', 'external');
      await expectLater(
        service.apply(doc),
        throwsA(error(AppErrorCode.mergeStale)),
      );
      expect(await File('${f.root}/a.md').readAsString(), 'external');
      await File('${f.root}/a.md')
          .writeAsBytes(base64Decode(doc.snapshot.disk!));
      await service.apply(doc);
      final plan = await service.commitPlan();
      await f.write('b.md', 'externally staged');
      await f.git(['add', 'b.md']);
      await expectLater(
        service.commit(plan, 'Synthetic', 'test@example.invalid', 'bad'),
        throwsA(error(AppErrorCode.mergeStale)),
      );
      expect(await f.git(['rev-parse', 'HEAD']), f.ours);
      expect(await f.git(['show', ':b.md']), 'externally staged');
    },
  );
  check(
    'delete and empty blob are distinct, unresolved and binary remain untouched',
    (f) async {
      await f.diverge(
        base: {'delete.md': 'base', 'empty.md': 'base', 'binary.md': 'a\x00b'},
        left: {'delete.md': 'ours', 'empty.md': null, 'binary.md': 'l\x00b'},
        right: {'delete.md': null, 'empty.md': '', 'binary.md': 'r\x00b'},
      );
      final service = f.service;
      await service.start(await service.plan());
      final files = await service.files();
      expect(files, hasLength(3));
      final binary = files.singleWhere((f) => f.path == 'binary.md');
      expect(binary.supported, false);
      await expectLater(
        service.open(binary),
        throwsA(error(AppErrorCode.mergeUnsupported)),
      );
      for (final name in ['delete.md', 'empty.md']) {
        final doc = await service.open(
          files.singleWhere((f) => f.path == name),
        );
        expect(doc.session.unresolved, 1);
        expect(doc.session.finish, throwsStateError);
        doc.session.resolve(0, Resolution.theirs);
        await service.apply(doc);
      }
      expect(await File('${f.root}/delete.md').exists(), false);
      expect(await File('${f.root}/empty.md').readAsBytes(), isEmpty);
      expect(await f.git(['ls-files', '--stage', '--', 'delete.md']), isEmpty);
      expect(
        await f.git(['ls-files', '--stage', '--', 'empty.md']),
        contains(' 0\tempty.md'),
      );
      await expectLater(
        service.commitPlan(),
        throwsA(error(AppErrorCode.mergeUnresolved)),
      );
    },
  );
  check(
    'unknown recovery version is retained and blocks write without touching worktree',
    (f) async {
      await f.diverge();
      final service = f.service;
      await service.start(await service.plan());
      final before = await File('${f.root}/a.md').readAsBytes();
      await service.drafts.file.parent.create(recursive: true);
      const invalid = '{"version":99,"documents":[]}';
      await service.drafts.file.writeAsString(invalid);
      await expectLater(
        service.open((await service.files()).single),
        throwsA(error(AppErrorCode.mergeDraftIncompatible)),
      );
      expect(await service.drafts.file.readAsString(), invalid);
      expect(await File('${f.root}/a.md').readAsBytes(), before);
    },
  );
  check('changed Index stages and unsupported symlink modes are preserved', (
    f,
  ) async {
    await f.diverge();
    final service = f.service;
    await service.start(await service.plan());
    final doc = await service.open((await service.files()).single);
    for (var i = 0; i < doc.session.blocks.length; i++) {
      if (doc.session.blocks[i].conflict) {
        doc.session.resolve(i, Resolution.ours);
      }
    }
    final before = await File('${f.root}/a.md').readAsBytes();
    final oid = doc.snapshot.stages[2]!.oid;
    await f.git(['update-index', '--add', '--cacheinfo', '100644,$oid,a.md']);
    await expectLater(
      service.apply(doc),
      throwsA(error(AppErrorCode.mergeStale)),
    );
    expect(await File('${f.root}/a.md').readAsBytes(), before);
    final lines = [
      for (var i = 0; i < 3; i++)
        '${i == 1 ? 120000 : 100644} ${doc.snapshot.stages[i]!.oid} ${i + 1}\ta.md',
    ].join('\n');
    final process = await Process.start('git', [
      '-C',
      f.root,
      'update-index',
      '--index-info',
    ]);
    process.stdin.writeln('0 ${'0' * 40}\ta.md');
    process.stdin.writeln(lines);
    await process.stdin.close();
    expect(await process.exitCode, 0);
    final file = (await service.files()).single;
    expect(file.supported, false);
    await expectLater(
      service.open(file),
      throwsA(error(AppErrorCode.mergeUnsupported)),
    );
    expect(await File('${f.root}/a.md').readAsBytes(), before);
    expect(
      await f.git(['ls-files', '-u']),
      contains('120000 ${doc.snapshot.stages[1]!.oid} 2\ta.md'),
    );
  });
}
