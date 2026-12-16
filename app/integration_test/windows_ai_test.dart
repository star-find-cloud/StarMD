import 'package:integration_test/integration_test.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test/opencode_chat_entry_test.dart' as entry;
import '../test/model_http_transport_test.dart';
import '../test/opencode_app_entry_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  group('transport', () => modelTransportTests(native: true));
  group('service', entry.main);
  group('formal UI', runOpenCodeAppEntryTests);
}
