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
  for (final action in [
    'cancel',
    'plain',
    'commit',
    'commit after redo',
    'commit same preedit',
    'move caret',
  ]) {
    test(
      'undo keeps current raw bytes after competing removals and $action',
      () async {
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
        if (action == 'commit after redo') {
          undo();
          redo();
        }
        expect(session.text, kept);
        await ws.store.save(session);
        expect(await path.readAsBytes(), utf8.encode('\ufeff$kept'));
        i.command(const live.SetSelection.caret(0));
        final v = i.value;
        if (action == 'plain') {
          i.receive(v.replaced(v.selection, '你'));
        } else {
          i.receive(
            v
                .replaced(v.selection, 'ni')
                .copyWith(composing: const TextRange(start: 0, end: 2)),
          );
          expect(i.composing, isTrue);
          if (action == 'commit same preedit' || action == 'move caret') {
            final p = i.value;
            i.receive(
              p
                  .replaced(p.composing, '你')
                  .copyWith(composing: const TextRange(start: 0, end: 1)),
            );
          }
          if (action == 'move caret') {
            i.command(const live.SetSelection.caret(2));
          } else {
            final p = i.value;
            i.receive(
              p
                  .replaced(p.composing, action == 'cancel' ? '' : '你')
                  .copyWith(composing: TextRange.empty),
            );
          }
          expect(i.composing, isFalse);
        }
        if (action != 'cancel') {
          expect(session.text, '你$kept');
          undo();
        }
        expect(
          session.text,
          kept,
          reason: 'Current removal retained the CRLF line.',
        );
        await ws.store.save(session);
        expect(await path.readAsBytes(), utf8.encode('\ufeff$kept'));
        if (action != 'cancel') {
          redo();
          expect(session.text, '你$kept');
          undo();
          expect(session.text, kept);
        }
        undo();
        expect(session.text, original);
        redo();
        expect(session.text, kept);
      },
    );
  }
}
