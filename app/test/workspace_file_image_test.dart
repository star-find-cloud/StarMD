import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/ai/file_tools/workspace_file_identity.dart';
import 'package:starmd/ai/file_tools/workspace_file_image.dart';
import 'package:starmd/ai/file_tools/workspace_file_writer.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/files/document_store.dart';

class _ConcurrentEdit extends DocumentStore {
  _ConcurrentEdit(super.root, super.queue);

  var resolutions = 0;

  @override
  Future<File> resolve(String relative, {bool markdownOnly = true}) async {
    final file = await super.resolve(relative, markdownOnly: markdownOnly);
    if (++resolutions == 2) {
      final modified = await file.lastModified();
      await file.writeAsString('new');
      await file.setLastModified(modified);
    }
    return file;
  }
}

void main() {
  late Directory root;
  late DocumentStore workspace;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('starmd-image-');
    workspace = DocumentStore(root, WorkspaceQueue());
  });
  tearDown(() => root.delete(recursive: true));

  Future<WorkspaceFileImage> weak(String path) => WorkspaceFileImage.capture(
    workspace,
    path,
    identityOf: (_, {required directory}) => null,
  );

  test('weak evidence preserves bytes and detects a changed version', () async {
    const path = 'Data.bin';
    final missing = await weak(path);
    expect(missing.reliable, isTrue);
    expect(missing.bytes, isNull);
    final file = await File(p.join(root.path, path)).writeAsBytes([0xff, 0]);
    final image = await weak(path);
    expect(image.reliable, isFalse);
    expect(image.bytes, [0xff, 0]);
    expect(
      image.mode,
      Platform.isWindows ? null : (await file.stat()).mode & 511,
    );
    expect((await weak(path)).version, image.version);
    final strong = WorkspaceFileImage.existing(
      'linux:8:1:42:1.0:2.0:3.0',
      image.bytes!,
      image.mode,
      image.name,
      false,
    );
    expect(strong.reliable, isTrue);
    expect(image.version, isNot(strong.version));
    await file.setLastModified(DateTime.utc(2020));
    expect((await weak(path)).version, isNot(image.version));
  });

  test('a same-length external edit during capture is kept', () async {
    workspace = _ConcurrentEdit(root, WorkspaceQueue());
    final file = await File(p.join(root.path, 'a')).writeAsString('old');
    await expectLater(
      weak('a'),
      throwsA(
        isA<AppError>().having(
          (error) => error.code,
          'code',
          AppErrorCode.fileChangedExternally,
        ),
      ),
    );
    expect(await file.readAsString(), 'new');
  });

  test(
    'writer rejects a same-byte replacement before dispatch without a journal',
    () async {
      final writer = WorkspaceFileWriter(workspace);
      final file = await File(p.join(root.path, 'note.md'))
          .writeAsString('old');
      final original = await writer.capture('note.md');
      await file.rename(p.join(root.path, 'saved.md'));
      await File(p.join(root.path, 'note.md')).writeAsString('old');
      await expectLater(
        writer.apply(
          'note.md',
          original,
          [1],
          dispatch: () => fail('unexpected dispatch'),
          applied: (_) async => fail('unexpected write'),
        ),
        throwsA(
          isA<AppError>().having(
            (e) => e.code,
            'code',
            AppErrorCode.fileChangedExternally,
          ),
        ),
      );
      expect(await file.readAsString(), 'old');
    },
    skip: !Platform.isWindows && !Platform.isLinux,
  );

  test('a weak directory version ignores child churn', () async {
    final dir = await Directory(p.join(root.path, 'folder')).create();
    final before = await weak('folder');
    expect(before.directory, isTrue);
    expect(before.reliable, isFalse);
    await File(p.join(dir.path, 'child')).writeAsString('new');
    expect((await weak('folder')).version, before.version);
  });

  test(
    'Windows checks the actual leaf spelling even without a file id',
    () async {
      await File(p.join(root.path, 'Note.md')).writeAsString('text');
      final checked = <String>[];
      final image = await WorkspaceFileImage.capture(
        workspace,
        'note.md',
        checkPath: checked.add,
        identityOf: (_, {required directory}) => null,
      );
      expect(image.name, 'Note.md');
      expect(checked, containsAll(['note.md', 'Note.md']));
    },
    skip: !Platform.isWindows,
  );

  test(
    'a Windows rename can inherit creation time without changing file ID',
    () {
      final id = List.generate(24, (i) => i).join(':');
      final staged = 'windows:$id:10:11:12';
      final installed = 'windows:$id:1:13:12';
      final replacement = installed.replaceFirst(':23:', ':24:');
      expect(workspaceFileEntryId(installed), workspaceFileEntryId(staged));
      expect(
        workspaceFileEntryId(replacement),
        isNot(workspaceFileEntryId(staged)),
      );
      final image = WorkspaceFileImage.existing(
        installed,
        Uint8List(0),
        null,
        'a.md',
        false,
      );
      expect(image.matchesIdentity(staged), isFalse);
      expect(image.matchesIdentity(installed), isTrue);
    },
  );

  test('statx preserves full versions and handles missing birth time', () {
    final data = ByteData(256)
      ..setUint32(0, 0x9c1, Endian.host)
      ..setUint16(28, 0x8000, Endian.host)
      ..setUint64(32, 42, Endian.host)
      ..setInt64(80, 1, Endian.host)
      ..setInt64(96, 2, Endian.host)
      ..setInt64(112, 3, Endian.host)
      ..setUint32(136, 8, Endian.host)
      ..setUint32(140, 1, Endian.host);
    expect(
      statxFileIdentity(data, directory: false),
      'linux:8:1:42:1.0:2.0:3.0',
    );
    data.setUint32(0, 0x1c1, Endian.host);
    expect(statxFileIdentity(data, directory: false), 'linux:8:1:42:-:2.0:3.0');
    data.setUint16(28, 0x4000, Endian.host);
    expect(statxFileIdentity(data, directory: true), startsWith('weak:'));
    data.setUint32(0, 0x901, Endian.host);
    expect(statxFileIdentity(data, directory: true), 'linux:8:1:42:1.0');
  });
}
