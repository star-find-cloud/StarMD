import 'dart:io';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import '../test/support/git_ui_flow.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  WidgetController.hitTestWarningShouldBeFatal = true;
  testWidgets('Windows Debug offline Git flow through the application UI', (
    tester,
  ) async {
    expect(Platform.isWindows, isTrue);
    await gitUiFlow(
      tester,
      restartEvidence: Platform.environment['STARMDS_EVIDENCE']!,
    );
    await File(
      '${Platform.environment['STARMDS_EVIDENCE']!}/git-ui-process.json',
    ).writeAsString(
      jsonEncode({
        'processId': pid,
        'platform': 'windows',
        'mode': 'debug',
        'passed': true,
      }),
    );
  });
}
