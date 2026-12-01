import 'package:integration_test/integration_test.dart';

import '../test/merge_repository_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  mergeRepositoryTests(native: true);
}
