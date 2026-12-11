import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/ai/chat_history_store.dart';
import 'package:starmd/core/errors/app_error.dart';

void main() {
  late Directory root, private;
  late ChatHistoryStore store;
  File file(String name) => File(p.join(private.path, name));
  Map<String, dynamic> chat(String id, String text) => {
    'id': id,
    'version': 1,
    'workspace': 'synthetic-workspace',
    'draft': text,
    'turns': <Map<String, dynamic>>[],
  };
  Matcher failure(AppErrorCode code) =>
      throwsA(isA<AppError>().having((e) => e.code, 'code', code));
  setUp(() async {
    root = await Directory.systemTemp.createTemp('starmd-chat-history-');
    private = Directory(p.join(root.path, 'application', 'history'));
    store = ChatHistoryStore(private);
  });
  tearDown(() => root.delete(recursive: true));

  test(
    'a suspended writer cannot block an unrelated private directory',
    () async {
      var paused = true;
      final pending = <void Function()>[];
      final wait = runZoned(
        () => store.load(),
        zoneSpecification: ZoneSpecification(
          scheduleMicrotask: (self, parent, zone, action) {
            if (paused) {
              pending.add(() => parent.scheduleMicrotask(zone, action));
            } else {
              parent.scheduleMicrotask(zone, action);
            }
          },
        ),
      );
      try {
        expect(pending, isNotEmpty);
        final independent = ChatHistoryStore(
          Directory(p.join(root.path, 'independent')),
        );
        expect(
          await independent.load().timeout(const Duration(seconds: 2)),
          isEmpty,
        );
      } finally {
        paused = false;
        for (final resume in pending) {
          resume();
        }
        await wait;
      }
    },
  );

  test('HIST-03 fresh, queued snapshots and a stale second writer', () async {
    expect(await store.load(), isEmpty);
    final other = ChatHistoryStore(private);
    expect(await other.load(), isEmpty);
    final records = [chat('a', '消息一')];
    final first = store.save(records);
    final between = store.load();
    records.single['draft'] = '消息二';
    final second = store.save(records);
    records.single['draft'] = '尚未保存';
    await first;
    expect((await between).single['draft'], '消息一');
    await second;
    await expectLater(
      other.save([chat('b', '过时副本')]),
      failure(AppErrorCode.fileChangedExternally),
    );
    expect(await ChatHistoryStore(private).load(), [chat('a', '消息二')]);
    await other.load();
    await other.save([chat('b', '重新加载后保存')]);
    expect(await store.load(), [chat('b', '重新加载后保存')]);
  });

  test('HIST-03 interrupted mirror-first replacement keeps last committed snapshot', () async {
    await store.load();
    final old = [chat('a', '完整轮次')], newer = [chat('a', '下一轮')];
    await store.save(old);
    final oldPrimary = await file('history.json').readAsBytes();
    await store.save(newer);
    // Disk image immediately before commit: new durable recovery copy, old
    // primary, and a truncated replacement from the interrupted writer.
    await file('history.json').writeAsBytes(oldPrimary, flush: true);
    await file('pending.json').writeAsString('{"truncated":', flush: true);
    final reopened = ChatHistoryStore(private);
    expect(await reopened.load(), old);
    await reopened.save(old);
    expect(await file('pending.json').exists(), isFalse);
    expect(await file('recovery.json').readAsBytes(), oldPrimary);
    // A real I/O failure must not report success or replace the committed file.
    await file('recovery.json').delete();
    final obstacle = Directory(file('recovery.json').path);
    await obstacle.create();
    await expectLater(
      reopened.save(newer),
      failure(AppErrorCode.storageFailed),
    );
    expect(await file('history.json').readAsBytes(), oldPrimary);
    expect(await ChatHistoryStore(private).load(), old);
    await obstacle.delete();
    await reopened.save(newer);
    expect(await ChatHistoryStore(private).load(), newer);
  });

  test('HIST-05 deletion survives damage to primary and never touches the worktree', () async {
    final project = Directory(p.join(root.path, 'project'));
    await project.create();
    final doc = File(p.join(project.path, 'doc.md'));
    await doc.writeAsString('文档原件', flush: true);
    final deleted = chat('old', 'ERASED_HISTORY_SENTINEL');
    final kept = chat('current', 'KEEP_DRAFT');
    await store.load();
    await store.save([deleted, kept]);
    await store.save([kept]);
    for (final entry in await private.list().toList()) {
      expect(
        await File(entry.path).readAsString(),
        isNot(contains('ERASED_HISTORY_SENTINEL')),
      );
    }
    // Valid JSON with edited content but invalid checksum must use the mirror.
    final primary = file('history.json');
    final raw = await primary.readAsString();
    await primary.writeAsString(raw.replaceFirst('KEEP_DRAFT', 'BAD_DRAFT'));
    final recovered = ChatHistoryStore(private);
    expect(await recovered.load(), [kept]);
    await recovered.save([]);
    await primary.delete();
    expect(await ChatHistoryStore(private).load(), isEmpty);
    expect(await doc.readAsString(), '文档原件');
    expect((await project.list().toList()).map((e) => p.basename(e.path)), [
      'doc.md',
    ]);
  });

  test(
    'HIST-03 damaged copies and incompatible versions block writes',
    () async {
      await store.load();
      await store.save([chat('a', '一个轮次')]);
      final primary = file('history.json'), mirror = file('recovery.json');
      final old = await primary.readAsString();
      await primary.writeAsString(
        old.replaceFirst('"version":1', '"version":2'),
      );
      final fresh = ChatHistoryStore(private);
      await expectLater(fresh.load(), failure(AppErrorCode.storageFailed));
      await expectLater(fresh.save([]), failure(AppErrorCode.storageFailed));
      expect(await mirror.readAsString(), old);
      expect(await primary.readAsString(), contains('"version":2'));
      await primary.writeAsBytes([255], flush: true);
      await mirror.writeAsString('{', flush: true);
      await expectLater(fresh.load(), failure(AppErrorCode.storageFailed));
      await expectLater(store.save([]), failure(AppErrorCode.storageFailed));
      expect(await primary.readAsBytes(), [255]);
      expect(await mirror.readAsString(), '{');
    },
  );

  test('HIST-06 cold reads for six conversations of 200 rounds retain first and last', () async {
    final samples = [
      for (var c = 0; c < 6; c++)
        {
          ...chat('s$c', '继续输入$c'),
          'turns': [
            for (var t = 0; t < 200; t++)
              {
                'prompt': '会话$c 问题$t',
                'response': ('第$t 轮的中文测试答复。' * 16),
                'state': 'complete',
              },
          ],
        },
    ];
    await store.load();
    final write = Stopwatch()..start();
    await store.save(samples);
    write.stop();
    final cold = Stopwatch()..start();
    final restored = await ChatHistoryStore(private).load();
    cold.stop();
    expect(restored.length, 6);
    for (var c = 0; c < 6; c++) {
      final record = restored[c];
      expect(record['draft'], '继续输入$c');
      final turns = record['turns'] as List;
      expect(turns.length, 200);
      expect(turns.first['prompt'], '会话$c 问题0');
      expect(turns.last['prompt'], '会话$c 问题199');
    }
    // Synthetic counts and duration only; no user text or workspace paths.
    // ignore: avoid_print
    print(
      'HIST-06 sessions=6 turns=1200 snapshotBytes=${await file('history.json').length()} writeUs=${write.elapsedMicroseconds} coldLoadUs=${cold.elapsedMicroseconds}',
    );
  });
}
