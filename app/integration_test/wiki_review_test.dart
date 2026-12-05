import 'package:integration_test/integration_test.dart';

import '../test/wiki_review_test.dart' show wikiReviewTests;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  wikiReviewTests();
}
