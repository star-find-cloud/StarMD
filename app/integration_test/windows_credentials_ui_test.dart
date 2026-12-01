import 'package:integration_test/integration_test.dart';

import '../test/credential_ui_test.dart' as credentials_ui;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  credentials_ui.main();
}
