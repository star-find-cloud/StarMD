import 'package:integration_test/integration_test.dart';

import '../test/token_usage_ui_test.dart' show tokenUsageUiTests;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  tokenUsageUiTests();
}
