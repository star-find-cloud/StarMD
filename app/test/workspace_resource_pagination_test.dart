import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/l10n/strings.dart';
import 'package:starmd/ui/workspace_resource_source.dart';

void main() {
  testWidgets('a page-ending newline belongs to one gutter', (tester) async {
    final original = 'x;\n' * 2001;
    await _open(tester, original);
    expect(_gutter(tester, '1\n2\n').split('\n').last, '2000');
    final first = _shown(tester, 0);
    await _next(tester);
    expect(find.text('2001\n2002'), findsOneWidget);
    expect(first + _shown(tester, 1), original);
  });

  testWidgets('CRLF and true blank lines are retained across pages', (
    tester,
  ) async {
    final first = 'x' * 5999;
    final original = '$first\r\n\r\ny';
    await _open(tester, original);
    expect(_shown(tester, 0), first);
    await _next(tester);
    expect(find.text('1\n2\n3'), findsOneWidget);
    expect(_shown(tester, 1), '\r\n\r\ny');
  });

  testWidgets('a surrogate pair is intact at a hard page boundary', (
    tester,
  ) async {
    final first = 'x' * 5999;
    final original = '${first}🙂tail';
    await _open(tester, original);
    final firstPage = _shown(tester, 0);
    expect(firstPage, first);
    await _next(tester);
    expect(_shown(tester, 1), '🙂tail');
    expect(firstPage + _shown(tester, 1), original);
  });
}

Future<void> _open(WidgetTester tester, String source) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: WorkspaceResourceSource(
          source: source,
          language: 'javascript',
          strings: Strings(false),
        ),
      ),
    ),
  );
}

Future<void> _next(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Next source page'));
  await tester.pump();
}

String _shown(WidgetTester tester, int page) => tester
    .widget<SelectableText>(
      find.byKey(ValueKey(('project-script-source', page))),
    )
    .textSpan!
    .toPlainText();

String _gutter(WidgetTester tester, String start) => tester
    .widgetList<Text>(find.byType(Text))
    .map((widget) => widget.data ?? '')
    .singleWhere((text) => text.startsWith(start));
