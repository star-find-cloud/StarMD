import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_scope.dart';
import 'package:starmd/ai/heading_choices.dart';
import 'package:starmd/ai/heading_index.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';

import 'support/isolated_workspace.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<(IsolatedWorkspace, LiveDocumentController)> open(String raw) async {
    final fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    await fixture.store.import('a.md', utf8.encode(raw));
    final source = SourceTextController(await fixture.store.open('a.md'));
    final editor = await LiveDocumentController.create(source);
    addTearDown(() {
      editor.dispose();
      source.dispose();
      source.session.dispose();
    });
    return (fixture, editor);
  }

  test('selection hides ancestor and clipped/fenced titles and preserves raw offsets', () async {
    const raw =
        '# HiddenAncestor\r\n\r\n~~~\r\n# FakeHeading\r\n~~~\r\n\r\n'
        '## Visible 📝\r\n\r\n正文😀\r\n\r\n## HiddenEnd\r\n';
    final (fixture, editor) = await open(raw);
    final start = raw.indexOf('# FakeHeading');
    final end = raw.indexOf('End');
    final doc = await AiDocumentSnapshot.capture(
      fixture.store,
      editor,
      AiSelection(start, end, 0, raw),
    );
    final index = HeadingIndex(doc);
    for (final missing in [
      'HiddenAncestor',
      'FakeHeading',
      'Hidden',
      'HiddenEnd',
    ]) {
      expect(index.find(missing), isEmpty);
    }
    final found = index.find('Visible 📝').single;
    expect(found.parents, isEmpty);
    expect(found.line, 4);
    expect(found.start, raw.indexOf('## Visible') - start);
    expect(found.end, raw.indexOf('## HiddenEnd') - start);
    editor.source.session.edit('$raw\r\nNew revision');
    expect(() => doc.validateMemory(editor), throwsA(isA<AppError>()));
  });

  test('repeated titles remain ordered and choice stays explicit', () async {
    final raw = [
      for (var i = 0; i < 7; i++)
        '# Platform $i\r\n\r\n## Install\r\n\r\nOnly-$i\r\n\r\n',
    ].join();
    final (fixture, editor) = await open(raw);
    final doc = await AiDocumentSnapshot.capture(fixture.store, editor, null);
    final found = HeadingIndex(doc).find('Install');
    expect(found.map((item) => item.parents.single), [
      for (var i = 0; i < 7; i++) 'Platform $i',
    ]);
    final choices = HeadingChoices('a.md', 'fixture revision', found);
    expect(choices.items, hasLength(5));
    expect(choices.more, isTrue);
    expect(choices.resolve('change install'), isNull);
    expect(choices.resolve('第六个'), isNull);
    expect(choices.resolve('第二个'), same(found[1]));
    expect(raw.substring(found[1].start, found[1].end), contains('Only-1'));
  });
}
