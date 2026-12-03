import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/platform_files.dart';

import 'support/isolated_workspace.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('startup keeps unverified Android links and prunes confirmed missing documents', () async {
    final fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    final index = LinkedDocumentIndex(fixture.container, fixture.store.queue);
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(filesChannel, null));
    messenger.setMockMethodCallHandler(filesChannel, (call) async {
      expect(call.method, 'linkedDocumentMissing');
      final uri = call.arguments['uri'] as String;
      if (uri.endsWith('/unknown')) throw PlatformException(code: 'access');
      return uri.endsWith('/missing');
    });
    for (final id in ['missing', 'available', 'unknown']) {
      await index.remember(
        'local',
        LinkedDocument.fromMap({
          'name': '$id.md',
          'uri': 'content://example/$id',
        }),
      );
    }
    await index.pruneMissing();
    expect((await index.list('local')).map((entry) => entry.name), [
      'available.md',
      'unknown.md',
    ]);
  });

  test('Reopening a link reads the original and saves there with its BOM and line endings', () async {
    final fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    final queue = fixture.store.queue;
    final metadata = Directory(p.join(fixture.container.path, 'private'));
    final file = File(p.join(fixture.container.path, 'notes.md'));
    const bom = [239, 187, 191];
    await file.writeAsBytes([...bom, ...utf8.encode('# Title\r\n')]);
    final link = LinkedDocument.fromMap({
      'name': 'notes.md',
      'path': file.path,
    });
    final index = LinkedDocumentIndex(metadata, queue);
    await index.remember('local', link);
    await index.remember('local', link);
    final otherDirectory = await fixture.container.createTemp('other-');
    final other = File(p.join(otherDirectory.path, 'notes.md'));
    await other.writeAsString('separate');
    final otherLink = LinkedDocument.fromMap({
      'name': 'notes.md',
      'path': other.path,
    });
    await index.remember('local', otherLink);
    expect(otherLink.key, isNot(link.key));
    final reopened = await LinkedDocumentIndex(metadata, queue).list('local');
    expect(reopened.map((item) => item.key), [link.key, otherLink.key]);
    expect(await index.list('repo-other'), isEmpty);
    final record = jsonDecode(
      await File(p.join(metadata.path, 'linked-documents', 'local.json'))
          .readAsString(),
    );
    expect(record['documents'], [link.toJson(), otherLink.toJson()]);

    final session = await reopened.first.open(queue);
    expect(session.text, '# Title\r\n');
    session.edit('## Short\r\n');
    await link.save(session, queue);
    expect(await file.readAsBytes(), [...bom, ...utf8.encode('## Short\r\n')]);
    expect(await other.readAsString(), 'separate');
    expect(await fixture.store.list(), isEmpty);
    await file.writeAsString('# External edit');
    session.edit('dirty');
    await expectLater(
      link.save(session, queue),
      throwsA(
        isA<AppError>().having(
          (e) => e.code,
          'code',
          AppErrorCode.fileChangedExternally,
        ),
      ),
    );
    expect(session.dirty, isTrue);
    expect(await file.readAsString(), '# External edit');
    expect((await link.open(queue)).text, '# External edit');
    await file.delete();
    await expectLater(
      link.open(queue),
      throwsA(
        isA<AppError>().having(
          (e) => e.code,
          'code',
          AppErrorCode.linkAccessLost,
        ),
      ),
    );
  });

  test('Provider saves carry the exact URI and disk baseline and preserve a failed draft', () async {
    final queue = WorkspaceQueue();
    const uri = 'content://provider/document/7';
    final link = LinkedDocument.fromMap({'name': 'note.md', 'uri': uri});
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var bytes = Uint8List.fromList(utf8.encode('before'));
    var readOnly = false;
    messenger.setMockMethodCallHandler(filesChannel, (call) async {
      expect(call.arguments['uri'], uri);
      if (call.method == 'readLinkedDocument') return bytes;
      expect(call.method, 'writeLinkedDocument');
      expect(call.arguments['baseline'], bytes);
      if (readOnly) throw PlatformException(code: 'readonly');
      bytes = call.arguments['bytes'] as Uint8List;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(filesChannel, null));
    final session = await link.open(queue);
    session.edit('after');
    await link.save(session, queue);
    expect(utf8.decode(bytes), 'after');
    readOnly = true;
    session.edit('keep this draft');
    await expectLater(
      link.save(session, queue),
      throwsA(
        isA<AppError>().having(
          (e) => e.code,
          'code',
          AppErrorCode.linkReadOnly,
        ),
      ),
    );
    expect(session.dirty, isTrue);
    expect(utf8.decode(bytes), 'after');
  });
}
