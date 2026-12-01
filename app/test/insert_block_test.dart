import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/editor/insert_block.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/files/document_store.dart';

void main() {
  for (final kind in EditorInsertKind.values) {
    test('insert $kind after current block, preserve CRLF and undo', () async {
      const raw = 'before\r\n\r\nafter  ';
      final session = DocumentSession(
        'a.md',
        raw,
        Uint8List.fromList(utf8.encode(raw)),
        false,
      );
      final source = SourceTextController(session);
      final controller = await LiveDocumentController.create(source);
      addTearDown(() {
        controller.dispose();
        source.dispose();
        session.dispose();
      });
      controller.input.command(const live.SetSelection(0, 6));
      final revision = controller.engine.revision;
      insertEditorBlock(
        controller,
        kind,
        expectedRevision: revision,
        firstColumn: 'Column 1',
        secondColumn: 'Column 2',
      );
      expect(session.text, startsWith('before\r\n'));
      expect(session.text, endsWith('after  '));
      expect(session.text.replaceAll('\r\n', ''), isNot(contains('\n')));
      expect(controller.engine.sourceMode, false);
      expect(
        source.text,
        contains(switch (kind) {
          EditorInsertKind.table => '| --- | --- |',
          EditorInsertKind.code => '```\n\n```',
          EditorInsertKind.quote => '> ',
        }),
      );
      controller.input.command(const live.Undo());
      expect(session.text, raw);
      controller.input.command(const live.Redo());
      expect(session.text, isNot(raw));
      expect(
        () => insertEditorBlock(
          controller,
          kind,
          expectedRevision: revision,
          firstColumn: 'A',
          secondColumn: 'B',
        ),
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            AppErrorCode.editorChanged,
          ),
        ),
      );
    });
  }
}
