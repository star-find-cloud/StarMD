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
  const channel = MethodChannel('starmd/chat_scroll_capture');
  final updates = <Map?>[];
  var layouts = 0;

  setUp(() {
    updates.clear();
    layouts = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'offset') {
            updates.add({...updates.last!, 'offset': call.arguments as int});
          } else {
            expect(call.method, 'viewport');
            layouts++;
            updates.add(call.arguments as Map?);
          }
          return null;
        });
  });

  Future<Object?> invoke(
    WidgetTester tester,
    String method, [
    Object? args,
  ]) async {
    final reply = await tester.binding.defaultBinaryMessenger
        .handlePlatformMessage(
          channel.name,
          codec.encodeMethodCall(MethodCall(method, args)),
          null,
        );
    return reply == null ? null : codec.decodeEnvelope(reply);
  }

  testWidgets(
    'native scroll target tracks visibility, edges and content size',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view.devicePixelRatio = 2.5;
      addTearDown(tester.view.resetDevicePixelRatio);
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final scaffold = GlobalKey<ScaffoldState>();
      Future<void> show({
        bool active = true,
        double height = 2000,
        Key? key,
      }) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              key: scaffold,
              drawer: const Drawer(),
              body: TickerMode(
                enabled: active,
                child: ChatScrollView(
                  key: key,
                  controller: controller,
                  slivers: [
                    SliverToBoxAdapter(child: SizedBox(height: height)),
                  ],
                ),
              ),
            ),
          ),
        );
      }

      await show();
      final maximum = (controller.position.maxScrollExtent * 2.5).round();
      expect(updates.last!['offset'], 0);
      expect(updates.last!['maxOffset'], maximum);
      await invoke(tester, 'scrollBy', 875);
      await tester.pump();
      expect(controller.offset, 350);
      expect(updates.last!['offset'], 875);
      expect(updates.last!['maxOffset'], maximum);
      final count = updates.length;
      final drag = await tester.startGesture(const Offset(200, 300));
      for (var i = 0; i < 10; i++) {
        await drag.moveBy(const Offset(0, -10));
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(updates.length, greaterThan(count));
      expect(updates.length, lessThanOrEqualTo(count + 10));
      expect(updates.last!['offset'], (controller.offset * 2.5).round());
      await drag.up();
      await tester.pumpAndSettle();
      expect(controller.offset, greaterThan(350));
      expect(updates.last!['offset'], (controller.offset * 2.5).round());
      final beforeCommands = updates.length;
      await invoke(tester, 'scrollTo', 1000);
      await invoke(tester, 'scrollBy', 125);
      await invoke(tester, 'scrollBy', 125);
      await tester.pump();
      expect(controller.offset, 500);
      expect(updates.last!['offset'], 1250);
      expect(updates, hasLength(beforeCommands + 1));
      expect(layouts, 1);
      await invoke(tester, 'scrollBy', 5000);
      await tester.pump();
      expect(controller.offset, controller.position.maxScrollExtent);
      expect(updates.last!['offset'], maximum);
      await invoke(tester, 'scrollTo', -100);
      await tester.pump();
      expect(controller.offset, 0);
      expect(updates.last!['offset'], 0);
      await show(height: 3000);
      expect(updates.last!['maxOffset'], maximum + 2500);

      scaffold.currentState!.openDrawer();
      await tester.pumpAndSettle();
      expect(updates.last, isNull);
      scaffold.currentState!.closeDrawer();
      await tester.pumpAndSettle();
      expect(updates.last, isNotNull);
      final gesture = await tester.startGesture(const Offset(1, 200));
      await tester.pump(const Duration(milliseconds: 150));
      await gesture.moveBy(const Offset(40, 0));
      await tester.pump();
      await tester.pump();
      await gesture.moveBy(const Offset(260, 0));
      await gesture.up();
      await tester.pumpAndSettle();
      expect(scaffold.currentState!.isDrawerOpen, true);
      expect(updates.last, isNull);
      scaffold.currentState!.closeDrawer();
      await tester.pumpAndSettle();
      expect(updates.last, isNotNull);
      await show(active: false);
      expect(updates.last, isNull);
      expect(await invoke(tester, 'start'), isNull);
      await show();
      expect(updates.last, isNotNull);
      await show(height: 100);
      expect(updates.last, isNull);
      await show();
      expect(updates.last, isNotNull);
      await show(key: const ValueKey('new chat'), height: 100);
      expect(updates.last, isNull);
      await show();
      expect(updates.last, isNotNull);
      await tester.pumpWidget(const SizedBox());
      expect(updates.last, isNull);
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets('first tile below the screen is empty only at the bottom', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = ScrollController(initialScrollOffset: 800);
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 320,
            height: 400,
            child: ChatScrollView(
              controller: controller,
              slivers: [
                SliverList.builder(
                  itemCount: 12,
                  itemBuilder: (_, i) => CustomPaint(
                    size: const Size(320, 200),
                    painter: _MessageLines(i),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    Future<Map?> firstTile() async {
      expect(await invoke(tester, 'start'), true);
      final result = await tester.runAsync<Map?>(() async {
        final tile = invoke(tester, 'tile', [0, 1050, 840, 1575]);
        await tester.pump();
        return await tile as Map?;
      });
      final end = invoke(tester, 'end');
      await tester.pump();
      await end;
      return result;
    }

    expect(updates.last!['offset'], 2100);
    expect(updates.last!['maxOffset'], 5250);
    final next = (await firstTile())!;
    expect(next['area'], [0, 1050, 840, 1575]);
    expect(next['width'], 840);
    expect(next['height'], 525);
    expect((next['rgba'] as Uint8List).first, 6);
    expect(controller.offset, 800);
    expect(updates, hasLength(1));
    await invoke(tester, 'scrollTo', 5250);
    await tester.pump();
    expect(updates.last!['offset'], updates.last!['maxOffset']);
    expect(await firstTile(), isNull);
    expect(controller.offset, 2000);
    await tester.pumpWidget(const SizedBox.shrink());
    debugDefaultTargetPlatformOverride = null;
  });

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
        final bounds = updates.last!['bounds'] as List;
        expect(bounds[2] - bounds[0], 120 * scale);
        expect(bounds[3] - bounds[1], 100 * scale);
        expect(bounds[3], (composerTop * scale).round());
        expect(await invoke(tester, 'start'), true);
        expect(await invoke(tester, 'scrollBy', 80), false);
        expect(await invoke(tester, 'scrollTo', 0), false);
        expect(controller.offset, 175);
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
        expect(updates, hasLength(1));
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
        expect(updates.last, isNull);
        debugDefaultTargetPlatformOverride = null;
      },
    );
  }
}
