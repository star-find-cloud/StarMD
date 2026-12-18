import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/platform_files.dart';
import 'package:starmd/files/workspace_browser.dart';
import 'package:starmd/files/workspace_references.dart';
import 'package:starmd/main.dart' show Home;
import 'package:starmd/ui/workspace_resource_page.dart';

import '../../test/support/isolated_workspace.dart';

void main() {
  late IsolatedWorkspace env;
  late WorkspaceBrowser browser;
  late WorkspaceReferences refs;
  const script = '原型/scripts/seats.js';
  const page = '原型/选座.html';
  final linked = LinkedDocument.fromMap({
    'name': '单独.md',
    'uri': 'content://picker/document/42',
  });

  Future<File> write(String path, String text) async {
    final f = File('${env.store.root.path}/$path');
    await f.parent.create(recursive: true);
    return f.writeAsString(text);
  }

  setUp(() async {
    env = await IsolatedWorkspace.create();
    browser = WorkspaceBrowser(env.store);
    refs = WorkspaceReferences(browser);
    await write(script, 'const seats = [];');
  });

  tearDown(() async {
    browser.dispose();
    await env.dispose();
  });

  test(
    'local and blocked links stay separate, no implicit Markdown authority',
    () async {
      await write('需求/说明.md', '');
      await write(
        page,
        '<script src="./scripts/seats.js?edition=3#main"></script>',
      );
      final links = await refs.markdownReferences('需求/说明.md', '''
![[../原型/选座.html]]
![[../原型/不存在.html]]
![[../../外部.html]]
![[https://example.invalid/外部.html]]

~~~md
![[../示例.html]]
~~~

[普通链接](../普通.html)
''');
      expect(links.map((e) => e.status), [
        ReferenceStatus.local,
        ReferenceStatus.missing,
        ReferenceStatus.outsideProject,
        ReferenceStatus.external,
      ]);
      expect(links.first.path, page);
      expect(links.skip(1).every((e) => e.path == null), isTrue);
      expect((await refs.htmlDependencies(page)).single.path, script);
      await browser.discover();
      expect(browser.files, ['需求/说明.md']);
      expect(browser.resourceFiles, unorderedEquals([page, script]));
    },
  );

  test('single document access never opens a project sibling', () async {
    await write('neighbor.html', '<script src="other.js"></script>');
    final link = (await refs.markdownReferences(
      linked.key,
      '![[neighbor.html]]',
    )).single;
    expect(link.path, isNull);
    expect(link.status, ReferenceStatus.outsideProject);
  });

  test('a directory link cannot extend the workspace', () async {
    final outside = await Directory('${env.container.path}/other').create();
    await File('${outside.path}/local.js').writeAsString('external fixture');
    final link = Link('${env.store.root.path}/alias');
    if (Platform.isWindows) {
      // A local directory junction can be tested without symlink privileges.
      final created = await Process.run(
        'powershell.exe',
        [
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          r'New-Item -ItemType Junction -Path $env:QA_LINK -Target $env:QA_TARGET -ErrorAction Stop | Out-Null',
        ],
        environment: {'QA_LINK': link.path, 'QA_TARGET': outside.path},
      );
      expect(created.exitCode, 0, reason: created.stderr.toString());
    } else {
      await link.create(outside.path);
    }
    try {
      await browser.discover();
      expect(browser.resourceFiles, isNot(contains('alias/local.js')));
      final ref = await refs.resolve(page, '../alias/local.js');
      expect(ref.status, ReferenceStatus.outsideProject);
      expect(ref.path, isNull);
      await expectLater(refs.readSource('alias/local.js'), throwsA(anything));
    } finally {
      await link.delete();
    }
  });

  test('one page counts once even with multiple script declarations', () async {
    await write(page, '''
<link rel="modulepreload" href="scripts/seats.js">
<script src="./scripts/seats.js?v=2"></script>
<script src="./scripts/seats.js#main"></script>
''');
    final users = await refs.scriptUsers(script, current: () => true);
    expect(users.pages, [page]);
    expect(users.incomplete, isFalse);
  });

  for (final (name, tag) in [
    ('direct', '<script src="./scripts/seats.js"></script>'),
    ('modulepreload', '<link rel="modulepreload" href="./scripts/seats.js">'),
    (
      'preload script',
      '<link rel="preload" as="script" href="./scripts/seats.js?v=1">',
    ),
  ]) {
    test(
      'script lists its $name page and excludes unrelated matches',
      () async {
        await write(page, tag);
        await write('旧版/scripts/seats.js', '');
        await write('旧版/选座.html', '<script src="./scripts/seats.js"></script>');
        await write('原型/无关.html', '''
<link rel="canonical" href="./scripts/seats.js">
<link rel="preload" as="image" href="./scripts/seats.js">
<img src="./scripts/seats.js">
<!-- <script src="./scripts/seats.js"></script> -->
''');
        expect((await refs.htmlDependencies(page)).single.path, script);
        final users = await refs.scriptUsers(script, current: () => true);
        expect(users.incomplete, isFalse);
        expect(users.pages, [page]);
      },
    );
  }

  const limit = 2 * 1024 * 1024;
  String html(int bytes) {
    const start = '<!--';
    const end = '--><script src="./scripts/seats.js"></script>';
    return start + 'a' * (bytes - start.length - end.length) + end;
  }

  for (final size in [limit, limit + 1]) {
    test(
      'inspect the final script declaration in $size bytes of HTML',
      () async {
        await write(page, html(size));
        expect((await refs.htmlDependencies(page)).single.path, script);
      },
    );
  }

  test('reverse lookup includes a page just beyond 2 MiB', () async {
    await write(page, html(limit + 1));
    final users = await refs.scriptUsers(script, current: () => true);
    expect(users.pages, [page], reason: 'incomplete=${users.incomplete}');
  });

  test('read the end of a local JS file just beyond 2 MiB', () async {
    const tail = '*/ const finalSeat = 7;';
    final padding = 'a' * (limit - tail.length - 1);
    await write(script, '/*$padding$tail');
    final source = await refs.readSource(script);
    expect(source.endsWith(tail), isTrue);
  });

  Future<void> showScript(WidgetTester t) async {
    await t.runAsync(
      () => t.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          home: WorkspaceResourcePage(
            path: script,
            references: refs,
            current: () => true,
          ),
        ),
      ),
    );
    await waitFor(t, find.byKey(const ValueKey('project-resource-path')));
    final open = find.text('Find references');
    await t.runAsync(() => t.tap(open));
    await t.pump(const Duration(milliseconds: 350));
    await waitFor(t, find.byType(CircularProgressIndicator), absent: true);
  }

  testWidgets('single-document header hides the encoded private locator', (
    t,
  ) async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(filesChannel, null));
    messenger.setMockMethodCallHandler(filesChannel, (call) async {
      if (call.method == 'readLinkedDocument') {
        expect(call.arguments['uri'], linked.source);
        return Uint8List.fromList(utf8.encode('![[neighbor.html]]'));
      }
      if (call.method == 'linkedDocumentMissing') return false;
      throw MissingPluginException();
    });
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.binding.setSurfaceSize(const Size(1150, 850));
    await t.runAsync(() async {
      await write('neighbor.html', '<script src="other.js"></script>');
      await t.pumpWidget(
        MaterialApp(
          locale: const Locale('en'),
          home: Home(store: env.store, onLocale: (_) {}),
        ),
      );
    });
    await waitFor(t, find.byKey(const ValueKey('directory:原型')));
    final dynamic home = t.state(find.byType(Home));
    await t.runAsync(() async {
      await home.open(linked.key, register: linked);
    });
    for (final entry in [
      find.byKey(ValueKey('file-menu:${linked.key}')),
      find.text('HTML references'),
    ]) {
      await waitFor(t, entry.hitTestable());
      await t.runAsync(() => t.tap(entry.hitTestable().first));
      await t.pump(const Duration(milliseconds: 350));
    }
    final title = find.descendant(
      of: find.byType(WorkspaceResourcePage),
      matching: find.byType(SelectableText),
    );
    await waitFor(t, title);
    final header = t.widget<SelectableText>(title.first).data;
    expect(find.text('Not available within this project'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    expect(header, linked.name);
  });

  testWidgets('a complete empty search can show the empty state', (t) async {
    await showScript(t);
    expect(find.text('No references found.'), findsOneWidget);
  });

  testWidgets('a failed lookup must not show an unconditional empty result', (
    t,
  ) async {
    await t.runAsync(() async {
      final f = await write(page, '<script src="./scripts/seats.js"></script>');
      await browser.discover();
      await f.delete();
    });
    await showScript(t);
    expect(find.text('No references found.'), findsNothing);
  });
}

Future<void> waitFor(
  WidgetTester t,
  Finder finder, {
  bool absent = false,
}) async {
  for (var i = 0; i < 160; i++) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await t.pump(const Duration(milliseconds: 25));
    if (finder.evaluate().isEmpty == absent) return;
  }
  expect(finder, absent ? findsNothing : findsWidgets);
}
