import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'probe_app_test_support.dart';

void main() {
  testWidgets('narrow home switches between an excerpt and filename only', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    tester.platformDispatcher.localesTestValue = const [Locale('fr')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await pumpProbeApp(tester);
    expect(find.text('Documents'), findsOneWidget);
    final file = find.text('使用指南.md');
    final excerpt = find.textContaining('点开文档即可开始编辑');
    expect(file, findsOneWidget);
    expect(excerpt, findsOneWidget);
    await tester.tap(find.byTooltip('List view'));
    await tester.pumpAndSettle();
    expect(file, findsOneWidget);
    expect(excerpt, findsNothing);
    await selectTab(tester, 'AI');
    expect(find.text('AI is not connected yet'), findsOneWidget);
    expect(file, findsNothing);
    await selectTab(tester, 'MD');
    expect(file, findsOneWidget);
    expect(excerpt, findsNothing);
    await tester.tap(find.byTooltip('Card view'));
    await tester.pumpAndSettle();
    expect(excerpt, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('home displays Chinese on a wide screen', (tester) async {
    tester.platformDispatcher.localesTestValue = const [Locale('zh')];
    addTearDown(tester.platformDispatcher.clearLocalesTestValue);
    await pumpProbeApp(tester);
    expect(find.text('文档'), findsOneWidget);
    final first = find.text('会议纪要.md');
    final second = find.text('使用指南.md');
    expect(tester.getTopLeft(first).dy, tester.getTopLeft(second).dy);
    expect(tester.getTopLeft(first).dx, lessThan(tester.getTopLeft(second).dx));
    expect(tester.takeException(), isNull);
  });
}
