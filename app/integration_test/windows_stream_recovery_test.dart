import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/stream_file_recovery_test.dart';
import '../test/stream_recovery_transport_test.dart';
import '../test/stream_recovery_ui_test.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  group('transport', () => streamRecoveryTransportTests(native: true));
  group('files', () => streamFileRecoveryTests(native: true));
  group('chat', streamRecoveryUiTests);
}
