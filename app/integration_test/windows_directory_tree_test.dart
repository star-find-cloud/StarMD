import 'package:integration_test/integration_test.dart';

import '../test/file_management_ui_test.dart' show directoryTreeTests;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  directoryTreeTests();
}
