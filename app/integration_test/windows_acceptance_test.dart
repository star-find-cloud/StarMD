import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/merge_repository_test.dart';
import '../test/remote_repository_test.dart';
import '../test/support/acceptance_ui_flow.dart';
import '../test/opencode_app_entry_test.dart';
import '../test/support/chat_ui_flow.dart';
import '../test/support/editor_boundaries.dart';
import '../test/support/git_ui_flow.dart';
import '../test/support/merge_ui_flow.dart';
import '../test/support/models_ui_flow.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  group('offline Git', () {
    testWidgets(
      'import through local commit and reopened history',
      (tester) => gitUiFlow(tester),
    );
  });
  group('remote', () => remoteTests(native: true));
  group('merge repository', () => mergeRepositoryTests(native: true));
  group('merge UI', mergeUiTests);
  group('editor', editorBoundaryTests);
  group('models', modelsUiTests);
  group('chat', chatUiTests);
  group('AI takeover and recall', runOpenCodeAppEntryTests);
  group('prototype audit', acceptanceUiTests);
}
