import 'dart:io';

import 'package:android_probe/main.dart' show resolveFixture;
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:star_md_git_probe/star_md_git_probe.dart';

import '../test/navigation_test.dart' as navigation;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('native Git fixture on the Android filesystem', (tester) async {
    expect(Platform.isAndroid, isTrue);
    final directory = await Directory.systemTemp.createTemp('starmd-p0-');
    await runNativeGitProbe(
      fixtureDirectory: directory,
      resolveText: resolveFixture,
    );
    expect(await Directory('${directory.path}/clone/.git').exists(), isTrue);
    expect(
      await File('${directory.path}/clone/notes.md').readAsString(),
      'ourstheirs',
    );
    // This path locates the synthetic repository for an independent PC Git check.
    debugPrint('STARMD_P0_FIXTURE=${directory.path}');
  });

  navigation.main();
}
