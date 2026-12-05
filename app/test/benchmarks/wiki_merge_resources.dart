// Run explicitly with flutter test --no-pub test/benchmarks/wiki_merge_resources.dart.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/files/document_store.dart';
import 'package:starmd/wiki/wiki_history.dart';
import 'package:starmd/wiki/wiki_store.dart';
import 'package:starmd/wiki/wiki_workspace.dart';

import '../wiki_history_test.dart' show rule;
import '../wiki_workspace_test.dart' show wikiTestGit;

int _diskBytes(Directory root) {
  var total = 0;
  void count(Directory dir) {
    try {
      for (final entry in dir.listSync(followLinks: false)) {
        if (entry is Directory) count(entry);
        if (entry is File) {
          try {
            total += entry.lengthSync();
          } on FileSystemException {
            // Atomic publication can replace a temporary file mid-sample.
          }
        }
      }
    } on FileSystemException {
      // A completed review can remove an entire temporary directory.
    }
  }

  count(root);
  return total;
}

void _sample((String, SendPort) args) {
  final root = Directory(args.$1);
  final baseDisk = _diskBytes(root);
  final baseRss = ProcessInfo.currentRss;
  var peakDisk = baseDisk, peakRss = baseRss, samples = 0;
  void sample() {
    peakDisk = max(peakDisk, _diskBytes(root));
    peakRss = max(peakRss, ProcessInfo.currentRss);
    samples++;
  }

  final commands = ReceivePort();
  args.$2.send(commands.sendPort);
  final timer = Timer.periodic(
    const Duration(milliseconds: 20),
    (_) => sample(),
  );
  commands.listen((_) {
    timer.cancel();
    sample();
    args.$2.send({
      'samples': samples,
      'rss_start_bytes': baseRss,
      'rss_peak_bytes': peakRss,
      'extra_disk_peak_bytes': peakDisk - baseDisk,
    });
    commands.close();
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final (name, rows, historyLength, fallback) in [
    ('large_sparse', 6000, 0, false),
    ('long_history', 20, 1000, false),
    ('git_ancestor', 1000, 0, true),
  ]) {
    test(name, () async {
      final root = Directory.systemTemp.createTempSync('starmd-resource-');
      addTearDown(() => root.deleteSync(recursive: true));
      final a = Directory(p.join(root.path, 'a'))..createSync();
      final b = Directory(p.join(root.path, 'b'));
      final private = Directory(p.join(root.path, 'private'));
      final local = WikiWorkspace(DocumentStore(a, WorkspaceQueue()), private);
      await wikiTestGit(a, ['init', '-b', 'main']);
      final source = File(p.join(root.path, 'seed.sqlite'));
      final store = await WikiStore.open(source, create: true);
      final snapshot = File(p.join(a.path, wikiSnapshotPath));
      snapshot.parent.createSync(recursive: true);
      final paragraph = '规则正文' * 24;
      try {
        final history = WikiHistory(store);
        history.write(history.head, {
          for (var i = 0; i < rows; i++) 'r$i': rule('r$i', '$i$paragraph'),
        });
        for (var i = 0; i < historyLength; i++) {
          history.write(history.head, {'revised': rule('revised', '$i')});
        }
        await store.snapshot(snapshot);
      } finally {
        store.close();
      }
      source.deleteSync();
      await wikiTestGit(a, ['add', wikiSnapshotPath]);
      await wikiTestGit(a, ['commit', '-m', 'base']);
      await wikiTestGit(root, ['clone', '--no-local', a.path, b.path]);
      final peer = WikiWorkspace(DocumentStore(b, WorkspaceQueue()), private);
      await local.edit(null, rule('local', 'left'));
      await peer.edit(null, rule('peer', 'right'));
      if (fallback) {
        // Model the legacy schema on a disposable peer fixture.
        final legacy = await WikiStore.open(
          File(p.join(b.path, wikiSnapshotPath)),
          writable: true,
        );
        try {
          legacy.database.execute(
            'PRAGMA foreign_keys=OFF; DROP TABLE wiki_head; '
            'DROP TABLE wiki_revisions; PRAGMA user_version=1;',
          );
        } finally {
          legacy.close();
        }
      }
      await wikiTestGit(a, ['commit', '-am', 'left']);
      await wikiTestGit(b, ['commit', '-am', 'right']);
      await wikiTestGit(a, ['fetch', b.path, 'main']);
      await wikiTestGit(a, ['merge', 'FETCH_HEAD'], conflict: true);

      final inputBytes = snapshot.lengthSync();
      final samples = ReceivePort();
      final worker = await Isolate.spawn(_sample, (
        root.path,
        samples.sendPort,
      ));
      final messages = StreamIterator<dynamic>(samples);
      try {
        await messages.moveNext();
        final stop = messages.current as SendPort;
        final clock = Stopwatch()..start();
        final review = await local.prepare();
        final prepareMs = clock.elapsedMilliseconds;
        try {
          expect(review.plan.usedSnapshot, fallback);
          expect(review.plan.conflicts, isEmpty);
          await local.apply(review, {});
        } finally {
          await review.cancel();
        }
        clock.stop();
        stop.send(true);
        await messages.moveNext();
        final stats = messages.current as Map;
        // Machine-readable evidence for the explicitly invoked benchmark.
        // ignore: avoid_print
        print(
          jsonEncode({
            'scenario': name,
            'initial_rows': rows,
            'extra_revisions': historyLength,
            'input_bytes': inputBytes,
            'prepare_ms': prepareMs,
            'total_ms': clock.elapsedMilliseconds,
            ...stats,
          }),
        );
      } finally {
        await messages.cancel();
        samples.close();
        worker.kill(priority: Isolate.immediate);
      }
      final result = await local.relations();
      expect(result.length, rows + 2 + (historyLength > 0 ? 1 : 0));
      expect(result.map((r) => r.id), containsAll(['local', 'peer']));
      expect(await wikiTestGit(a, ['ls-files', '-u']), isEmpty);
    }, timeout: const Timeout(Duration(minutes: 4)));
  }
}
