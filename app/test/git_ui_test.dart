import 'package:flutter_test/flutter_test.dart';

import 'support/git_ui_flow.dart';

void main() {
  WidgetController.hitTestWarningShouldBeFatal = true;
  testWidgets(
    'offline UI imports edits stages commits and restores history',
    gitUiFlow,
  );
}
