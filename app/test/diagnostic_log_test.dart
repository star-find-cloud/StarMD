import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/core/diagnostics/diagnostic_log.dart';
import 'package:starmd/core/errors/app_error.dart';

void main() {
  late Directory privateDirectory;

  File logFile(String name) =>
      File.fromUri(privateDirectory.uri.resolve('diagnostics/$name'));

  setUp(() async {
    privateDirectory = await Directory.systemTemp.createTemp('starmd-log-');
  });
  tearDown(() => privateDirectory.delete(recursive: true));

  test(
    'writes only classified fields and allowlisted project frames',
    () async {
      final log = DiagnosticLog(privateDirectory);
      final stack = StackTrace.fromString(
        '#0      privateDocumentBody (package:starmd/files/document_store.dart:87:4)\n'
        '#1      privateToken (package:starmd/private/path.dart:42:10)\n'
        '#2      privatePath (file:///C:/Users/privatePath/document_store.dart:19:4)\n'
        '#3      untrusted (package:starmd/files/document_store.dart:17:3) privateToken\n',
      );
      log.record(
        DiagnosticStage.save,
        const FileSystemException(
          'privateToken privateDocumentBody',
          'privatePath',
        ),
        stack,
      );
      log.record(DiagnosticStage.action, const _SensitiveAppError());

      final exported = await log.snapshot();
      final disk = await logFile('current.log').readAsString();
      for (final text in [exported, disk]) {
        expect(text, contains('stage=save errorCode=fileSystemException'));
        expect(text, contains('stage=action errorCode=fileChangedExternally'));
        expect(text, contains('frames=files/document_store.dart:87'));
        expect(text, contains('platform=${Platform.operatingSystem}'));
        expect(text, isNot(contains('document_store.dart:17')));
        expect(text, isNot(contains('private')));
        expect(text, isNot(contains('987654321')));
        expect(
          RegExp(r'operationId=([\d-]+)')
              .allMatches(text)
              .map((m) => m[1])
              .toSet(),
          hasLength(2),
        );
      }
    },
  );

  test('rotates within the byte cap and reopens previous logs', () async {
    const limit = 1024;
    final log = DiagnosticLog(privateDirectory, maxFileBytes: limit);
    for (var index = 0; index < 30; index++) {
      log.record(
        index == 29 ? DiagnosticStage.export : DiagnosticStage.background,
        StateError('sensitive'),
      );
    }
    final read = await log.snapshot();
    final rows = read.trim().split('\n');
    expect(rows.length, inInclusiveRange(2, 29));
    expect(rows.first, contains('stage=background'));
    expect(rows.last, contains('stage=export'));
    expect(await logFile('current.log').length(), lessThanOrEqualTo(limit));
    expect(await logFile('previous.log').length(), lessThanOrEqualTo(limit));
    final nextRun = DiagnosticLog(privateDirectory, maxFileBytes: limit);
    expect(await nextRun.snapshot(), read);
  });

  test(
    'classifies framework failures and only retains known platform codes',
    () async {
      final log = DiagnosticLog(privateDirectory);
      log.record(
        DiagnosticStage.platform,
        PlatformException(code: 'privateToken', message: 'privateMessage'),
      );
      log.record(
        DiagnosticStage.platform,
        PlatformException(code: 'access', details: 'privateDetails'),
      );
      log.record(
        DiagnosticStage.platform,
        MissingPluginException('privateMethod'),
      );
      log.record(DiagnosticStage.flutter, FlutterError('privateWidget'));
      log.record(
        DiagnosticStage.flutter,
        RangeError.value(10000, 'privateData'),
      );
      log.record(DiagnosticStage.flutter, AssertionError('privateCondition'));
      final exported = await log.snapshot();
      expect(exported, contains('errorCode=platformException\n'));
      expect(
        exported,
        contains('errorCode=platformException nativeCode=access\n'),
      );
      expect(exported, contains('errorCode=missingPluginException\n'));
      expect(exported, contains('errorCode=flutterError\n'));
      expect(exported, contains('errorCode=rangeError\n'));
      expect(exported, contains('errorCode=assertionError\n'));
      expect(exported, isNot(contains('private')));
    },
  );

  test('drops malformed and oversized disk data during export', () async {
    final log = DiagnosticLog(privateDirectory, maxFileBytes: 1024);
    log.record(DiagnosticStage.startup, StateError('hidden'));
    final first = await log.snapshot();
    await logFile('previous.log').writeAsString(first + 'oversized' * 1500);
    await logFile('current.log').writeAsString(
      '${first}hidden-line\n${first.trim()} hidden-suffix\ninterrupted',
    );
    expect(await log.snapshot(), first);

    log.record(DiagnosticStage.export, StateError('hidden'));
    final exported = await log.snapshot();
    expect(exported, startsWith(first));
    expect(exported, contains('stage=export'));
    expect(exported, isNot(contains('hidden')));
    expect(exported, isNot(contains('interrupted')));
  });

  test(
    'storage failure is isolated and later records can still persist',
    () async {
      final diagnostics = Directory.fromUri(
        privateDirectory.uri.resolve('diagnostics/'),
      );
      await diagnostics.create();
      final collision = Directory(logFile('current.log').path);
      await collision.create();
      final log = DiagnosticLog(privateDirectory);
      log.record(DiagnosticStage.startup, StateError('hidden'));
      await expectLater(log.snapshot(), throwsA(isA<FileSystemException>()));
      await collision.delete();
      expect(await log.snapshot(), isEmpty);

      log.record(DiagnosticStage.action, StateError('hidden'));
      expect(await log.snapshot(), contains('stage=action'));
    },
  );
}

class _SensitiveAppError extends AppError {
  const _SensitiveAppError()
    : super(AppErrorCode.fileChangedExternally, nativeErrorClass: 987654321);

  @override
  String toString() => throw StateError('private app error message');
}
