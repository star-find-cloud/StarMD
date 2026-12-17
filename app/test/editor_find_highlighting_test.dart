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

  for (final width in [320.0, 340.0]) {
    testWidgets(
      'search fully reveals the last cell of an overflowing table at $width px',
      (tester) async {
        const marker = 'needle';
        final text = [
          '| ${List.generate(18, (i) => 'H$i').join(' | ')} |',
          '| ${List.filled(18, '---').join(' | ')} |',
          '| ${[...List.generate(17, (i) => 'C$i'), marker].join(' | ')} |',
        ].join('\n');
        final document = await openEditor(tester, text);
        final key = GlobalKey<live.FlarkEditorWidgetState>();
        final start = text.indexOf(marker);
        final hits = ValueNotifier(
          live.FlarkSearchHighlights(
            ranges: [(start: start, end: start + marker.length)],
            active: 0,
          ),
        );
        addTearDown(hits.dispose);
        live.FlarkPaintObservation? frame;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: width,
                  height: 300,
                  child: live.FlarkEditorWidget(
                    key: key,
                    controller: document.input,
                    showToolbar: false,
                    searchHighlights: hits,
                    activeSearchHighlightColor: active,
                    onPaint: (value) => frame = value,
                  ),
                ),
              ),
            ),
          ),
        );
        final selection = document.engine.selection;
        expect(frame!.rows, isNot(contains(marker)));
        key.currentState!.revealSearchMatch(
          start,
          endOffset: start + marker.length,
        );
        await tester.pumpAndSettle();
        expect(frame!.rows, contains(marker));
        Rect? clip;
        final painted = <(Rect, Rect)>[];
        expect(
          tester.renderObject(surface),
          paints..everything((method, args) {
            if (method == #clipRect) clip = args.first as Rect;
            if (method == #drawRect &&
                (args[1] as Paint).color.toARGB32() == active.toARGB32() &&
                clip != null) {
              painted.add((args.first as Rect, clip!));
            }
            return true;
          }),
        );
        expect(painted, hasLength(marker.length));
        for (final (rect, clip) in painted) {
          expect(rect.left, greaterThanOrEqualTo(clip.left));
          expect(rect.right, lessThanOrEqualTo(clip.right));
        }
        expect(document.engine.selection, selection);
        expect(document.source.text, text);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }

  testWidgets(
    'off-page raw hit keeps selection and focus on the original input',
    (tester) async {
      final text = 'first marker ${'word ' * 1000}far-marker';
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
      Widget editor(bool searching) => MaterialApp(
        home: Scaffold(
          body: live.FlarkEditorWidget(
            key: key,
            controller: document.input,
            showToolbar: false,
            focusNode: focus,
            preserveReadingViewport: true,
            autofocus: true,
            searchHighlights: searching ? highlights : null,
            searchHighlightColor: dim,
            activeSearchHighlightColor: active,
            onPaint: (value) => frame = value,
          ),
        ),
      );
      await tester.pumpWidget(editor(true));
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
      await tester.pumpWidget(editor(false));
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
