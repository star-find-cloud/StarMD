import 'dart:convert';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/external_position.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/files/document_store.dart';

SourceTextController _source(String raw) {
  final session = DocumentSession('a.md', raw, utf8.encode(raw), false);
  final source = SourceTextController(session);
  addTearDown(() {
    source.dispose();
    session.dispose();
  });
  return source;
}

Future<LiveDocumentController> _live(SourceTextController source) async {
  final controller = await LiveDocumentController.create(source);
  addTearDown(controller.dispose);
  return controller;
}

void main() {
  test(
    'disjoint disk edits keep a reversed Chinese selection in logical UTF-16',
    () {
      final old = _source('old\r\n段落📝中文\r\nend');
      final next = _source('changed header\n段落📝中文\r改后文');
      final offset = old.text.indexOf('中文');
      old.selection = TextSelection(
        baseOffset: offset + 2,
        extentOffset: offset,
      );
      transferExternalPosition(old, null, next, null);
      expect(next.selection.textInside(next.text), '中文');
      expect(next.selection.extentOffset, next.text.indexOf('中文'));
      expect(next.session.text, 'changed header\n段落📝中文\r改后文');
      expect(next.session.dirty, isFalse);
    },
  );

  test('replacement does not place a caret inside a surrogate pair', () {
    final old = _source('abc');
    final next = _source('📝');
    old.selection = const TextSelection.collapsed(offset: 1);
    transferExternalPosition(old, null, next, null);
    expect(next.selection.extentOffset, 0);
    expect(next.session.revision, 0);
  });

  test(
    'both input paths and fence language editing defer external reload',
    () async {
      final source = _source('ni');
      source.value = source.value.copyWith(
        selection: const TextSelection.collapsed(offset: 2),
        composing: const TextRange(start: 0, end: 2),
      );
      expect(isDocumentComposing(source, null), isTrue);
      source.clearComposing();
      expect(isDocumentComposing(source, null), isFalse);
      final doc = await _live(source);
      doc.input.receive(
        const TextEditingValue(
          text: 'nini',
          selection: TextSelection.collapsed(offset: 2),
          composing: TextRange(start: 0, end: 2),
        ),
      );
      expect(isDocumentComposing(source, doc), isTrue);
      doc.input.finishComposition();
      expect(isDocumentComposing(source, doc), isFalse);
      doc.editingFenceLanguage = true;
      expect(isDocumentComposing(source, doc), isTrue);
    },
  );

  for (final sourceMode in [false, true]) {
    test(
      'fence caret follows inserted lines without edits, source=$sourceMode',
      () async {
        const raw = '~~~dart\r\nprint(42);\r\n~~~';
        final before = _source(raw), after = _source('新增📝\n\n$raw');
        final old = await _live(before), next = await _live(after);
        if (sourceMode) old.input.sourceMode(true);
        old.input.command(live.SetSelection.caret(before.text.indexOf('42')));
        transferExternalPosition(before, old, after, next);
        expect(next.engine.sourceMode, sourceMode);
        expect(next.engine.selection.extent, after.text.indexOf('42'));
        expect(after.session.revision, 0);
        expect(after.session.text, '新增📝\n\n$raw');
      },
    );

    testWidgets(
      'external reload keeps the visible paragraph away from the caret, source=$sourceMode',
      (tester) async {
        final raw = List.generate(90, (i) => 'paragraph $i').join('\n\n');
        final before = _source(raw);
        const prefix = 'new first paragraph\n\nmore changes\n\n';
        final after = _source('$prefix$raw');
        final old = (await tester.runAsync(() => _live(before)))!;
        final next = (await tester.runAsync(() => _live(after)))!;
        if (sourceMode) old.input.sourceMode(true);
        final key = GlobalKey<live.FlarkEditorWidgetState>();
        Future<void> mount(LiveDocumentController doc) async {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: LiveDocumentEditor(
                  key: ObjectKey(doc),
                  controller: doc,
                  surfaceKey: key,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
        }

        await mount(old);
        if (!sourceMode) {
          key.currentState!.widget.focusNode!.requestFocus();
          await tester.pumpAndSettle();
        }
        key.currentState!.revealSource(before.text.indexOf('paragraph 32'));
        await tester.pumpAndSettle();
        final anchor = key.currentState!.viewportAnchor!;
        expect(anchor.offset, greaterThan(100));
        expect(anchor.focused, !sourceMode);
        transferExternalPosition(before, old, after, next);
        await mount(next);
        final restored = key.currentState!.viewportAnchor!;
        expect(restored.offset, anchor.offset + prefix.length);
        expect(restored.y, closeTo(anchor.y, 1));
        expect(restored.focused, anchor.focused);
        expect(after.session.revision, 0);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}
