import 'dart:convert';
import 'dart:io';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flark_flutter/src/surface.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mermaid_flutter/mermaid_flutter.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/editor/mermaid_preview.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/l10n/strings.dart';

void main() {
  trailingDiagramTests('~~~mermaid\nflowchart TD\n A --> B\n~~~');
  for (final suffix in ['\n', '\n正文']) {
    testWidgets(
      'use the existing ${suffix.trim().isEmpty ? "empty" : "nonempty"} paragraph after the closing fence',
      (tester) async {
        final raw = '~~~mermaid\nflowchart TD\n A --> B\n~~~$suffix';
        final session = DocumentSession(
          'diagram.md',
          raw,
          utf8.encode(raw),
          false,
        );
        final source = SourceTextController(session);
        final controller = (await tester.runAsync(
          () => LiveDocumentController.create(source),
        ))!;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(body: LiveDocumentEditor(controller: controller)),
          ),
        );
        final surface = tester.renderObject<RenderFlarkSurface>(
          find.byType(FlarkSurface),
        );
        await tester.tapAt(
          surface.localToGlobal(surface.caretRectAt(raw.length).center),
        );
        await tester.pump(kDoubleTapTimeout);
        expect(find.byType(MermaidViewer), findsNothing);
        expect(controller.input.atTrailingParagraph, isFalse);
        expect(controller.input.value.selection.extentOffset, raw.length);
        controller.input.command(const live.InsertText('!'));
        expect(session.text, '$raw!');
        await tester.pumpWidget(const SizedBox());
        controller.dispose();
        source.dispose();
        session.dispose();
      },
    );
  }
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

  testWidgets(
    'wide diagrams fit a narrow viewport and can reach natural text size',
    (tester) async {
      final source =
          'flowchart LR\n${List.generate(50, (i) => 'N$i[Step $i]').join(' --> ')}';
      final preview = MermaidPreview(const Strings(false))
          .build('mermaid', source)!;
      expect(preview.size.width, greaterThan(360 * 8));
      await tester.pumpWidget(
        Center(
          child: SizedBox(
            width: 360,
            child: MaterialApp(home: MermaidViewer(preview: preview)),
          ),
        ),
      );
      final scene = tester.renderObject<RenderBox>(
        find.byWidgetPredicate(
          (w) => w is CustomPaint && identical(w.painter, preview.painter),
        ),
      );
      final displayedWidth =
          scene.localToGlobal(Offset(preview.size.width, 0)).dx -
          scene.localToGlobal(Offset.zero).dx;
      expect(displayedWidth, closeTo(360, 1));
      final fit = displayedWidth / preview.size.width;
      final viewer = tester.widget<InteractiveViewer>(
        find.byType(InteractiveViewer),
      );
      expect(viewer.maxScale * fit, greaterThanOrEqualTo(1));
    },
  );

  for (final device in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
    testWidgets('view, zoom, double tap, edit and save with ${device.name}', (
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
        Center(
          child: SizedBox(
            width: 360,
            child: MaterialApp(
              home: Scaffold(body: LiveDocumentEditor(controller: controller)),
            ),
          ),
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
      final point = surface.localToGlobal(diagramPoint);
      final originalSelection = controller.engine.selection;
      await tester.dragFrom(point, const Offset(0, -42), kind: device);
      await tester.pump(kDoubleTapTimeout);
      expect(find.byType(MermaidViewer), findsNothing);
      expect(surface.codeLanguageRect(index), isNull);

      await tester.tapAt(point, kind: device);
      await tester.pump(kDoubleTapTimeout + const Duration(milliseconds: 20));
      await tester.pumpAndSettle();
      expect(find.byType(MermaidViewer), findsOneWidget);
      expect(controller.engine.selection, originalSelection);
      expect(session.text, raw);
      expect(session.dirty, false);
      final scene = find.descendant(
        of: find.byType(MermaidViewer),
        matching: find.byWidgetPredicate(
          (w) => w is CustomPaint && w.painter is ScenePainter,
        ),
      );
      final drawing = tester.renderObject<RenderBox>(scene);
      final initialScale = drawing.getTransformTo(null).getMaxScaleOnAxis();
      final center = tester.getCenter(find.byType(InteractiveViewer));
      final left = await tester.startGesture(center - const Offset(20, 0));
      final right = await tester.startGesture(center + const Offset(20, 0));
      await left.moveBy(const Offset(-25, 0));
      await right.moveBy(const Offset(25, 0));
      await tester.pump();
      await left.moveBy(const Offset(-25, 0));
      await right.moveBy(const Offset(25, 0));
      await tester.pump();
      await left.up();
      await right.up();
      expect(
        drawing.getTransformTo(null).getMaxScaleOnAxis(),
        greaterThan(initialScale),
      );
      final origin = drawing.localToGlobal(Offset.zero);
      await tester.timedDragFrom(
        center,
        const Offset(44, 30),
        const Duration(milliseconds: 400),
      );
      await tester.pumpAndSettle();
      expect(drawing.localToGlobal(Offset.zero), isNot(origin));
      expect(find.byType(BackButton), findsOneWidget);
      final visibleDiagram = tester
          .getRect(scene)
          .intersect(tester.getRect(find.byType(InteractiveViewer)));
      expect(visibleDiagram.isEmpty, false);
      await tester.tapAt(visibleDiagram.center, kind: device);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.byType(MermaidViewer, skipOffstage: false), findsNothing);
      expect(surface.codeLanguageRect(index), isNull);
      expect(controller.engine.selection, originalSelection);
      await tester.tapAt(point, kind: device);
      await tester.pump(kDoubleTapTimeout + const Duration(milliseconds: 20));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(BackButton));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pumpAndSettle();
      expect(find.byType(MermaidViewer, skipOffstage: false), findsNothing);
      await tester.tapAt(point, kind: device);
      await tester.pump(kDoubleTapMinTime + const Duration(milliseconds: 20));
      await tester.tapAt(point, kind: device);
      await tester.pump(kDoubleTapTimeout);
      expect(find.byType(MermaidViewer), findsNothing);
      expect(surface.codeLanguageRect(index), isNotNull);
      expect(surface.caretRectAt(after).top, greaterThan(beforeHeight));
      expect(session.text, raw);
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
}

void trailingDiagramTests(String raw) {
  testWidgets('edit the paragraph below a diagram ending at EOF', (
    tester,
  ) async {
    final session = DocumentSession('diagram.md', raw, utf8.encode(raw), false);
    final source = SourceTextController(session);
    final controller = (await tester.runAsync(
      () => LiveDocumentController.create(source),
    ))!;
    final input = controller.input;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: LiveDocumentEditor(controller: controller)),
      ),
    );
    await tester.pumpAndSettle();
    final surface = tester.renderObject<RenderFlarkSurface>(
      find.byType(FlarkSurface),
    );
    final scroll = tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position;
    scroll.jumpTo(scroll.maxScrollExtent);
    await tester.pumpAndSettle();
    await tester.tapAt(
      surface.localToGlobal(
        Offset(42, surface.caretRectAt(raw.length).center.dy),
      ),
    );
    await tester.pump(kDoubleTapTimeout);
    expect(find.byType(MermaidViewer), findsNothing);
    expect(input.atTrailingParagraph, isTrue);
    expect(input.value.selection.extentOffset, raw.length);
    for (final arrow in [
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.arrowRight,
    ]) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pumpAndSettle();
      expect(input.atTrailingParagraph, isFalse);
      await tester.sendKeyEvent(arrow);
      await tester.pumpAndSettle();
      expect(input.atTrailingParagraph, isTrue);
    }
    expect(session.text, raw);
    expect(session.dirty, isFalse);
    void compose() {
      input.receive(
        TextEditingValue(
          text: '${raw}ni',
          selection: TextSelection.collapsed(offset: raw.length + 2),
          composing: TextRange(start: raw.length, end: raw.length + 2),
        ),
      );
      expect(input.value.text, '$raw\nni');
      expect(input.value.composing.start, raw.length + 1);
    }

    compose();
    input.receive(
      TextEditingValue(
        text: '$raw\n',
        selection: TextSelection.collapsed(offset: raw.length + 1),
      ),
    );
    expect(session.text, raw);
    expect(input.atTrailingParagraph, isTrue);
    expect(controller.engine.history.canUndo, isFalse);
    compose();
    final edited = '$raw\n你好';
    input.receive(
      TextEditingValue(
        text: edited,
        selection: TextSelection.collapsed(offset: edited.length),
      ),
    );
    expect(session.text, edited);
    input.command(const live.Undo());
    expect(session.text, raw);
    input.command(const live.Redo());
    expect(session.text, edited);
    input.command(const live.Undo());
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(input.atTrailingParagraph, isTrue);
    input.command(const live.Paste('正文'));
    expect(session.text, '$raw\n正文');
    input.command(const live.Undo());
    expect(session.text, raw);
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    source.dispose();
    session.dispose();
  });
}
