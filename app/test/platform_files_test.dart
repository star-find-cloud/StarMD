import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/files/platform_files.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(filesChannel, null));

  test(
    'Windows picker imports exact bytes and only returns the file name',
    () async {
      final directory = await Directory.systemTemp.createTemp('starmd-pick-');
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/草稿.md');
      const bytes = [239, 187, 191, 65, 13, 10, 66, 13, 67, 10];
      await file.writeAsBytes(bytes);
      messenger.setMockMethodCallHandler(filesChannel, (call) async {
        expect(call.method, 'pick');
        return {'path': file.path, 'name': '草稿.md'};
      });
      expect(await pickDocument(), {'name': '草稿.md', 'bytes': bytes});
    },
  );

  test('canceling the file picker returns no document', () async {
    messenger.setMockMethodCallHandler(filesChannel, (_) async => null);
    expect(await pickDocument(), isNull);
  });

  test(
    'directory picker returns selected path and preserves cancellation',
    () async {
      messenger.setMockMethodCallHandler(filesChannel, (call) async {
        expect(call.method, 'pickDirectory');
        return r'E:\chosen-workspace';
      });
      expect(await pickWorkspaceDirectory(), r'E:\chosen-workspace');
      messenger.setMockMethodCallHandler(filesChannel, (_) async => null);
      expect(await pickWorkspaceDirectory(), isNull);
    },
  );
}
