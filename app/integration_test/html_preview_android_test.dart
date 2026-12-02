import 'dart:convert';
import 'dart:io';

import 'package:flark_flutter/flark_flutter_legacy.dart' as live;
import 'package:flark_flutter/src/surface.dart';
import 'package:flutter/material.dart' show BackButton;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart'
    show InAppWebView;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:starmd/editor/html_preview_page.dart';
import 'package:starmd/editor/live_document_editor.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/main.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized()
          .shouldPropagateDevicePointerEvents =
      true;

  testWidgets('Android previews both HTML fences and preserves the draft', (
    tester,
  ) async {
    const observationSeconds = int.fromEnvironment(
      'HTML_PREVIEW_OBSERVE_SECONDS',
    );
    const first =
        '<h1>ALPHA</h1>\n'
        '<main style="display:grid;grid-template-columns:1fr 1fr;gap:10px">'
        '<b style="background:skyblue">Left</b><b style="background:khaki">Right</b></main>\n'
        '<button onclick="this.textContent=\'Count \'+ ++n">Count 0</button><script>let n=0</script>';
    const second = '<h2>BRAVO</h2>';
    const markdown = '```html\n$first\n```\n\n```html\n$second\n```';
    final original = markdown.replaceAll('\n', '\r\n');
    final bytes = [239, 187, 191, ...utf8.encode(original)];
    final appRoot = (await filesChannel.invokeMethod<String>('root'))!;
    final created = await Directory(
      '$appRoot/preview-${DateTime.now().microsecondsSinceEpoch}',
    ).create();
    final root = Directory(await created.resolveSymbolicLinks());
    final store = DocumentStore(root, WorkspaceQueue());
    const name = 'preview.md';
    await store.import(name, bytes);
    final disk = File('${root.path}/$name');
    await tester.pumpWidget(StarMdApp(store: store));
    Future<void> waitFor(Finder target) async {
      for (var step = 0; step < 100 && target.evaluate().isEmpty; step++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(target, findsOneWidget);
    }

    await waitFor(find.text(name));
    await tester.tap(find.text(name).first);
    await waitFor(find.byType(LiveDocumentEditor));
    await tester.pumpAndSettle();
    final controller = tester
        .widget<LiveDocumentEditor>(find.byType(LiveDocumentEditor))
        .controller;
    final session = controller.source.session;
    expect(session.dirty, isFalse);
    expect(await disk.readAsBytes(), orderedEquals(bytes));
    controller.input.command(
      live.SetSelection.caret(controller.engine.source.indexOf('ALPHA')),
    );
    controller.input.command(const live.InsertText('DRAFT-'));
    await tester.pumpAndSettle();
    final draft = session.text;
    final revision = session.revision;
    expect(session.dirty, isTrue);
    expect(draft, contains('DRAFT-ALPHA'));

    Future<void> observe(String stage, {Offset? tap}) async {
      final signal = File('${root.path}/$stage.done');
      final pixels = tap == null ? null : tap * tester.view.devicePixelRatio;
      final position = pixels == null
          ? ''
          : ' tap=${pixels.dx.round()},${pixels.dy.round()}';
      debugPrint(
        'HTML_PREVIEW_DEVICE $stage READY signal=${signal.path}$position',
      );
      if (observationSeconds == 0) {
        if (tap != null) await tester.tapAt(tap);
        return;
      }
      final deadline = Stopwatch()..start();
      while (!await signal.exists()) {
        if (deadline.elapsed >= Duration(seconds: observationSeconds)) {
          fail('Host did not acknowledge $stage before timeout.');
        }
        await tester.pump(const Duration(milliseconds: 150));
      }
    }

    // Read the existing Android platform view through the plugin's registered
    // 6.1.5 channel. The observation script never dispatches input or edits DOM.
    Future<Map<String, dynamic>> readDom(
      MethodChannel channel,
      String title,
      String? count,
    ) async {
      const script = r'''(() => {
        const grid = document.querySelector('main'), button = document.querySelector('button');
        const cells = grid ? [...grid.children].map(e => e.getBoundingClientRect()) : [];
        const rect = button?.getBoundingClientRect();
        return {title: document.querySelector('h1,h2')?.textContent,
          count: button?.textContent ?? null, width: innerWidth,
          grid: grid && getComputedStyle(grid).display,
          columns: cells.length === 2 && cells[0].width > 0 && cells[1].width > 0 &&
            Math.abs(cells[0].top - cells[1].top) < 1 && cells[0].right <= cells[1].left,
          x: rect && rect.left + rect.width / 2, y: rect && rect.top + rect.height / 2};
      })()''';
      Object? last;
      final deadline = Stopwatch()..start();
      while (deadline.elapsed < const Duration(seconds: 15)) {
        await tester.pump(const Duration(milliseconds: 100));
        try {
          final raw = await channel.invokeMethod<String>('evaluateJavascript', {
            'source': script,
            'contentWorld': null,
          });
          last = raw == null ? null : jsonDecode(raw);
          if (last is Map<String, dynamic> &&
              last['title'] == title &&
              last['count'] == count) {
            debugPrint('HTML_PREVIEW_DOM ${jsonEncode(last)}');
            return last;
          }
        } on MissingPluginException {
          // The Flutter surface can mount one frame before native registration.
        }
      }
      fail('Timed out waiting for "$title" / "$count"; last DOM: $last');
    }

    Future<void> preview(String token, String expected, String phase) async {
      final surface = tester.renderObject<RenderFlarkSurface>(
        find.byType(FlarkSurface),
      );
      final tokenOffset = controller.engine.source.indexOf(token) + 1;
      controller.input.command(live.SetSelection.caret(tokenOffset));
      await tester.pumpAndSettle();
      final rect = surface.caretRectAt(tokenOffset);
      await tester.longPressAt(surface.localToGlobal(rect.center));
      await tester.pumpAndSettle();
      final selection = controller.engine.selection;
      final run = find.byWidgetPredicate(
        (w) => w is Text && ['运行预览', 'Run preview'].contains(w.data),
      );
      expect(run, findsOneWidget);
      await tester.tap(run);
      await waitFor(find.byType(HtmlPreviewPage));
      await tester.pump(const Duration(milliseconds: 400));
      expect(
        tester.widget<HtmlPreviewPage>(find.byType(HtmlPreviewPage)).html,
        expected,
      );
      await waitFor(find.byType(InAppWebView));
      final native = find.descendant(
        of: find.byType(InAppWebView),
        matching: find.byType(AndroidViewSurface),
      );
      await waitFor(native);
      final viewId = tester
          .widget<AndroidViewSurface>(native)
          .controller
          .viewId;
      final channel = MethodChannel(
        'com.pichillilorenzo/flutter_inappwebview_$viewId',
      );
      if (phase == 'FIRST') {
        for (var n = 0; n <= 2; n++) {
          final dom = await readDom(channel, 'DRAFT-ALPHA', 'Count $n');
          expect(dom['grid'], 'grid');
          expect(dom['columns'], true);
          final bounds = tester.getRect(native);
          final scale = bounds.width / (dom['width'] as num);
          final tap =
              bounds.topLeft +
              Offset((dom['x'] as num) * scale, (dom['y'] as num) * scale);
          expect(bounds.contains(tap), isTrue);
          await observe(
            ['FIRST', 'COUNT1', 'COUNT2'][n],
            tap: n < 2 ? tap : null,
          );
        }
      } else {
        await readDom(channel, 'BRAVO', null);
        await observe('SECOND');
      }
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(controller.engine.selection.base, selection.base);
      expect(controller.engine.selection.extent, selection.extent);
      expect(session.text, draft);
      expect(session.revision, revision);
      expect(session.dirty, isTrue);
      expect(await disk.readAsBytes(), orderedEquals(bytes));
      debugPrint(
        'HTML_PREVIEW_DEVICE $phase RETURN selection=${selection.base}..${selection.extent} revision=$revision dirty=true disk=${bytes.length} unchanged',
      );
    }

    await preview('<h1>', first.replaceFirst('ALPHA', 'DRAFT-ALPHA'), 'FIRST');
    await preview('<h2>', second, 'SECOND');
    controller.input.command(const live.Undo());
    await tester.pumpAndSettle();
    expect(session.text, original);
    expect(await disk.readAsBytes(), orderedEquals(bytes));
    debugPrint(
      'HTML_PREVIEW_DEVICE UNDO original restored, disk=${bytes.length} unchanged',
    );
  });
}
