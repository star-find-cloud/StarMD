import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_browser.dart';

import 'support/isolated_workspace.dart';

class _Store extends DocumentStore {
  _Store() : super(Directory.systemTemp, WorkspaceQueue());

  final pages = {
    '': DirectoryPage(['project', 'other'], ['readme.md'], false),
    'project': DirectoryPage(['project/deep'], [], false),
    'project/deep': DirectoryPage([], ['project/deep/note.md'], false),
    'other': DirectoryPage([], [], true),
  };
  final reads = <String, int>{};
  final gates = <String, Completer<void>>{};
  var previewReads = 0;
  var failPreview = false;

  @override
  Future<DirectoryPage> listDirectory(
    String relative, {
    bool Function(String absolutePath)? excludeDirectory,
  }) async {
    reads.update(relative, (n) => n + 1, ifAbsent: () => 1);
    final snapshot = pages[relative];
    final gate = gates[relative];
    if (gate != null) await gate.future;
    if (snapshot == null) throw const AppError(AppErrorCode.storageFailed);
    return snapshot;
  }

  @override
  Future<String> preview(String path) async {
    previewReads++;
    if (failPreview) throw const FileSystemException();
    return 'preview';
  }
}

void main() {
  late _Store store;
  late WorkspaceBrowser browser;
  setUp(() {
    store = _Store();
    browser = WorkspaceBrowser(store);
  });
  tearDown(() => browser.dispose());

  test('refresh does not re-read a removed directory as unreadable', () async {
    await browser.discover();
    store.pages[''] = DirectoryPage(['other', 'updated'], ['readme.md'], false);
    store.pages.remove('project');
    store.pages.remove('project/deep');
    store.pages['updated'] = DirectoryPage([], ['updated/note.md'], false);
    store.pages.remove('other');
    for (var i = 0; i < 2; i++) {
      await browser.refreshIndex(current: () => true);
      await browser.discover();
      expect(browser.files, contains('updated/note.md'));
      expect(browser.unreadableDirectories, ['other']);
    }
    expect(store.reads['project'], 1);
    expect(store.reads['project/deep'], 1);
  });

  test('root, expansion, indexing and preview share work on demand', () async {
    await browser.load('');
    expect(store.reads, {'': 1});
    expect(store.previewReads, 0);
    expect(browser.visibleDirectories(''), isEmpty);
    final gate = store.gates['project'] = Completer();
    final indexing = browser.discover();
    final expansion = browser.load('project');
    gate.complete();
    await Future.wait([indexing, expansion]);
    expect(browser.complete, isTrue);
    expect(store.reads, {'': 1, 'project': 1, 'other': 1, 'project/deep': 1});
    expect(browser.visibleDirectories(''), ['project']);
    expect(browser.visibleDirectories('project'), ['project/deep']);
    expect(browser.emptyDirectories, ['other/']);
    expect(browser.files, contains('project/deep/note.md'));
    expect(store.previewReads, 0);
    await Future.wait([
      browser.preview('readme.md'),
      browser.preview('readme.md'),
    ]);
    await browser.preview('readme.md');
    expect(store.previewReads, 1);
    expect(await browser.preview('../disallowed.md'), isNull);
    expect(store.previewReads, 1);
  });

  test(
    'late discovery cannot restore recycled directory, restore reindexes it',
    () async {
      await browser.load('');
      final gate = store.gates['project'] = Completer();
      final indexing = browser.discover();
      store.pages[''] = DirectoryPage(['other'], ['readme.md'], false);
      browser.remove('project');
      await indexing;
      expect(browser.directories, ['other']);
      expect(browser.files, ['readme.md']);
      gate.complete();
      await Future<void>.delayed(Duration.zero);
      expect(browser.page('project'), isNull);
      expect(browser.visibleDirectories(''), isEmpty);
      final otherReads = store.reads['other'];
      store.pages[''] = DirectoryPage(
        ['other', 'project'],
        ['readme.md'],
        false,
      );
      await browser.refreshParent('project');
      await browser.discover();
      expect(browser.visibleDirectories(''), ['project']);
      expect(browser.files, contains('project/deep/note.md'));
      expect(store.reads['other'], otherReads);
    },
  );

  test(
    'inaccessible branch and preview failure retain distinct completeness',
    () async {
      store.failPreview = true;
      store.pages.remove('project/deep');
      await browser.discover();
      expect(browser.discovered, isTrue);
      expect(browser.complete, isFalse);
      expect(browser.unreadable('project/deep'), isTrue);
      expect(browser.emptyDirectories, ['other/']);
      expect(await browser.preview('readme.md'), isNull);
      store.pages[''] = DirectoryPage(['other'], ['readme.md'], false);
      browser.remove('project');
      await browser.discover();
      expect(browser.complete, isTrue);
      expect(browser.incomplete, isTrue);
      store.failPreview = false;
      await browser.refreshParent('readme.md');
      expect(await browser.preview('readme.md'), 'preview');
      expect(browser.incomplete, isFalse);
    },
  );

  test('root enumeration errors propagate', () async {
    store.pages.clear();
    await expectLater(browser.load(''), throwsA(isA<AppError>()));
    expect(browser.unreadable(''), isTrue);
    expect(browser.emptyDirectories, isEmpty);
  });

  test('batch changes enumerate each affected parent once', () async {
    await browser.discover();
    await browser.preview('readme.md');
    final original = {...store.reads};
    await browser.refreshPaths(['readme.md', 'new.md', 'project/deep/note.md']);
    expect(store.reads[''], original['']! + 1);
    expect(store.reads['project/deep'], original['project/deep']! + 1);
    expect(store.reads['project'], original['project']);
    expect(browser.previewRevision('readme.md'), greaterThan(0));
    await browser.preview('readme.md');
    expect(store.previewReads, 2);
  });

  test(
    'single-level storage respects directory boundaries and physical emptiness',
    () async {
      final fixture = await IsolatedWorkspace.create();
      addTearDown(fixture.dispose);
      final disk = fixture.store;
      for (final name in [
        'visible',
        'empty',
        'hidden',
        '.git',
        '.starmd-save-temp',
      ]) {
        await Directory('${disk.root.path}/$name').create();
      }
      await File('${disk.root.path}/visible/other.txt').create();
      await File('${disk.root.path}/Top.MARKDOWN').create();
      final root = await disk.listDirectory(
        '',
        excludeDirectory: (path) => path.endsWith('hidden'),
      );
      expect(root.directories, ['empty', 'visible']);
      expect(root.files, ['Top.MARKDOWN']);
      final visible = await disk.listDirectory('visible');
      expect(visible.files, isEmpty);
      expect(visible.isEmpty, isFalse);
      expect((await disk.listDirectory('empty')).isEmpty, isTrue);
      for (final path in ['../', '.git', '.starmd-save-temp']) {
        await expectLater(disk.listDirectory(path), throwsA(isA<AppError>()));
      }
    },
  );
}
