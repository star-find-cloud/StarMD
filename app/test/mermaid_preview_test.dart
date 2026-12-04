import 'dart:convert';
import 'dart:io';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flark_flutter/src/surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mermaid_flutter/mermaid_flutter.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/editor/mermaid_preview.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/l10n/strings.dart';

void main() {
  testWidgets('offline diagrams and editable error feedback', (tester) async {
    final preview = MermaidPreview(const Strings(true));
    for (final source in [
      'flowchart TD\nA --> B',
      'sequenceDiagram\nAlice->>Bob: 你好',
    ]) {
      expect(preview.build('mermaid', source)!.painter, isA<ScenePainter>());
    }
    expect(
      preview.build('mermaid', 'broken')!.painter,
      isNot(isA<ScenePainter>()),
    );
    expect(preview.build('mermaid', '')!.size.isEmpty, false);
    expect(preview.build('dart', 'flowchart TD'), isNull);
  });

  testWidgets('click diagram, edit, collapse, save and reopen exact Markdown', (
    tester,
  ) async {
    const raw =
        'before  \r\n\r\n~~~Mermaid\r\nflowchart TD\r\n A --> B\r\n~~~\r\n\r\nafter';
    final directory = await tester.runAsync(
      () => Directory.systemTemp.createTemp('starmd-mermaid-'),
    );
    final file = File('${directory!.path}/diagram.md');
    final store = DocumentStore(directory, WorkspaceQueue());
    List<int> bytes(String value) => [239, 187, 191, ...utf8.encode(value)];
    final session = (await tester.runAsync(() async {
      await file.writeAsBytes(bytes(raw));
      return store.open('diagram.md');
    }))!;
    final source = SourceTextController(session);
    final controller = (await tester.runAsync(
      () => LiveDocumentController.create(source),
    ))!;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: LiveDocumentEditor(controller: controller)),
      ),
    );
    await tester.pumpAndSettle();
    final surface = tester.renderObject<RenderFlarkSurface>(
      find.byType(FlarkSurface),
    );
    final block = controller.engine.document.projection.rows.singleWhere(
      (r) => r.fenced,
    );
    final index = block.index;
    expect(surface.codeLanguageRect(index), isNull);
    final after = source.text.indexOf('after');
    final beforeHeight = surface.caretRectAt(after).top;
    final diagramPoint = Offset(
      surface.size.width / 2,
      (surface.caretRectAt(0).bottom + beforeHeight) / 2,
    );
    await tester.tapAt(surface.localToGlobal(diagramPoint));
    await tester.pump();
    expect(surface.codeLanguageRect(index), isNotNull);
    expect(surface.caretRectAt(after).top, greaterThan(beforeHeight));
    expect(session.dirty, false);
    final diagramTop = surface.caretRectAt(after).top;
    final rowHeight = surface
        .caretRectAt(source.text.indexOf('flowchart'))
        .height;
    final end = source.text.indexOf('B') + 1;
    controller.input.command(live.SetSelection.caret(end));
    controller.input.command(const live.InsertText('\n B --> C'));
    await tester.pump();
    final changed = raw.replaceFirst('A --> B', 'A --> B\r\n B --> C');
    expect(session.text, changed);
    // Both the extra source line and the additional node occupy space before blur.
    expect(
      surface.caretRectAt(source.text.indexOf('after')).top - diagramTop,
      greaterThan(rowHeight * 2),
    );
    controller.input.command(const live.Undo());
    expect(session.text, raw);
    controller.input.command(const live.Redo());
    await tester.pump();
    await tester.tapAt(surface.localToGlobal(surface.caretRectAt(0).center));
    await tester.pump();
    expect(surface.codeLanguageRect(index), isNull);
    expect(
      surface.caretRectAt(source.text.indexOf('after')).top,
      greaterThan(beforeHeight),
    );
    await tester.runAsync(() async {
      await store.save(session);
      expect(await file.readAsBytes(), bytes(changed));
      final reopened = await store.open('diagram.md');
      expect(reopened.text, changed);
      reopened.dispose();
    });
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    source.dispose();
    session.dispose();
    await tester.runAsync(() => directory.delete(recursive: true));
  });
}
