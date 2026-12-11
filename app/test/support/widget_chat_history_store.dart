import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/chat_history_store.dart';

import 'isolated_workspace.dart';

/// Disk locks, isolate replies and cleanup keep running while widget time is
/// frozen. The production store still reads and writes the temporary directory.
class WidgetChatHistoryStore extends ChatHistoryStore {
  WidgetChatHistoryStore(super.directory, this.ioZone);
  final Zone ioZone;
  Future<void>? _lastWrite;

  static Future<WidgetChatHistoryStore> forFixture(
    WidgetTester tester,
    IsolatedWorkspace fixture,
  ) async => (await tester.runAsync(
    () async => WidgetChatHistoryStore(
      Directory('${fixture.container.path}/widget-chat-history'),
      Zone.current,
    ),
  ))!;

  @override
  Future<List<Map<String, dynamic>>> load() => ioZone.run(super.load);

  @override
  Future<void> save(List<Map<String, dynamic>> records) {
    final writing = ioZone.run(() => super.save(records));
    _lastWrite = writing;
    return writing;
  }

  /// After unmount, allow the final coalesced snapshot to release its file lock
  /// before the fixture removes its private directory.
  Future<void> settleWrites(WidgetTester tester) async {
    Future<void>? pending;
    do {
      await tester.pump();
      pending = _lastWrite;
      await tester.runAsync(() async => await pending);
      await tester.pump();
    } while (!identical(pending, _lastWrite));
  }
}
