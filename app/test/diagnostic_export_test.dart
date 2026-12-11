import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/core/diagnostics/diagnostic_export.dart';
import 'package:starmd/core/errors/app_error.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('starmd/diagnostics');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'passes the diagnostic snapshot unchanged to the system save picker',
    () async {
      const content = 'StarMD test line with Unicode 文本\n';
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'exportDiagnosticLog');
        expect(call.arguments, content);
        return true;
      });

      expect(await exportDiagnosticLog(content), isTrue);
    },
  );

  test('returns false when the picker is dismissed', () async {
    messenger.setMockMethodCallHandler(channel, (call) async => false);

    expect(await exportDiagnosticLog(''), isFalse);
  });

  test('exposes only a structured failure from the platform', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(
        code: 'storage',
        message: 'private provider data',
      );
    });

    await expectLater(
      exportDiagnosticLog('snapshot'),
      throwsA(
        isA<AppError>()
            .having((error) => error.code, 'code', AppErrorCode.storageFailed)
            .having(
              (error) => error.toString(),
              'text',
              isNot(contains('private')),
            ),
      ),
    );
  });
}
