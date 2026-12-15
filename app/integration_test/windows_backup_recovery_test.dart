import 'dart:io';

import 'package:integration_test/integration_test.dart';

import '../test/backup_recovery_flow_test.dart';

/// One run rebuilds StarMdApp and its store. For a Windows process restart,
/// run with STARMDS_BACKUP_PHASE=write and then read in the same evidence folder.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  backupRecoveryFlowTests(phase: Platform.environment['STARMDS_BACKUP_PHASE']);
}
