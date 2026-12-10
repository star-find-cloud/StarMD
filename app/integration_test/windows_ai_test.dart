import 'package:integration_test/integration_test.dart';
import 'package:flutter_test/flutter_test.dart';

import '../test/ai_request_service_test.dart';
import '../test/model_http_transport_test.dart';
import '../test/support/ai_ui_flow.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  group('transport', () => modelTransportTests(native: true));
  group('service', () => aiRequestTests(native: true));
  group('formal UI', aiUiTests);
  group('manual save UI', () => aiUiTests(autoSave: false));
}
