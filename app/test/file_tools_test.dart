import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:starmd/ai/ai_scope.dart';
import 'package:starmd/ai/ai_tools.dart';
import 'package:starmd/ai/directory_tools.dart';
import 'package:starmd/ai/model_tool_protocol.dart';
import 'package:starmd/core/errors/app_error.dart';

import 'support/isolated_workspace.dart';

void main() {
  test('file tools require whole Markdown files and validate both paths before dispatch', () async {
    final calls = <DirectoryCommand>[];
    final paths = {'docs/a.md', 'docs/selection.md'};
    final tools = AiTools(
      [],
      null,
      [],
      folderPaths: paths,
      directories: DirectoryTools(
        'docs',
        null,
        filePaths: paths,
        selections: const {'docs/selection.md': AiSelection(0, 1, 0, 'ab')},
        index: () => ['docs', 'docs/nested'],
        runFile: (command, _) async {
          calls.add(command);
          return true;
        },
      ),
    );
    Future<String> status(String name, Map<String, Object?> args) async {
      final result = await tools.execute(
        ModelToolCall(name, name, jsonEncode(args)),
      );
      return jsonDecode(result)['status'] as String;
    }

    const path = 'docs/a.md';
    for (final invalid in [
      'docs/../b.md',
      'docs/.Git/x.md',
      'docs/.sTaRmD/x.md',
      'docs/a.txt',
      'C:/a.md',
      r'docs\x.md',
    ]) {
      expect(await status('create_file', {'path': invalid}), 'invalid_path');
      expect(
        await status('move_file', {'path': path, 'destination': invalid}),
        'invalid_path',
      );
    }
    for (final source in [
      'docs/selection.md',
      'docs/unlisted.md',
      'docs2/a.md',
    ]) {
      expect(
        await status('delete_file', {'path': source}),
        'path_not_authorized',
      );
    }
    expect(
      await status('create_file', {'path': 'other/new.md'}),
      'path_not_authorized',
    );
    expect(
      await status('move_file', {'path': path, 'destination': 'other/a.md'}),
      'path_not_authorized',
    );
    expect(
      await status('rename_file', {'path': path, 'new_name': 'nested/a.md'}),
      'invalid_arguments',
    );
    expect(
      await status('delete_file', {'path': path, 'confirmed': true}),
      'invalid_arguments',
    );
    expect(
      await status('create_file', {'path': 'docs/new.md', 'content': 42}),
      'invalid_arguments',
    );
    expect(
      await status('create_file', {
        'path': 'docs/new.md',
        'content': 'x\u0000',
      }),
      'invalid_proposal',
    );
    expect(
      await status('create_file', {
        'path': 'docs/new.md',
        'content': 'x' * (AiEditProposal.maxProposalBytes + 1),
      }),
      AiTools.proposalLimitStatus,
    );
    expect(calls, isEmpty);

    expect(
      await status('move_file', {
        'path': Platform.isWindows ? 'DOCS/A.MD' : path,
        'destination': Platform.isWindows
            ? 'Docs/Nested/A.md'
            : 'docs/nested/A.md',
      }),
      'ok',
    );
    expect(calls.single.path, path);
    expect(calls.single.destination, 'docs/nested/A.md');
    tools.retirePaths((item) => item == path);
    expect(await status('delete_file', {'path': path}), 'path_not_authorized');
    expect(
      await status('rename_file', {
        'path': 'docs/nested/A.md',
        'new_name': 'b.md',
      }),
      'ok',
    );
    expect(
      await status('delete_file', {'path': 'docs/nested/A.md'}),
      'path_not_authorized',
    );
    expect(await status('delete_file', {'path': 'docs/nested/b.md'}), 'ok');
    expect(
      await status('delete_file', {'path': 'docs/nested/b.md'}),
      'path_not_authorized',
    );
    expect(calls, hasLength(3));
  });

  test(
    'Windows case-only rename preserves bytes and on-disk spelling',
    () async {
      final fixture = await IsolatedWorkspace.create();
      addTearDown(fixture.dispose);
      final store = fixture.store;
      final original = utf8.encode('# Notes\r\n');
      await store.import('notes.md', original);
      final session = await store.open('notes.md');
      addTearDown(session.dispose);
      await store.rename(session, 'Notes.md', allowCaseOnly: true);
      expect(session.path, 'Notes.md');
      expect(await store.list(), ['Notes.md']);
      expect(await (await store.resolve('Notes.md')).readAsBytes(), original);
    },
    skip: !Platform.isWindows,
  );

  test('cancelled writes preserve management, directory changes follow whole files only', () async {
    final tools = DirectoryTools(
      'docs',
      (_) async => true,
      filePaths: const {'docs/d/a.md', 'docs/d/selection.md'},
      selections: const {'docs/d/selection.md': AiSelection(0, 1, 0, 'ab')},
      runFile: (command, _) async =>
          command.operation != DirectoryOperation.delete,
    );
    Future<String> act(String name, String path, [String? leaf]) async =>
        jsonDecode(
              await tools.execute(name, {'path': path, 'new_name': ?leaf}),
            )['status']
            as String;
    expect(await act('delete_file', 'docs/d/a.md'), 'cancelled');
    expect(await act('rename_directory', 'docs/d', 'e'), 'ok');
    expect(await act('delete_file', 'docs/d/a.md'), 'path_not_authorized');
    expect(
      await act('delete_file', 'docs/e/selection.md'),
      'path_not_authorized',
    );
    expect(await act('delete_file', 'docs/e/a.md'), 'cancelled');
    expect(await act('delete_directory', 'docs/e'), 'ok');
    expect(await act('delete_file', 'docs/e/a.md'), 'path_not_authorized');
  });

  test('revoked file operations stop in the queue before changing disk or session paths', () async {
    final fixture = await IsolatedWorkspace.create();
    addTearDown(fixture.dispose);
    final store = fixture.store;
    await store.import('a.md', utf8.encode('original'));
    final session = await store.open('a.md');
    addTearDown(session.dispose);
    void revoked() => throw const AppError(AppErrorCode.operationCancelled);
    final cancelled = throwsA(
      isA<AppError>().having(
        (e) => e.code,
        'code',
        AppErrorCode.operationCancelled,
      ),
    );
    await expectLater(
      store.createEmptyMarkdown('b.md', beforeWrite: revoked),
      cancelled,
    );
    await expectLater(
      store.rename(session, 'b.md', beforeWrite: revoked),
      cancelled,
    );
    await expectLater(store.delete(session, beforeWrite: revoked), cancelled);
    expect(await store.list(), ['a.md']);
    expect(session.path, 'a.md');
    expect(await (await store.resolve('a.md')).readAsString(), 'original');
  });
}
