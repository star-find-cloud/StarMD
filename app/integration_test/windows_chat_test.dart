import 'package:integration_test/integration_test.dart';

import '../test/chat_choices_ui_test.dart';
import '../test/support/chat_ui_flow.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  parentAccessUiTests();
  chatUiTests();
}
