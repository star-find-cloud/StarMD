import 'package:integration_test/integration_test.dart';

import '../test/remote_repository_test.dart' as remote;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  remote.remoteTests(native: true);
}
