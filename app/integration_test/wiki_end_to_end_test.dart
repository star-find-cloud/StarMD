import 'package:integration_test/integration_test.dart';

import '../test/wiki_end_to_end_test.dart' show wikiEndToEnd;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  wikiEndToEnd();
}
