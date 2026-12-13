import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/ai/ai_tools.dart';
import 'package:starmd/ai/directory_tools.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
import 'package:starmd/core/errors/app_error.dart';
import 'package:starmd/files/document_drafts.dart';
import 'package:starmd/files/document_store.dart';
import 'package:starmd/files/workspace_manager.dart';
import 'package:starmd/models/model_config.dart';

import 'support/isolated_workspace.dart';

Future<Map<String, dynamic>> call(
  AiTools tools,
  String name,
  Map<String, Object?> args,
) async =>
    jsonDecode(await tools.execute(ModelToolCall(name, name, jsonEncode(args))))
        as Map<String, dynamic>;

Matcher failure(AppErrorCode code) =>
    isA<AppError>().having((error) => error.code, 'code', code);

void main() {
  test(
    'workspace directory actions reserve Wiki metadata at every depth',
    () async {
      final fixture = await IsolatedWorkspace.create();
      addTearDown(fixture.dispose);
      final store = fixture.store;
      final metadata = await Directory(p.join(store.root.path, '.starmd'))
          .create();
      final snapshot = await File(p.join(metadata.path, 'wiki.sqlite'))
          .writeAsString('wiki');
      await store.createDirectory('notes');
      final nested = await Directory(
        p.join(store.root.path, 'notes', '.StArMd'),
      ).create();
      await File(p.join(nested.path, 'private.md')).writeAsString('private');

      final invalid = throwsA(failure(AppErrorCode.invalidPath));
      await expectLater(store.createDirectory('.StArMd/child'), invalid);
      await expectLater(store.resolveDirectory('notes/.StArMd'), invalid);
      await expectLater(store.moveDirectory('.starmd', 'exposed', []), invalid);
      await expectLater(store.moveDirectory('notes', '.STarMd', []), invalid);
      await expectLater(store.open('notes/.StArMd/private.md'), invalid);
      final manager = WorkspaceManager(store);
      await manager.load();
      await expectLater(manager.openDirectory(nested.path), invalid);
      expect(manager.activeId, 'local');
      expect((await store.scan()).directories, ['notes']);
      expect((await store.listDirectory('notes')).directories, isEmpty);
      expect(await store.list(), isEmpty);

      await store.validateRepositoryPath(DocumentStore.wikiSnapshotPath);
      final access = await store.resolve(
        DocumentStore.wikiSnapshotPath,
        markdownOnly: false,
      );
      expect(access.path, snapshot.path);
      expect(await access.readAsString(), 'wiki');
    },
  );

  test(
    'legacy metadata drafts do not block ordinary private backups',
    () async {
      final fixture = await IsolatedWorkspace.create();
      addTearDown(fixture.dispose);
      final store = fixture.store;
      final journal = DraftStore(
        File(p.join(fixture.container.path, 'drafts.json')),
      );
      final legacy = DocumentDraft(
        store.root.path,
        '.starmd/old.md',
        [],
        'legacy',
        1,
      );
      final ordinary = DocumentDraft(
        store.root.path,
        'notes.md',
        [],
        'ordinary',
        1,
      );
      await journal.put(legacy);
      await journal.put(ordinary);
      expect((await journal.listAll()).map((d) => d.path), [
        legacy.path,
        ordinary.path,
      ]);
      expect((await journal.list(store)).single.path, ordinary.path);
      expect(await legacy.inspect(), DraftAccess.unavailable);
    },
  );

  test(
    'case-only rename updates the draft journal without duplicating aliases',
    () async {
      final fixture = await IsolatedWorkspace.create();
      addTearDown(fixture.dispose);
      final store = fixture.store;
      await store.createDirectory('design');
      await store.import('design/notes.md', utf8.encode('base'));
      final journal = DraftStore(
        File(p.join(fixture.container.path, 'drafts.json')),
      );
      final backup = DraftBackup(journal);
      addTearDown(backup.dispose);
      final session = await store.open('design/notes.md');
      addTearDown(session.dispose);
      backup.bind(store, session);
      addTearDown(() => backup.unbind(session));
      session.edit('draft');
      await backup.flush();
      final previous = (await journal.listAll()).single;

      final alias = DocumentStore(
        await store.resolveDirectory('design'),
        store.queue,
      );
      await journal.put(
        DocumentDraft(
          alias.root.path,
          'notes.md',
          previous.baseline,
          previous.text,
          previous.revision,
        ),
      );
      expect((await journal.listAll()).single.path, previous.path);

      await store.moveDirectory('design', 'Design', [session]);
      await backup.flush();
      final renamed = (await DraftStore(journal.file).list(store)).single;
      expect(renamed.path, 'Design/notes.md');
      expect(renamed.key, previous.key);
      expect(renamed.text, previous.text);
      expect(renamed.baseline, previous.baseline);
      expect(renamed.editedAt, previous.editedAt);
    },
    skip: !Platform.isWindows,
  );

  test(
    'directory tools require an authorization and expose strict schemas',
    () async {
      const expected = {
        'create_directory': ['path'],
        'move_directory': ['path', 'destination'],
        'rename_directory': ['path', 'new_name'],
        'delete_directory': ['path'],
      };
      final unscoped = AiTools([], null, []);
      expect(unscoped.definitions, isEmpty);
      expect(await call(unscoped, 'create_directory', {'path': 'notes/new'}), {
        'status': 'tool_not_authorized',
      });

      final scoped = AiTools(
        [],
        null,
        [],
        directories: DirectoryTools('notes', (_) async => true),
      );
      expect(scoped.definitions.map((tool) => tool.name), expected.keys);
      for (final tool in scoped.definitions) {
        for (final protocol in ModelProtocol.values) {
          final wire = tool.definition(protocol);
          final function = protocol == ModelProtocol.responses
              ? wire
              : wire['function'] as Map<String, Object>;
          final parameters = function['parameters'] as Map<String, Object>;
          expect(parameters['required'], expected[tool.name]);
          expect(parameters['additionalProperties'], isFalse);
          expect((parameters['properties'] as Map).keys, expected[tool.name]);
        }
      }
    },
  );

  test(
    'directory mutations reject paths outside the folder and extra arguments',
    () async {
      final commands = <DirectoryCommand>[];
      final tools = AiTools(
        [],
        null,
        [],
        directories: DirectoryTools('notes', (command) async {
          commands.add(command);
          return true;
        }),
      );
      for (final (name, args, status) in [
        ('create_directory', {'path': 'notes2/new'}, 'path_not_authorized'),
        ('create_directory', {'path': 'notes/../new'}, 'invalid_path'),
        ('create_directory', {'path': 'notes/.git'}, 'invalid_path'),
        ('create_directory', {'path': 7}, 'invalid_arguments'),
        ('move_directory', {'path': 'notes/source'}, 'invalid_arguments'),
        (
          'move_directory',
          {'path': 'notes/source', 'destination': 'outside/new'},
          'path_not_authorized',
        ),
        (
          'move_directory',
          {'path': 'outside/source', 'destination': 'notes/new'},
          'path_not_authorized',
        ),
        (
          'rename_directory',
          {'path': 'notes/source', 'new_name': 'nested/name'},
          'invalid_arguments',
        ),
        ('delete_directory', {'path': 'notes'}, 'path_not_authorized'),
        (
          'delete_directory',
          {'path': 'notes/source', 'confirmed': true},
          'invalid_arguments',
        ),
      ]) {
        expect(await call(tools, name, args), {
          'status': status,
        }, reason: '$args');
      }
      expect(commands, isEmpty);
      expect(
        await call(tools, 'rename_directory', {
          'path': 'notes/nested/source',
          'new_name': 'renamed',
        }),
        {
          'status': 'ok',
          'path': 'notes/nested/source',
          'destination': 'notes/nested/renamed',
        },
      );
      expect(commands.single.operation, DirectoryOperation.rename);
      expect(commands.single.destination, 'notes/nested/renamed');
    },
  );

  test('delete reports cancellation from the confirmation owner', () async {
    final commands = <DirectoryCommand>[];
    var confirmed = false;
    final tools = AiTools(
      [],
      null,
      [],
      directories: DirectoryTools('', (command) async {
        commands.add(command);
        return confirmed;
      }),
    );
    const args = {'path': 'archive'};
    expect(await call(tools, 'delete_directory', args), {
      'status': 'cancelled',
    });
    expect(commands.single.operation, DirectoryOperation.delete);
    expect(commands.single.path, 'archive');
    confirmed = true;
    expect(await call(tools, 'delete_directory', args), {
      'status': 'ok',
      'path': 'archive',
      'recycled': true,
    });
  });

  test(
    'move rejects existing targets and requires a valid destination parent',
    () async {
      final fixture = await IsolatedWorkspace.create();
      addTearDown(fixture.dispose);
      final store = fixture.store;
      await store.createDirectory('source');
      await store.createDirectory('taken');
      await store.import('source/a.md', utf8.encode('source'));
      await store.import('taken/a.md', utf8.encode('existing directory'));
      await store.import('taken.md', utf8.encode('existing file'));
      final tools = AiTools(
        [],
        null,
        [],
        directories: DirectoryTools('', (command) async {
          await store.moveDirectory(command.path, command.destination!, []);
          return true;
        }),
      );
      for (final (destination, status) in [
        ('taken', 'path_already_exists'),
        ('taken.md', 'path_already_exists'),
        ('source/child', 'invalid_path'),
        ('missing/child', 'invalid_path'),
      ]) {
        expect(
          await call(tools, 'move_directory', {
            'path': 'source',
            'destination': destination,
          }),
          {'status': status},
          reason: destination,
        );
      }
      expect(await store.list(), ['source/a.md', 'taken.md', 'taken/a.md']);
      expect(
        await (await store.resolve('source/a.md')).readAsString(),
        'source',
      );
      expect(
        await (await store.resolve('taken/a.md')).readAsString(),
        'existing directory',
      );
      expect(
        await (await store.resolve('taken.md')).readAsString(),
        'existing file',
      );
    },
  );

  test(
    'cross-level move keeps contents and the dirty session baseline',
    () async {
      final fixture = await IsolatedWorkspace.create();
      addTearDown(fixture.dispose);
      final store = fixture.store;
      const source = 'source/sub/a.md';
      const destination = 'target/moved/sub/a.md';
      final original = [239, 187, 191, ...utf8.encode('draft source\r\n')];
      await store.createDirectory('source');
      await store.createDirectory('source/sub');
      await store.createDirectory('target');
      await store.import(source, original);
      await File(p.join(store.root.path, 'source', 'attachment.bin'))
          .writeAsBytes([0, 255]);
      final session = await store.open(source);
      addTearDown(session.dispose);
      session.edit('unsaved draft\r\n');
      final revision = session.revision;

      await store.moveDirectory('source', 'target/moved', [session]);
      expect((await store.scan()).directories, [
        'target',
        'target/moved',
        'target/moved/sub',
      ]);
      expect(await store.list(), [destination]);
      expect(
        await File(p.join(store.root.path, 'target', 'moved', 'attachment.bin'))
            .readAsBytes(),
        [0, 255],
      );
      expect(session.path, destination);
      expect(session.text, 'unsaved draft\r\n');
      expect(session.revision, revision);
      expect(session.dirty, isTrue);
      expect(session.baselineBytes, original);

      final file = await store.resolve(destination);
      expect(await file.readAsBytes(), original);
      await file.writeAsString('external edit');
      await expectLater(
        store.save(session),
        throwsA(failure(AppErrorCode.fileChangedExternally)),
      );
      expect(await file.readAsString(), 'external edit');
      expect(session.dirty, isTrue);
    },
  );

  test('queued create and move check cancellation before writing', () async {
    final fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    final store = fixture.store;
    await store.createDirectory('source');
    final hold = Completer<void>();
    final blocked = store.queue.run(() => hold.future);
    var cancelled = false;
    void checkCurrent() {
      if (cancelled) throw const AppError(AppErrorCode.operationCancelled);
    }

    final create = store.createDirectory('new', beforeWrite: checkCurrent);
    final move = store.moveDirectory(
      'source',
      'moved',
      [],
      beforeWrite: checkCurrent,
    );
    final createCheck = expectLater(
      create,
      throwsA(failure(AppErrorCode.operationCancelled)),
    );
    final moveCheck = expectLater(
      move,
      throwsA(failure(AppErrorCode.operationCancelled)),
    );
    cancelled = true;
    hold.complete();
    await Future.wait([blocked, createCheck, moveCheck]);
    expect((await store.scan()).directories, ['source']);
  });
}
