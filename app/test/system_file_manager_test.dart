import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/files/platform_files.dart';
import 'package:starmd/files/system_file_manager.dart';

import 'support/isolated_workspace.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late IsolatedWorkspace fixture;
  setUp(() async {
    fixture = await IsolatedWorkspace.create();
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
  });
  tearDown(() async {
    messenger.setMockMethodCallHandler(filesChannel, null);
    debugDefaultTargetPlatformOverride = null;
    await fixture.dispose();
  });

  test(
    'sends the selected Android directory and maps an unavailable manager',
    () async {
      final dir = await Directory(
        p.join(fixture.store.root.path, '笔记 & drafts'),
      ).create();
      messenger.setMockMethodCallHandler(filesChannel, (call) async {
        expect(call.method, 'openDirectory');
        expect(call.arguments, dir.path);
        return null;
      });
      await openInFileManager(dir);
      messenger.setMockMethodCallHandler(filesChannel, (_) async {
        throw PlatformException(code: 'file_manager_unavailable');
      });
      await expectLater(
        openInFileManager(dir),
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            AppErrorCode.fileManagerUnavailable,
          ),
        ),
      );
    },
  );

  test(
    'Android browses the workspace parent or uses the original SAF URI',
    () async {
      final file = await fixture.store.resolve('笔记.md');
      await file.writeAsString('draft');
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(filesChannel, (call) async {
        calls.add(call);
        return null;
      });
      await openInFileManager(file);
      const uri = 'content://documents.example/document/opaque-id';
      await showLinkedDocumentLocation(uri);
      expect(calls.map((c) => c.method), [
        'openDirectory',
        'showLinkedDocumentLocation',
      ]);
      expect(calls.map((c) => c.arguments), [file.parent.path, uri]);
    },
  );

  test('a disappeared folder never launches a file manager', () async {
    messenger.setMockMethodCallHandler(
      filesChannel,
      (_) async => fail('unexpected launch'),
    );
    await expectLater(
      openInFileManager(Directory(p.join(fixture.store.root.path, 'missing'))),
      throwsA(
        isA<AppError>().having((e) => e.code, 'code', AppErrorCode.invalidPath),
      ),
    );
  });
}
