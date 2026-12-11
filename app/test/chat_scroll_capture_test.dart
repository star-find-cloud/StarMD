import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ui/chat_scroll_view.dart';

/// Number each raster row so duplication or loss at any seam is observable.
class _MessageLines extends CustomPainter {
  const _MessageLines(this.message);
  final int message;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..isAntiAlias = false;
    for (var line = 0; line < size.height.toInt(); line++) {
      paint.color = Color.fromARGB(255, message, line, 0);
      canvas.drawRect(Rect.fromLTWH(0, line.toDouble(), size.width, 1), paint);
    }
  }

  @override
  bool shouldRepaint(_MessageLines oldDelegate) =>
      message != oldDelegate.message;
}

void main() {
  const codec = StandardMethodCodec();
  Future<Object?> invoke(
    WidgetTester tester,
    String method, [
    Object? args,
  ]) async {
    final reply = await tester.binding.defaultBinaryMessenger
        .handlePlatformMessage(
          'starmd/chat_scroll_capture',
          codec.encodeMethodCall(MethodCall(method, args)),
          null,
        );
    return reply == null ? null : codec.decodeEnvelope(reply);
  }

  for (final brightness in Brightness.values) {
    testWidgets(
      'captures continuous rows and restores after finish or cancellation ($brightness)',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final scale = brightness == Brightness.light ? 1 : 2;
        tester.view.devicePixelRatio = scale.toDouble();
        addTearDown(tester.view.resetDevicePixelRatio);
        final controller = ScrollController(initialScrollOffset: 175);
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            home: Scaffold(
              body: Center(
                child: SizedBox(
                  width: 120,
                  height: 140,
                  child: Column(
                    children: [
                      Expanded(
                        child: ChatScrollView(
                          controller: controller,
                          slivers: [
                            SliverList.list(
                              children: [
                                for (var message = 0; message < 5; message++)
                                  CustomPaint(
                                    size: const Size(120, 100),
                                    painter: _MessageLines(message),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(
                        height: 25,
                        child: TextField(key: Key('composer')),
                      ),
                      const SizedBox(height: 15, child: Text('Bottom bar')),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        final composerTop = tester
            .getTopLeft(find.byKey(const Key('composer')))
            .dy;
        final bounds = (await invoke(tester, 'search'))! as List;
        expect(bounds[2] - bounds[0], 120 * scale);
        expect(bounds[3] - bounds[1], 100 * scale);
        expect(bounds[3], (composerTop * scale).round());
        expect(await invoke(tester, 'start'), true);
        Future<Map?> tile(int top, int bottom) =>
            tester.runAsync<Map?>(() async {
              final reply = invoke(tester, 'tile', [
                0,
                top * scale,
                120 * scale,
                bottom * scale,
              ]);
              await tester.pump();
              return await reply as Map?;
            });
        var documentRow = 0;
        for (var top = -200; top < 325; top += 73) {
          final result = (await tile(top, top + 73))!;
          final expectedEnd = (top + 73).clamp(-175, 325);
          expect(result['area'], [
            0,
            (documentRow - 175) * scale,
            120 * scale,
            expectedEnd * scale,
          ]);
          final width = result['width'] as int;
          final height = result['height'] as int;
          final pixels = result['rgba'] as Uint8List;
          for (var row = 0; row < height; row++) {
            final offset = (row * width + 3) * 4;
            final line = documentRow + row ~/ scale;
            expect(pixels.sublist(offset, offset + 4), [
              line ~/ 100,
              line % 100,
              0,
              255,
            ]);
          }
          documentRow += height ~/ scale;
        }
        expect(documentRow, 500);
        expect(await tile(325, 425), isNull);
        final finished = invoke(tester, 'end');
        await tester.pump();
        await finished;
        expect(controller.offset, 175);

        expect(await invoke(tester, 'start'), true);
        final pendingTile = invoke(tester, 'tile', [
          0,
          -90 * scale,
          120 * scale,
          0,
        ]);
        expect(controller.offset, 85);
        final cancelled = invoke(tester, 'end');
        await tester.pump();
        expect(await pendingTile, isNull);
        await cancelled;
        expect(controller.offset, 175);
        await tester.pumpWidget(const SizedBox.shrink());
        expect(await invoke(tester, 'search'), isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }
}
