import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_browser.dart';
import 'package:starmd/files/workspace_references.dart';

void main() {
  late Directory temp;
  late DocumentStore store;
  late WorkspaceBrowser browser;
  late WorkspaceReferences refs;

  Future<void> write(String path, String source) async {
    final file = File('${store.root.path}/$path');
    await file.parent.create(recursive: true);
    await file.writeAsString(source);
  }

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('starmd_local_refs_');
    store = DocumentStore(
      await Directory('${temp.path}/project').create(),
      WorkspaceQueue(),
    );
    browser = WorkspaceBrowser(
      store,
      excludeDirectory: (absolute) =>
          absolute.split(Platform.pathSeparator).contains('hidden'),
    );
    refs = WorkspaceReferences(browser);
  });

  tearDown(() async {
    browser.dispose();
    await temp.delete(recursive: true);
  });

  test('browser finds HTML and scripts lazily without expanding the document inventory', () async {
    await write('notes.md', 'kept');
    await write('assets/scripts/boot.js', 'void 0;');
    await write('assets/readme.txt', 'not indexed');
    await write('prototypes/seat.HTML', '');
    await write('hidden/private.html', '');
    await browser.load('');
    expect(browser.files, ['notes.md']);
    expect(browser.page('assets'), isNull);
    await browser.discover();
    expect(browser.files, ['notes.md']);
    expect(
      browser.resourceFiles,
      unorderedEquals(['assets/scripts/boot.js', 'prototypes/seat.HTML']),
    );
    expect(browser.visibleDirectories(''), ['assets', 'prototypes']);
    expect(browser.visibleDirectories('assets'), ['assets/scripts']);
    expect((await store.scan()).files, ['notes.md']);
    await expectLater(store.open('prototypes/seat.HTML'), throwsA(anything));

    await File('${store.root.path}/assets/scripts/boot.js').delete();
    await browser.refreshParent('assets/scripts/boot.js');
    expect(browser.visibleDirectories(''), ['prototypes']);
  });

  test('Markdown and HTML resolve relative to different owners', () async {
    await write('需求/选座流程.md', '');
    await write('原型/选座.html', '''<script src="./scripts/seats.js"></script>
<!-- <script src="not-a-dependency.js"></script> -->
<script>const example = '<img src="not-parsed.png">';</script>
<link rel="stylesheet" href="missing.css">
<link rel="canonical" href="not-a-dependency.html">
<img src="./ticket.png"/>
<script src="https://example.org/script.js"></script>''');
    await write('原型/scripts/seats.js', 'const seats = 1;');
    await write('原型/ticket.png', '');
    final markdown = await refs.markdownReferences('需求/选座流程.md', '''
# 选座
![[../原型/选座.html]]
![[../原型/丢失.html]]
![[../原型/unrelated.png]]
```md
![[ignored.html]]
```

普通 [链接](sample.html)
''');
    expect(markdown.map((r) => r.status), [
      ReferenceStatus.local,
      ReferenceStatus.missing,
    ]);
    expect(markdown.first.path, '原型/选座.html');
    final html = await refs.htmlDependencies(markdown.first.path!);
    expect(
      html.where((r) => r.status == ReferenceStatus.local).map((r) => r.path),
      unorderedEquals(['原型/scripts/seats.js', '原型/ticket.png']),
    );
    expect(
      html.where((r) => r.status == ReferenceStatus.missing).single.label,
      'missing.css',
    );
    expect(
      html.where((r) => r.status == ReferenceStatus.external).single.path,
      isNull,
    );
  });

  test(
    'reverse references compare workspace paths, not duplicate basenames',
    () async {
      await write('assets/shared.js', 'const value = 1;');
      await write('a/shared.js', 'const value = 2;');
      await write(
        'a/seat.html',
        '<script src="../assets/shared.js?v=1"></script>',
      );
      await write('b/seat.html', '<script src="../a/shared.js"></script>');
      await write(
        'c/seat.html',
        '<script src="../assets/shared.js#code"></script>',
      );
      expect(await refs.readSource('assets/shared.js'), 'const value = 1;');
      final users = await refs.scriptUsers(
        'assets/shared.js',
        current: () => true,
      );
      expect(users.pages, ['a/seat.html', 'c/seat.html']);
      expect(users.incomplete, isFalse);
    },
  );

  test('script preload declarations agree with reverse lookup', () async {
    await write('scripts/shared.js', '');
    await write('pages/modules.html', """
<link rel="MODULEPRELOAD" href="../scripts/shared.js?v=1">
<link rel="preload" as="script" href="../scripts/shared.js#start">
""");
    await write(
      'pages/preload.html',
      '<link rel="preload" as="SCRIPT" href="../scripts/shared.js">',
    );
    await write('pages/unrelated.html', """
<link rel="preload" as="image" href="../scripts/shared.js">
<link rel="canonical" href="../scripts/shared.js">
<!-- <script src="../scripts/shared.js"></script> -->
""");
    expect(
      (await refs.htmlDependencies('pages/modules.html')).map((r) => r.path),
      ['scripts/shared.js', 'scripts/shared.js'],
    );
    final users = await refs.scriptUsers(
      'scripts/shared.js',
      current: () => true,
    );
    expect(users.pages, ['pages/modules.html', 'pages/preload.html']);
    expect(users.incomplete, isFalse);
  });

  test('reverse lookup keeps matches and names the missing page', () async {
    const declaration = '<script src="main.js"></script>';
    await write('main.js', '');
    await write('first.html', declaration);
    await write('removed.html', declaration);
    await browser.discover();
    await File('${store.root.path}/removed.html').delete();
    final users = await refs.scriptUsers('main.js', current: () => true);
    expect(users.pages, ['first.html']);
    expect(users.incomplete, isTrue);
    expect(users.unreadablePages, ['removed.html']);
  });

  test(
    'valid large sources remain readable and their tail can be indexed',
    () async {
      const size = 2 * 1024 * 1024 + 1;
      const scriptTail = '*/ const end = "座位🎟";';
      const htmlTail = '--><script src="main.js"></script>';
      await write('main.js', '/*${'a' * size}$scriptTail');
      await write('end.html', '<!--${'a' * size}$htmlTail');
      expect(await refs.readSource('main.js'), endsWith(scriptTail));
      expect((await refs.htmlDependencies('end.html')).single.path, 'main.js');
      final users = await refs.scriptUsers('main.js', current: () => true);
      expect(users.pages, ['end.html']);
      expect(users.incomplete, isFalse);
    },
  );

  test(
    'a parser format failure is scoped to its page, not to storage',
    () async {
      const fixture = '<p>Sample page</p>';
      await write('main.js', '');
      await write('other.js', '');
      await write('a.html', '<script src="main.js"></script>');
      await write('b.html', fixture);
      await write('c.html', '<link rel="modulepreload" href="main.js">');
      final references = WorkspaceReferences(
        browser,
        parseHtml: (source, {required scriptsOnly}) async {
          if (source == fixture) return compute(_failParsing, null);
          return {'main.js'};
        },
      );

      final users = await references.scriptUsers(
        'main.js',
        current: () => true,
      );
      expect(users.pages, ['a.html', 'c.html']);
      expect(users.incomplete, isTrue);
      expect(users.unparseablePages, ['b.html']);
      expect(users.unreadablePages, isEmpty);

      final noMatches = await references.scriptUsers(
        'other.js',
        current: () => true,
      );
      expect(noMatches.pages, isEmpty);
      expect(noMatches.incomplete, isTrue);
      expect(noMatches.unparseablePages, ['b.html']);

      Future<void> expectError(String path, AppErrorCode code) => expectLater(
        references.htmlDependencies(path),
        throwsA(isA<AppError>().having((error) => error.code, 'code', code)),
      );
      await expectError('b.html', AppErrorCode.htmlDependenciesUnparseable);
      await expectError('missing.html', AppErrorCode.storageFailed);
      expect(await File('${store.root.path}/b.html').readAsString(), fixture);
    },
  );

  test('unexpected parser errors still surface', () async {
    await write('main.js', '');
    await write('page.html', '<p>Sample page</p>');
    final references = WorkspaceReferences(
      browser,
      parseHtml: (source, {required scriptsOnly}) async {
        throw StateError('Injected unexpected failure');
      },
    );
    await expectLater(
      references.scriptUsers('main.js', current: () => true),
      throwsStateError,
    );
  });

  test(
    'out-of-project, single-file and hidden references never become paths',
    () async {
      await write('private.js', 'text');
      await write('hidden/local.js', 'text');
      await File('${temp.path}/neighbor.js').writeAsString('outside');
      for (final (from, target) in [
        ('page.html', '../neighbor.js'),
        ('page.html', '/not-an-authorized-file.js'),
        ('page.html', 'bad-%FF.js'),
        ('page.html', 'hidden/local.js'),
        ('${LinkedDocument.keyPrefix}one', 'private.js'),
        ('/picked/note.md', 'private.js'),
      ]) {
        final result = await refs.resolve(from, target);
        expect(result.status, ReferenceStatus.outsideProject);
        expect(result.path, isNull);
      }
      final remote = await refs.resolve('page.html', '//example.org/script.js');
      expect(remote.status, ReferenceStatus.external);
      expect(remote.path, isNull);
    },
  );

  test(
    'the resource reader retains the store symlink policy',
    () async {
      final external = await File('${temp.path}/elsewhere.js')
          .writeAsString('not read');
      await Link('${store.root.path}/link.js').create(external.path);
      expect(
        (await refs.resolve('page.html', 'link.js')).status,
        ReferenceStatus.outsideProject,
      );
      await expectLater(refs.readSource('link.js'), throwsA(anything));
    },
    skip: Platform.isWindows
        ? 'Windows needs symlink creation privileges'
        : false,
  );
}

Set<String> _failParsing(Null _) =>
    throw const FormatException('Injected parser failure');
