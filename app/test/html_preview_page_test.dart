import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/editor/html_preview_page.dart';

class _Input extends Fake implements IOSink {
  final bytes = <int>[];
  @override
  void add(List<int> data) => bytes.addAll(data);
  @override
  Future<void> close() async {}
}

class _FailedInitialization extends Fake implements Process {
  @override
  final _Input stdin = _Input();
  @override
  Stream<List<int>> get stdout => const Stream.empty();
  @override
  Stream<List<int>> get stderr => const Stream.empty();
  @override
  Future<int> get exitCode async => 3;
}

void main() {
  const draft = '<h1>未保存</h1>';
  for (final missing in [true, false]) {
    testWidgets(
      missing
          ? 'missing helper allows return'
          : 'failed initialization allows return',
      (tester) async {
        final failed = _FailedInitialization();
        bool started = false;
        await tester.pumpWidget(
          MaterialApp(
            home: Builder(
              builder: (context) {
                return TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => HtmlPreviewPage(
                        html: draft,
                        startHost: (exe, args) async {
                          started = true;
                          if (missing) throw ProcessException(exe, args);
                          return failed;
                        },
                      ),
                    ),
                  ),
                  child: const Text(draft),
                );
              },
            ),
          ),
        );
        await tester.tap(find.text(draft));
        await tester.pumpAndSettle();
        expect(started, isTrue);
        expect(find.textContaining('Could not open'), findsOneWidget);
        if (!missing) expect(utf8.decode(failed.stdin.bytes), draft);
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.text(draft), findsOneWidget);
      },
      skip: !Platform.isWindows,
    );
  }
}
