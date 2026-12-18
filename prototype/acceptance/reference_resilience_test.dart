import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/files/workspace_browser.dart';
import 'package:starmd/files/workspace_references.dart';
import 'package:starmd/l10n/strings.dart';
import 'package:starmd/ui/workspace_resource_page.dart';

import '../../test/support/isolated_workspace.dart';

void main() {
  late IsolatedWorkspace env;
  late WorkspaceBrowser browser;
  late WorkspaceReferences refs;
  Future<void> write(String name, String data) async {
    await File('${env.store.root.path}/$name').writeAsString(data);
  }

  setUp(() async {
    env = await IsolatedWorkspace.create();
    browser = WorkspaceBrowser(env.store);
    refs = WorkspaceReferences(browser);
  });
  tearDown(() async {
    browser.dispose();
    await env.dispose();
  });

  test('a malformed entity cannot discard results from other pages', () async {
    await write('main.js', 'const seats = [];');
    await write('a.html', '<script src="main.js"></script>');
    await write('b.html', '<p>&#999999999999999999999999999999;</p>');
    await write('c.html', '<link rel="modulepreload" href="./main.js">');
    final result = await refs.scriptUsers('main.js', current: () => true);
    expect(result.pages, ['a.html', 'c.html']);
    expect(result.incomplete, isTrue);
    expect(result.unreadablePages, isEmpty);
    expect(result.unparseablePages, ['b.html']);
  });

  test(
    'a skipped page is named even when there are no other matches',
    () async {
      await write('main.js', 'const seats = [];');
      await write(
        'only.html',
        '<p>&#999999999999999999999999999999;</p>'
            '<script src="main.js"></script>',
      );
      final result = await refs.scriptUsers('main.js', current: () => true);
      expect(result.incomplete, isTrue);
      expect(result.pages, isEmpty);
      expect(result.unreadablePages, isEmpty);
      expect(result.unparseablePages, ['only.html']);
    },
  );

  test(
    'a missing page and a malformed one remain separate during one scan',
    () async {
      const bad = '<p>&#999999999999999999999999999999;</p>';
      await write('main.js', '');
      await write('a.html', '<script src="main.js"></script>');
      await write('b.html', bad);
      await write('c.html', '<p>Removed after discovery</p>');
      await write('d.html', '<link rel="preload" as="script" href="main.js">');
      await browser.discover();
      await File('${env.store.root.path}/c.html').delete();
      final result = await refs.scriptUsers('main.js', current: () => true);
      expect(result.pages, ['a.html', 'd.html']);
      expect(result.incomplete, isTrue);
      expect(result.unreadablePages, ['c.html']);
      expect(result.unparseablePages, ['b.html']);
      expect(await refs.readSource('b.html'), bad);
      for (final (path, code) in [
        ('b.html', AppErrorCode.htmlDependenciesUnparseable),
        ('c.html', AppErrorCode.storageFailed),
      ]) {
        await expectLater(
          refs.htmlDependencies(path),
          throwsA(isA<AppError>().having((e) => e.code, 'code', code)),
        );
      }
    },
  );

  testWidgets(
    'the inspector distinguishes a malformed page from a disk failure',
    (t) async {
      await t.runAsync(() async {
        await write('main.js', '');
        await write(
          'page.html',
          '<p>&#999999999999999999999999999999;</p>'
              '<script src="main.js"></script>',
        );
        await t.pumpWidget(
          MaterialApp(
            locale: const Locale('en'),
            home: WorkspaceResourcePage(
              references: refs,
              path: 'page.html',
              current: () => true,
            ),
          ),
        );
      });
      await t.runAsync(() => t.tap(find.text('Local dependencies')));
      await t.pump(const Duration(milliseconds: 350));
      for (var i = 0; i < 160; i++) {
        await t.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await t.pump(const Duration(milliseconds: 25));
        if (find.byType(CircularProgressIndicator).evaluate().isEmpty) break;
      }
      final strings = Strings(false);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(
        find.text(strings.error(AppErrorCode.htmlDependenciesUnparseable)),
        findsOneWidget,
      );
      expect(
        find.text(strings.error(AppErrorCode.storageFailed)),
        findsNothing,
      );
      expect(find.text(strings.get('projectNoReferences')), findsNothing);
    },
  );

  for (final size in [8 * 1024 * 1024, 24 * 1024 * 1024]) {
    test('read UTF-8 and find declarations at the end of $size bytes', () async {
      const jsEnd = '*/ const end = "座位🎟";';
      const htmlEnd = '--><script src="main.js"></script>';
      String padded(String prefix, String tail) {
        final n = size - utf8.encode(prefix + tail).length;
        return "$prefix${'a' * n}$tail";
      }

      await write('main.js', padded('/*', jsEnd));
      await write('page.html', padded('<!--', htmlEnd));
      final initial = ProcessInfo.currentRss;
      final sw = Stopwatch()..start();
      final script = await refs.readSource('main.js');
      final jsMs = sw.elapsedMilliseconds;
      expect(script.endsWith(jsEnd), isTrue);
      sw.reset();
      final deps = await refs.htmlDependencies('page.html');
      final forwardMs = sw.elapsedMilliseconds;
      expect(deps.single.path, 'main.js');
      sw.reset();
      final users = await refs.scriptUsers('main.js', current: () => true);
      final reverseMs = sw.elapsedMilliseconds;
      expect(users.pages, ['page.html']);
      expect(users.incomplete, isFalse);
      stdout.writeln(
        'SIZE $size jsMs=$jsMs forwardMs=$forwardMs reverseMs=$reverseMs rssBefore=$initial rssAfter=${ProcessInfo.currentRss} maxRss=${ProcessInfo.maxRss}',
      );
    });
  }
}
