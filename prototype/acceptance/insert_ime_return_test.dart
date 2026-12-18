// Copy to app/build/offline-review/ and run with flutter test --no-pub.
import 'dart:convert';
import 'dart:io';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/html_reference_edit.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';

import '../../test/support/isolated_workspace.dart';

void main() {
  const marker = '![[seat.html]]';
  const prefix = '前文\r\n\r\n';
  const original = '$prefix$marker\r\n$marker\n';
  const kept = '$prefix$marker\r\n';
  for (final action in ['separate', 'one value', 'one value after redo']) {
    test('composition and Return preserve branch bytes - $action', () async {
      final ws = await IsolatedWorkspace.create();
      addTearDown(ws.dispose);
      const name = 'branch.md';
      final path = File('${ws.store.root.path}/$name');
      await path.writeAsBytes(utf8.encode('\ufeff$original'));
      final session = await ws.store.open(name);
      final text = SourceTextController(session);
      final c = await LiveDocumentController.create(text);
      addTearDown(() {
        c.dispose();
        text.dispose();
        session.dispose();
      });
      final i = c.input;
      void remove(int start) => editHtmlReference(
        c,
        expectedRevision: c.engine.revision,
        relativePath: null,
        anchor: start,
        range: (start: start, end: start + marker.length),
      );
      void undo() => expect(i.command(const live.Undo()), isTrue);
      void redo() => expect(i.command(const live.Redo()), isTrue);
      remove(4);
      expect(session.text, '$prefix$marker\n');
      undo();
      expect(session.text, original);
      remove(4 + marker.length + 1);

      if (action == 'one value after redo') {
        undo();
        redo();
      }
      expect(session.text, kept);
      await ws.store.save(session);
      final expected = utf8.encode('\ufeff$kept');
      expect(await path.readAsBytes(), expected);
      i.command(const live.SetSelection.caret(0));
      final v = i.value;
      i.receive(
        v
            .replaced(v.selection, 'ni')
            .copyWith(composing: const TextRange(start: 0, end: 2)),
      );
      expect(i.composing, isTrue);
      final pre = i.value;
      final together = action != 'separate';
      i.receive(
        pre
            .replaced(pre.composing, together ? '你\n' : '你')
            .copyWith(composing: TextRange.empty),
      );
      if (!together) {
        final after = i.value;
        i.receive(after.replaced(after.selection, '\n'));
      }
      expect(i.composing, isFalse);
      expect(c.engine.source, '你\n前文\n\n$marker\n');
      expect(session.text, endsWith(kept));
      final combined = session.text;
      for (var pass = 0; pass < 2; pass++) {
        undo();
        expect(session.text, '你$kept', reason: 'Undo only Return.');
        undo();
        expect(
          session.text,
          kept,
          reason: 'Undo the committed word, retaining this branch.',
        );
        await ws.store.save(session);
        expect(await path.readAsBytes(), expected);
        redo();
        expect(session.text, '你$kept');
        redo();
        expect(session.text, combined);
      }
      undo();
      undo();
      undo();
      expect(session.text, original);
      redo();
      expect(session.text, kept);
    });
  }
}
