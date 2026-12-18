// Copy to app/build/offline-review/ and run with flutter test --no-pub.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/files/offline_html_session.dart';
import 'package:starmd/files/workspace_browser.dart';
import 'package:starmd/files/workspace_references.dart';

import '../../test/support/isolated_workspace.dart';

void main() {
  const page = '检查/选座.html';
  late IsolatedWorkspace fixture;
  late WorkspaceBrowser browser;
  late WorkspaceReferences refs;
  late OfflineHtmlSession session;
  late List<OfflineHtmlNotice> notices;
  late bool active;
  Future<void> write(String name, String content) async {
    final file = File('${fixture.store.root.path}/$name');
    await file.parent.create(recursive: true);
    await file.writeAsString(content);
  }

  setUp(() async {
    fixture = await IsolatedWorkspace.create();
    browser = WorkspaceBrowser(fixture.store);
    refs = WorkspaceReferences(browser);
    notices = [];
    active = true;
    session = OfflineHtmlSession(
      references: refs,
      path: page,
      current: () => active,
      onNotice: notices.add,
    );
    await write(page, '<!doctype html><p>检查</p>');
  });
  tearDown(() async {
    session.close();
    browser.dispose();
    await fixture.dispose();
  });

  Future<OfflineHtmlResponse> get(String path, {bool document = false}) =>
      session.respond(
        url: session.entry.resolve(path).toString(),
        method: 'GET',
        document: document,
      );

  for (final path in ['missing.js', 'scripts/missing.js']) {
    test('依赖检查和实际加载都能识别项目内缺失的 $path', () async {
      await write(page, '<script src="$path"></script>');
      final link = (await refs.htmlDependencies(page)).single;
      expect(link.status, ReferenceStatus.missing);
      final response = await get(path);
      expect(response.bytes, isEmpty);
      expect(response.status, 404, reason: notices.toString());
      expect(notices.single, (
        issue: OfflineHtmlIssue.missing,
        path: '检查/$path',
      ));
    });
  }
  test('允许显示的内嵌图不应报告为被阻止的外部或越界资源', () async {
    await write(
      page,
      '<img src="data:image/svg+xml,%3Csvg%20xmlns=%27http://www.w3.org/2000/svg%27/%3E">',
    );
    final links = await refs.htmlDependencies(page);
    final response = await get('', document: true);
    expect(response.status, 200);
    expect(
      response.headers['Content-Security-Policy'],
      contains('img-src data:'),
    );
    expect(
      links.map((link) => link.status),
      isNot(
        contains(
          anyOf(ReferenceStatus.external, ReferenceStatus.outsideProject),
        ),
      ),
    );
  });
  test('实际外链和越界均不可读，静态检查保持区分', () async {
    const remote = 'https://sample.invalid/logo.png';
    await write(
      page,
      '<img src="$remote"><script src="../../outside.js"></script>',
    );
    final deps = await refs.htmlDependencies(page);
    expect(
      deps.map((l) => l.status),
      unorderedEquals([
        ReferenceStatus.external,
        ReferenceStatus.outsideProject,
      ]),
    );
    for (final path in [remote, '../../outside.js']) {
      final result = await get(path);
      expect(result.status, 403);
      expect(result.bytes, isEmpty);
    }
  });
  test('相对资源可读，项目切换和关闭后不能再读取', () async {
    await write('脚本/a.js', 'const text = "本地";');
    const path = '../脚本/a.js';
    expect(utf8.decode((await get(path)).bytes), contains('本地'));
    active = false;
    expect((await get(path)).bytes, isEmpty);
    active = true;
    session.close();
    expect((await get(path)).bytes, isEmpty);
  });
  test('24 MiB 注释之后的脚本声明在检查和运行响应中均保留', () async {
    const end = '<script src="end.js"></script>';
    final filler = 'x' * (24 * 1024 * 1024);
    await write(page, '<!doctype html><!--$filler-->$end');
    await write('检查/end.js', 'const end=true;');
    expect((await refs.htmlDependencies(page)).single.path, '检查/end.js');
    final response = await get('', document: true);
    expect(response.status, 200);
    expect(
      utf8.decode(response.bytes.sublist(response.bytes.length - 150)),
      contains(end),
    );
  });
}
