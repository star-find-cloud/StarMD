import 'package:integration_test/integration_test.dart';

import '../test/wiki_workspace_test.dart' show wikiWorkspaceTests;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  wikiWorkspaceTests();
}
