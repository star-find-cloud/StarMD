import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:starmd/ai/chat_history_store.dart';
import 'package:starmd/ai/chat_session.dart';
import 'package:starmd/ai/legacy_chat_archive.dart';
import 'package:starmd/core/errors/app_error.dart';

const _v1Id = 'chat-11111111111111111111111111111111';
const _v2Id = 'chat-22222222222222222222222222222222';
const _archivedId = 'chat-33333333333333333333333333333333';
const _trashedId = 'chat-44444444444444444444444444444444';

Map<String, dynamic> _record(
  String id,
  String workspace, {
  int version = 2,
  String? folder,
  String draft = '',
  bool archived = false,
  String? trashId,
  List<Map<String, dynamic>> turns = const [],
}) => {
  'version': version,
  'id': id,
  'workspace': workspace,
  'folder': folder,
  'draft': draft,
  'references': ['docs/a.md'],
  'needsReselection': ['docs/a.md'],
  'modelId': 'legacy-model',
  'modelApiId': 'legacy-api',
  'archived': archived,
  'trashId': trashId,
  'turns': turns,
};

Map<String, dynamic> _turn(
  String prompt,
  String response, {
  String state = 'complete',
  bool filesChanged = false,
  List<Map<String, dynamic>> proposals = const [],
}) => {
  'prompt': prompt,
  'response': response,
  'state': state,
  'filesChanged': filesChanged,
  'attempt': 2,
  'at': '2026-12-15T13:00:00Z',
  'folder': 'docs',
  'paths': ['docs/a.md'],
  'modelLabel': 'Historical model',
  'modelApiId': 'legacy-api',
  'modelDigest': 'a' * 64,
  'identityDigest': 'b' * 64,
  'folderDigest': 'c' * 64,
  'replay': true,
  'versions': {'docs/a.md': "1:2:3:${'d' * 64}"},
  'proposals': proposals,
  'usage': [
    {
      'at': '2026-12-15T13:00:01Z',
      'bytes': 25,
      'input': 3,
      'output': 4,
      'total': 7,
    },
  ],
};

