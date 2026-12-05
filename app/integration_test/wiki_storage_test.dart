import 'package:integration_test/integration_test.dart';

import '../test/wiki_storage_test.dart' show wikiStorageTest;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  wikiStorageTest();
}
