import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/files/offline_html_session.dart';
import 'package:starmd/files/workspace_browser.dart';
import 'package:starmd/files/workspace_references.dart';

import 'support/isolated_workspace.dart';

void main() {
  late IsolatedWorkspace fixture;
  late WorkspaceBrowser browser;
  late List<OfflineHtmlNotice> notices;
  late bool current;

  setUp(() async {
    fixture = await IsolatedWorkspace.create();
    browser = WorkspaceBrowser(fixture.store);
    notices = [];
    current = true;
  });

  tearDown(() async {
    browser.dispose();
    await fixture.dispose();
  });

  Future<void> write(String path, String content) async {
    final file = File('${fixture.store.root.path}/$path');
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
  }

  OfflineHtmlSession runner(String path, {bool android = false}) =>
      OfflineHtmlSession(
        references: WorkspaceReferences(browser),
        path: path,
        current: () => current,
        onNotice: notices.add,
        androidTransport: android,
      );

  Future<OfflineHtmlResponse> get(
    OfflineHtmlSession session,
    String? path, {
    bool document = false,
    String method = 'GET',
  }) => session.respond(
    url: path == null
        ? session.entry.toString()
        : session.entry.resolve(path).toString(),
    document: document,
    method: method,
  );

  test(
    'missing parent is missing, but a non-directory parent is blocked',
    () async {
      final session = runner('index.html');
      await write('index.html', '<p>Offline</p>');
      await write('file.js', 'const value = 1;');
      expect((await get(session, 'absent/nested/script.js')).status, 404);
      expect((await get(session, 'file.js/nested/script.js')).status, 403);
      expect(
        notices,
        contains((
          issue: OfflineHtmlIssue.missing,
          path: 'absent/nested/script.js',
        )),
      );
    },
  );

  test('entry bytes are pinned to the approved inspection', () async {
    const path = 'index.html';
    await write(path, '<p>Approved content</p>');
    final references = WorkspaceReferences(browser);
    final seen = await references.inspectHtml(path);
    final session = OfflineHtmlSession(
      references: references,
      path: path,
      current: () => current,
      onNotice: notices.add,
      approvedBytes: seen.bytes,
    );
    await write(path, '<p>New content</p>');
    final document = await get(session, null, document: true);
    expect(utf8.decode(document.bytes), contains('Approved content'));
    expect(utf8.decode(document.bytes), isNot(contains('New content')));
    await File('${fixture.store.root.path}/$path').delete();
    expect((await get(session, null, document: true)).status, 404);
  });

  test('embedded image is not a dependency; a data script still is', () async {
    const path = 'figure.html';
    const image = 'data:image/svg+xml,%3Csvg%3E%3C/svg%3E';
    await write(path, '<img src="$image">');
    final references = WorkspaceReferences(browser);
    expect(await references.htmlDependencies(path), isEmpty);
    await write(path, '<img src="$image"><script src="$image"></script>');
    expect(
      (await references.htmlDependencies(path)).single.status,
      ReferenceStatus.external,
    );
  });

  for (final android in [false, true]) {
    test(
      'local HTML, JS, CSS and images share the authorized run ($android)',
      () async {
        final session = runner('原型/选座.html', android: android);
        const original = '''
<!doctype html>
<meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="script-src file:; style-src 'unsafe-inline' file:; img-src file:">
<link rel="stylesheet" href="../style/ticket.css">
<script src="./scripts/seats.js"></script>
''';
        await write(session.path, original);
        await write('原型/scripts/seats.js', 'const seats = [];');
        await write(
          'style/ticket.css',
          'body { background-image: url("../images/seat.svg"); }',
        );
        await write(
          'images/seat.svg',
          '<svg xmlns="http://www.w3.org/2000/svg"/>',
        );
        final doc = await get(session, null, document: true);
        expect(doc.status, 200);
        expect(doc.type, 'text/html');
        final policy = doc.headers['Content-Security-Policy'];
        expect(policy, contains("sandbox allow-scripts"));
        expect(policy, contains("connect-src 'none'"));
        expect(policy, contains("worker-src 'none'"));
        expect(policy, contains("base-uri 'none'"));
        final display = utf8.decode(doc.bytes);
        expect(display, startsWith('<!DOCTYPE html>'));
        expect(
          display,
          contains(
            'script-src ${session.entry.scheme}://${session.entry.host}',
          ),
        );
        expect(display, contains('./scripts/seats.js'));
        expect(
          await File('${fixture.store.root.path}/${session.path}')
              .readAsString(),
          original,
        );
        final script = await get(session, './scripts/seats.js?v=1');
        expect(script.type, 'text/javascript');
        expect(utf8.decode(script.bytes), 'const seats = [];');
        final css = await get(session, '../style/ticket.css');
        expect(css.type, 'text/css');
        final icon = await session.respond(
          url: session.entry
              .resolve('../style/ticket.css')
              .resolve('../images/seat.svg')
              .toString(),
          method: 'GET',
          document: false,
        );
        expect(icon.type, 'image/svg+xml');
        expect(notices, isEmpty);
      },
    );
  }

  test(
    'only the active run can request allowlisted project resources',
    () async {
      final first = runner('views/home.html');
      final second = runner('views/home.html');
      expect(first.entry.host, isNot(second.entry.host));
      await write('views/home.html', '<p>Home</p>');
      await write('views/other.html', '<p>Other page</p>');
      await write('views/report.md', '# Private notes');
      expect((await get(first, null, document: true)).status, 200);
      expect((await get(first, 'other.html', document: true)).status, 403);
      expect((await get(first, 'report.md')).status, 403);
      expect(
        (await get(first, null, method: 'POST', document: true)).status,
        403,
      );
      expect(
        (await get(first, 'https://example.invalid/placeholder.js')).status,
        403,
      );
      expect(
        (await get(first, second.entry.resolve('main.js').toString())).status,
        403,
      );
      expect((await get(first, 'missing.js')).status, 404);
      expect(
        notices,
        contains((issue: OfflineHtmlIssue.missing, path: 'views/missing.js')),
      );
      current = false;
      expect((await get(first, null, document: true)).status, 403);
      current = true;
      first.close();
      expect((await get(first, null, document: true)).status, 403);
    },
  );

  test(
    'single-document locators cannot start an offline project run',
    () async {
      final session = runner('.starmd-links/example.html');
      expect((await get(session, null, document: true)).status, 403);
      expect((await get(session, '/logo.svg')).status, 403);
    },
  );
}
