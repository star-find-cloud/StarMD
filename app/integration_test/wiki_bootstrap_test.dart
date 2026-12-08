import 'package:integration_test/integration_test.dart';

import '../test/wiki_bootstrap_test.dart'
    show wikiBootstrapUiTest, wikiComparisonUiTest;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  wikiBootstrapUiTest();
  wikiComparisonUiTest();
}
