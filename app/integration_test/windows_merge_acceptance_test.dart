import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/merge_repository_test.dart';
import '../test/remote_repository_test.dart';
import '../test/support/merge_ui_flow.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  group('merge repository', () => mergeRepositoryTests(native: true));
  group('remote round trip', () => remoteTests(native: true));
  group('merge interface', mergeUiTests);
}
