import 'package:integration_test/integration_test.dart';

import '../test/support/models_ui_flow.dart';
import '../test/model_catalog_test.dart' show catalogTests;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  modelsUiTests();
  catalogTests();
}
