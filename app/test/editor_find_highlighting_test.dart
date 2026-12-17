import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/live_document_controller.dart';
import 'package:starmd/editor/source_text_controller.dart';
import 'package:starmd/files/document_store.dart';

Future<LiveDocumentController> openEditor(
  WidgetTester tester,
  String text,
) async {
  final session = DocumentSession.fromBytes(
    'find.md',
    Uint8List.fromList(utf8.encode(text)),
  );
  final source = SourceTextController(session);
  final document = (await tester.runAsync(
    () => LiveDocumentController.create(source),
  ))!;
  addTearDown(() {
    document.dispose();
    source.dispose();
    session.dispose();
  });
  return document;
}

typedef HitRange = ({int start, int end});

class CountedHits extends ListBase<HitRange> {
  CountedHits(this.values);
  final List<HitRange> values;
  int reads = 0;
  @override
  int get length => values.length;
  @override
  set length(int value) => throw UnsupportedError('read-only');
  @override
  HitRange operator [](int index) {
    reads++;
    return values[index];
  }

  @override
  void operator []=(int index, HitRange value) =>
      throw UnsupportedError('read-only');
}

void main() {
  const dim = Color(0xffbf14fa);
  const active = Color(0xff16ea81);
  final surface = find.byWidgetPredicate(
    (widget) => widget.runtimeType.toString() == 'FlarkSurface',
  );
  testWidgets('adjacent hits paint distinct colors and clear without editing', (
    tester,
  ) async {
    const text = 'hitHit after';
    final document = await openEditor(tester, text);
    final highlights = ValueNotifier(
      const live.FlarkSearchHighlights(
        ranges: [(start: 0, end: 3), (start: 3, end: 6)],
        active: 1,
      ),
    );
    addTearDown(highlights.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: live.FlarkEditorWidget(
            controller: document.input,
            showToolbar: false,
            searchHighlights: highlights,
            searchHighlightColor: dim,
            activeSearchHighlightColor: active,
          ),
        ),
      ),
    );
    final selection = document.engine.selection;
    final render = tester.renderObject(surface);
    expect(
      render,
      paints
        ..rect()
        ..rect(color: dim)
        ..rect(color: active),
    );
    highlights.value = const live.FlarkSearchHighlights();
    await tester.pump();
    expect(render, paintsExactlyCountTimes(#drawRect, 1));
    expect(document.engine.selection, selection);
    expect(document.source.text, text);
    expect(document.source.session.revision, 0);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('wrapped paragraph scans only hits on nearby visual lines', (
    tester,
  ) async {
    final text = 'x ' * 1000;
    final document = await openEditor(tester, text);
    expect(document.engine.sourceMode, isFalse);
    final hits = CountedHits([
      for (var i = 0; i < 1000; i++) (start: 2 * i, end: 2 * i + 1),
    ]);
    final highlights = ValueNotifier(live.FlarkSearchHighlights(ranges: hits));
    addTearDown(highlights.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 200,
              height: 120,
              child: live.FlarkEditorWidget(
                controller: document.input,
                showToolbar: false,
                searchHighlights: highlights,
                searchHighlightColor: dim,
              ),
            ),
          ),
        ),
      ),
    );
    final scroll = tester.state<ScrollableState>(find.byType(Scrollable));
    scroll.position.jumpTo(scroll.position.maxScrollExtent / 2);
    await tester.pumpAndSettle();
    hits.reads = 0;
    expect(
      tester.renderObject(surface),
      paints
        ..rect()
        ..rect(color: dim),
    );
    expect(hits.reads, lessThan(400));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'off-page raw hit keeps selection and focus on the original input',
    (tester) async {
      final text = 'first marker\n${'word ' * 1000}\nfar-marker';
      final document = await openEditor(tester, text);
      final focus = FocusNode();
      addTearDown(focus.dispose);
      final key = GlobalKey<live.FlarkEditorWidgetState>();
      final far = text.indexOf('far-marker');
      final highlights = ValueNotifier(
        live.FlarkSearchHighlights(
          ranges: [(start: far, end: text.length)],
          active: 0,
        ),
      );
      addTearDown(highlights.dispose);
      live.FlarkPaintObservation? frame;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: live.FlarkEditorWidget(
              key: key,
              controller: document.input,
              showToolbar: false,
              focusNode: focus,
              autofocus: true,
              searchHighlights: highlights,
              searchHighlightColor: dim,
              activeSearchHighlightColor: active,
              onPaint: (value) => frame = value,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(document.engine.sourceMode, isTrue);
      expect(focus.hasPrimaryFocus, isTrue);
      expect(find.text('Source page 1 of 2'), findsOneWidget);
      final selection = document.engine.selection;
      expect(frame!.rows.join('\n'), contains('first marker'));
      final scroll = tester.state<ScrollableState>(find.byType(Scrollable));
      scroll.position.jumpTo(200);
      await tester.pumpAndSettle();
      expect(scroll.position.pixels, 200);

      key.currentState!.revealSearchMatch(far);
      await tester.pumpAndSettle();
      expect(find.text('Source page 2 of 2'), findsOneWidget);
      expect(frame!.rows.join('\n'), contains('far-marker'));
      expect(
        tester.renderObject(surface),
        paints
          ..rect()
          ..rect(color: active),
      );
      expect(document.engine.selection, selection);
      expect(focus.hasPrimaryFocus, isTrue);
      expect(document.source.text, text);
      expect(document.source.session.revision, 0);

      highlights.value = const live.FlarkSearchHighlights();
      key.currentState!.clearSearchPreview();
      await tester.pumpAndSettle();
      expect(find.text('Source page 1 of 2'), findsOneWidget);
      expect(scroll.position.pixels, 200);
      expect(document.engine.selection, selection);
      expect(focus.hasPrimaryFocus, isTrue);
      expect(document.source.text, text);
      await tester.pumpWidget(const SizedBox());
    },
  );
}
