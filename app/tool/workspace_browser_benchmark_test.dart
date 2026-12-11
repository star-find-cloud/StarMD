import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_browser.dart';

import '../test/support/isolated_workspace.dart';

/// Opt-in real-filesystem benchmark. Run with flutter test --no-pub
/// tool/workspace_browser_benchmark_test.dart on the Windows host.
class _MeteredStore extends DocumentStore {
  _MeteredStore(super.root, super.queue);
  int enumerations = 0;
  int previews = 0;

  @override
  Stream<FileSystemEntity> listEntries(Directory directory) {
    enumerations++;
    return super.listEntries(directory);
  }

  @override
  Future<String> preview(String path) {
    previews++;
    return super.preview(path);
  }
}

void main() {
  test('root publication and wide expansion on layered real workspaces', () async {
    final fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    final tree = Directory(p.join(fixture.store.root.path, 'tree'))
      ..createSync();
    var populated = 0;
    for (final count in [10000, 100000]) {
      while (populated < count) {
        final bucket = Directory(
          p.join(tree.path, 'bucket-${populated ~/ 10000}'),
        )..createSync();
        for (var i = 0; i < 10000; i++) {
          // A wide all-Markdown branch exercises 10k renderable siblings.
          // Nine mixed branches model repositories containing code/assets.
          final ext = populated == 0 || i % 100 == 0 ? 'md' : 'txt';
          File(p.join(bucket.path, 'note-$i.$ext')).createSync();
        }
        populated += 10000;
      }
      final store = _MeteredStore(fixture.store.root, fixture.store.queue);
      final browser = WorkspaceBrowser(store);
      try {
        final timer = Stopwatch()..start();
        await browser.load('');
        final rootUs = timer.elapsedMicroseconds;
        expect(store.enumerations, 1);
        expect(store.previews, 0);
        await browser.load('tree');
        timer.reset();
        await browser.load('tree/bucket-0');
        final wideUs = timer.elapsedMicroseconds;
        expect(browser.page('tree/bucket-0')!.files, hasLength(10000));
        final beforeRepeat = store.enumerations;
        timer.reset();
        await browser.load('tree/bucket-0');
        final repeatUs = timer.elapsedMicroseconds;
        expect(store.enumerations, beforeRepeat);
        expect(store.previews, 0);
        for (final path in browser.page('tree/bucket-0')!.files.take(8)) {
          await browser.preview(path);
        }
        expect(store.previews, 8);
        await browser.discover();
        final markdownCount = 10000 + (count - 10000) ~/ 100;
        expect(browser.files, hasLength(markdownCount));
        final candidateEnums = store.enumerations;
        store.enumerations = 0;
        store.previews = 0;
        timer.reset();
        final listing = await store.scan();
        final scanMs = timer.elapsedMilliseconds;
        for (final path in listing.files) {
          await store.preview(path);
        }
        final legacyMs = timer.elapsedMilliseconds;
        expect(store.previews, markdownCount);
        // ignore: avoid_print
        print(
          'WORKSPACE_BROWSER_COMPARE files=$count md=$markdownCount rootUs=$rootUs rootEnums=1 '
          'rootPreviews=0 wideRows=10000 wideUs=$wideUs repeatUs=$repeatUs '
          'repeatEnums=0 eightCardsPreviews=8 fullDiscoveryEnums=$candidateEnums '
          'legacyScanMs=$scanMs legacyScanAndPreviewsMs=$legacyMs '
          'legacyEnums=${store.enumerations} legacyPreviews=${store.previews}',
        );
      } finally {
        browser.dispose();
      }
    }
  }, timeout: const Timeout(Duration(minutes: 30)));
}
