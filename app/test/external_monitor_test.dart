import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/files/external_monitor.dart';

import 'support/isolated_workspace.dart';

void main() {
  late IsolatedWorkspace fixture;
  late File file;
  late ExternalMonitor monitor;
  final observed = <String?>[];
  Future<void> waitFor(bool Function() ready) async {
    final elapsed = Stopwatch()..start();
    while (!ready()) {
      if (elapsed.elapsed > const Duration(seconds: 4)) {
        fail('Timed out waiting for stable change, observed $observed');
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  }

  Future<void> start() async {
    monitor = ExternalMonitor(
      file: file,
      onStable: () async {
        observed.add(await file.exists() ? await file.readAsString() : null);
      },
    );
    await waitFor(() => observed.isNotEmpty);
    expect(observed, ['base']);
    observed.clear();
  }

  setUp(() async {
    observed.clear();
    fixture = await IsolatedWorkspace.create();
    file = await File('${fixture.store.root.path}/note.md')
        .writeAsString('base');
  });
  tearDown(() async {
    monitor.dispose();
    await fixture.dispose();
  });

  test('unrelated files and idle polls do not request content reads', () async {
    await start();
    final generation = monitor.generation;
    await File('${file.parent.path}/other.md').writeAsString('elsewhere');
    await Future<void>.delayed(const Duration(milliseconds: 1000));
    expect(monitor.generation, generation);
    expect(observed, isEmpty);
    monitor.recheck();
    monitor.recheck();
    expect(monitor.generation, greaterThan(generation));
    await waitFor(() => observed.isNotEmpty);
    expect(observed, ['base']);
  });

  test('same-size replacement with original mtime is detected', () async {
    await start();
    final timestamp = await file.lastModified();
    final temp = await File('${file.path}.tmp').writeAsString('next');
    await temp.setLastModified(timestamp);
    await temp.rename(file.path);
    await waitFor(() => observed.isNotEmpty);
    expect(observed, ['next']);
    expect(monitor.movedTo, isNull);
  });

  test(
    'same length in-place write can restore the original timestamp',
    () async {
      await start();
      final timestamp = await file.lastModified();
      await file.writeAsString('edit', flush: true);
      await file.setLastModified(timestamp);
      await waitFor(() => observed.isNotEmpty);
      expect(observed, ['edit']);
    },
  );

  test('renamed path is never guessed from a nearby new file', () async {
    await start();
    final renamed = await file.rename('${file.parent.path}/renamed.md');
    await File('${file.parent.path}/unrelated.md').writeAsString('base');
    await waitFor(() => observed.contains(null));
    // Some backends split rename into unpaired delete and create events.
    if (monitor.movedTo != null) {
      expect(
        await FileSystemEntity.identical(monitor.movedTo!, renamed.path),
        isTrue,
      );
    }
    await file.writeAsString('restored');
    await waitFor(() => observed.contains('restored'));
    expect(monitor.movedTo, isNull);
  });

  test('polling finds a file whose parent was missing at startup', () async {
    file = File('${fixture.store.root.path}/nested/note.md');
    monitor = ExternalMonitor(
      file: file,
      onStable: () async {
        observed.add(await file.exists() ? await file.readAsString() : null);
      },
    );
    await waitFor(() => observed.contains(null));
    await file.parent.create();
    await file.writeAsString('available');
    await waitFor(() => observed.contains('available'));
  });

  test('burst, temporary truncation and delete-create are coalesced', () async {
    await start();
    await file.writeAsString('part');
    await Future<void>.delayed(const Duration(milliseconds: 60));
    await file.writeAsString('');
    await Future<void>.delayed(const Duration(milliseconds: 320));
    await file.delete();
    await Future<void>.delayed(const Duration(milliseconds: 320));
    await file.writeAsString('final');
    await waitFor(() => observed.isNotEmpty);
    expect(observed, ['final']);
  });

  test(
    'persistent empty file and deletion eventually reach the owner',
    () async {
      await start();
      await file.writeAsString('');
      await waitFor(() => observed.isNotEmpty);
      expect(observed, ['']);
      await file.delete();
      await waitFor(() => observed.contains(null));
      expect(observed, ['', null]);
    },
  );

  test(
    'callback retry, serial recheck and disposal protect stale work',
    () async {
      final entered = Completer<void>();
      final release = Completer<void>();
      var calls = 0;
      monitor = ExternalMonitor(
        file: file,
        onStable: () async {
          calls++;
          if (calls == 1) throw const FileSystemException('locked');
          if (calls == 2) {
            entered.complete();
            await release.future;
          }
        },
      );
      await entered.future.timeout(const Duration(seconds: 4));
      final generation = monitor.generation;
      monitor.recheck();
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(calls, 2);
      expect(monitor.generation, greaterThan(generation));
      release.complete();
      await waitFor(() => calls == 3);
      monitor.recheck();
      monitor.dispose();
      await file.writeAsString('after disposal');
      await Future<void>.delayed(const Duration(milliseconds: 650));
      expect(calls, 3);
    },
  );
}
