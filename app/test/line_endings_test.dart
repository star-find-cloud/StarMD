import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/files/document_store.dart';

void main() {
  for (final ending in ['\n', '\r\n', '\r']) {
    test(
      'source editing preserves separator bytes ${ending.codeUnits}',
      () async {
        final root = await Directory.systemTemp.createTemp('starmd_eol_');
        addTearDown(() => root.delete(recursive: true));
        final store = DocumentStore(root, WorkspaceQueue());
        final original = '# 标题${ending}word  $ending📝';
        final bytes = [239, 187, 191, ...utf8.encode(original)];
        await store.import('a.md', bytes);
        final session = await store.open('a.md');
        final controller = SourceTextController(session);
        addTearDown(controller.dispose);
        addTearDown(session.dispose);
        expect(controller.text, '# 标题\nword  \n📝');
        expect(session.dirty, false);
        await store.save(session);
        expect(await File('${root.path}/a.md').readAsBytes(), bytes);
        controller.text = controller.text.replaceFirst('word', '修改');
        await store.save(session);
        expect(await File('${root.path}/a.md').readAsBytes(), [
          239,
          187,
          191,
          ...utf8.encode(original.replaceFirst('word', '修改')),
        ]);
        controller.text += '\nnew';
        expect(session.text.endsWith('${ending}new'), true);
        await store.save(session);
        expect((await store.open('a.md')).text, session.text);
        expect(await store.preview('a.md'), '# 标题\n修改  \n📝');
      },
    );
  }
  test(
    'mixed separators survive local edits, composing and undo restoration',
    () {
      const raw = 'A\r\nword  \rB\n📝';
      final session = DocumentSession(
        'a.md',
        raw,
        Uint8List.fromList(utf8.encode(raw)),
        false,
      );
      final controller = SourceTextController(session);
      addTearDown(controller.dispose);
      addTearDown(session.dispose);
      const view = 'A\nword  \nB\n📝';
      controller.value = const TextEditingValue(
        text: 'A\n中文  \nB\n📝',
        selection: TextSelection.collapsed(offset: 4),
        composing: TextRange(start: 2, end: 4),
      );
      expect(session.text, 'A\r\n中文  \rB\n📝');
      expect(controller.value.composing, const TextRange(start: 2, end: 4));
      controller.text = view;
      expect(session.text, raw);
      controller.text = 'Aword  \nB\n📝';
      expect(session.text, 'Aword  \rB\n📝');
      controller.text = view;
      expect(session.text, raw);
    },
  );
}