void main() {
  late Directory owner, worktree, history;
  late ChatHistoryStore writer;
  late LegacyChatArchive archive;

  setUp(() async {
    owner = await Directory.systemTemp.createTemp('starmd-legacy-archive-');
    addTearDown(() => owner.delete(recursive: true));
    worktree = await Directory(p.join(owner.path, 'worktree')).create();
    history = Directory(p.join(owner.path, 'private', 'chat-history'));
    writer = ChatHistoryStore(history);
    archive = LegacyChatArchive(history);
    await writer.load();
  });

  File historyFile(String name) => File(p.join(history.path, name));

  Future<Map<String, List<int>?>> files() async => {
    for (final entry
        in await owner.list(recursive: true, followLinks: false).toList())
      p.relative(entry.path, from: owner.path): entry is File
          ? await entry.readAsBytes()
          : null,
  };

  test('mixed committed v1/v2 records remain display-only', () async {
    final workspace = worktree.path;
    final elsewhere = p.join(owner.path, 'other-worktree');
    final absentWorkspace = p.join(owner.path, 'unavailable-worktree');
    await Directory(p.join(workspace, 'docs')).create();
    final source = await File(p.join(workspace, 'docs', 'a.md'))
        .writeAsString('Only the current worktree has this text.');
    await writer.save([
      _record(
        _v1Id,
        workspace,
        version: 1,
        folder: 'docs',
        turns: [
          _turn(
            'Old prompt',
            'Old answer',
            proposals: [
              {'kind': 'markdown', 'path': 'docs/a.md', 'applied': true},
              {'kind': 'git', 'path': 'docs/a.md', 'applied': false},
            ],
          ),
        ],
      ),
      _record(
        _v2Id,
        workspace,
        folder: 'notes',
        draft: 'Unsent follow-up',
        turns: [
          _turn(
            'Second conversation',
            'Final text',
            proposals: [
              {'kind': 'markdown', 'path': 'docs/a.md', 'state': 'rejected'},
            ],
          ),
          _turn(
            'Pending prompt',
            'Partial text',
            state: 'pending',
            filesChanged: true,
          ),
        ],
      ),
      _record(
        _archivedId,
        elsewhere,
        version: 1,
        archived: true,
        draft: 'Archived unfinished input',
      ),
      _record(
        _trashedId,
        absentWorkspace,
        archived: true,
        trashId: 'legacy-trash',
        draft: 'Unfinished input while the folder is in trash',
      ),
    ]);
    // Neither the uncommitted archive nor the legacy proposal sidecar is a
    // source of actionable payloads. The directory snapshot also detects
    // SQLite creation, even when there are no new sessions yet.
    await historyFile('pending.json').writeAsString('UNCOMMITTED_ARCHIVE');
    final proposalDir = await Directory(
      p.join(history.parent.path, 'pending-proposals'),
    ).create();
    await File(p.join(proposalDir.path, 'receipt.json'))
        .writeAsString('UNREAD_PROPOSAL_BODY');
    final before = await files();

    final records = await archive.read();
    expect(records.map((record) => record.id), [
      _v1Id,
      _v2Id,
      _archivedId,
      _trashedId,
    ]);
    expect(records.take(2).map((record) => record.workspace), [
      workspace,
      workspace,
    ]);
    expect(records.take(2).map((record) => record.folder), ['docs', 'notes']);
    expect(records[0].modelId, 'legacy-model');
    expect(records[0].modelApiId, 'legacy-api');
    final old = records[0].turns.single;
    expect(old.response, 'Old answer');
    expect(old.modelLabel, 'Historical model');
    expect(old.usage.single.total, 7);
    expect(old.receipts.map((receipt) => receipt.applied), [true, false]);
    expect(old.receipts.last.kind, HistoryProposalKind.git);

    expect(records[1].draft, 'Unsent follow-up');
    final turns = records[1].turns;
    expect(turns.map((turn) => turn.prompt), [
      'Second conversation',
      'Pending prompt',
    ]);
    expect(turns.first.receipts.single.rejected, isTrue);
    final pending = turns.last;
    expect(pending.state, ChatTurnState.interrupted);
    expect(pending.response, 'Partial text');
    expect(pending.reportedFileChanges, isTrue);
    expect(pending.attempt, 2);
    expect(pending.startedAt?.toUtc(), DateTime.utc(2026, 12, 15, 13));
    expect(pending.receipts, isEmpty);

    expect(records[2].archived, isTrue);
    expect(records[2].workspace, elsewhere);
    expect(records[2].draft, 'Archived unfinished input');
    expect(
      records[3].archived,
      isFalse,
    ); // Public decoder treats trash separately.
    expect(records[3].trashId, 'legacy-trash');
    expect(records[3].workspace, absentWorkspace);
    expect(records[3].turns, isEmpty);
    expect(await Directory(absentWorkspace).exists(), isFalse);
    expect(
      await source.readAsString(),
      'Only the current worktree has this text.',
    );

    // No controller/request objects or mutable collection are returned; old
    // worktree/sidecars/archive contents and the owner directory stay intact.
    expect(() => records.clear(), throwsUnsupportedError);
    expect(() => turns.clear(), throwsUnsupportedError);
    expect(() => old.receipts.clear(), throwsUnsupportedError);
    expect(await files(), before);
  });

  test(
    'valid primary wins; damaged primary reads mirror without repair',
    () async {
      await writer.save([
        _record(_v1Id, worktree.path, draft: 'Last committed'),
      ]);
      final primary = historyFile('history.json');
      final committed = await primary.readAsBytes();
      await writer.save([_record(_v2Id, worktree.path, draft: 'Newer mirror')]);
      await primary.writeAsBytes(committed);
      await historyFile('pending.json').writeAsString('{"partial":');
      final before = await files();
      expect((await archive.read()).single.draft, 'Last committed');
      expect(await files(), before);

      await primary.writeAsBytes([255]); // Invalid UTF-8, not a newer schema.
      final damaged = await files();
      expect((await archive.read()).single.draft, 'Newer mirror');
      expect(await files(), damaged);
    },
  );

  test(
    'refuses future envelope even with known mirror, without writing',
    () async {
      await writer.save([_record(_v1Id, worktree.path)]);
      final primary = historyFile('history.json');
      await primary.writeAsString(
        (await primary.readAsString()).replaceFirst(
          '"version":1',
          '"version":99',
        ),
      );
      final before = await files();
      await expectLater(
        archive.read(),
        throwsA(
          isA<AppError>().having(
            (error) => error.code,
            'code',
            AppErrorCode.storageFailed,
          ),
        ),
      );
      expect(await files(), before);
    },
  );

  test('refuses a future record without returning a partial archive', () async {
    await writer.save([
      _record(_v1Id, worktree.path, version: 1),
      _record(_v2Id, worktree.path, version: 99),
    ]);
    final before = await files();
    await expectLater(archive.read(), throwsFormatException);
    expect(await files(), before);
  });
}
