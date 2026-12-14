import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import '../editor/live_document_controller.dart';
import '../files/document_store.dart';
import 'ai_scope.dart';

class _ProposalQueue extends WorkspaceQueue {
  int operations = 0;
}

/// Application-private atomic store for lightweight pending Markdown edit
/// proposals. Keeps chat history records strictly inert receipts while allowing
/// untouched files' pending proposals to resume review after a process restart.
/// Never stores credentials or full document copies.
class PendingProposalStore {
  PendingProposalStore(this.directory);
  final Directory directory;

  static const formatVersion = 2;
  static final _queues = <String, _ProposalQueue>{};

  static String keyFor({
    required String workspaceRoot,
    required String sessionId,
    required int turnIndex,
  }) => sha256
      .convert(
        utf8.encode('${p.canonicalize(workspaceRoot)}\n$sessionId\n$turnIndex'),
      )
      .toString();

  static String contentHash(String content) =>
      sha256.convert(utf8.encode(content)).toString();

  File _file(String name) => File(p.join(directory.path, name));
  File _recordFile(String key) => _file('$key.json');
  File _pendingFile(String key) => _file('$key.pending');

  Future<FileSystemEntityType> _fileType(File file) async {
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type != FileSystemEntityType.notFound &&
        type != FileSystemEntityType.file) {
      throw const AppError(AppErrorCode.storageFailed);
    }
    return type;
  }

  Future<T> _locked<T>(Future<T> Function() work) {
    final key = p.canonicalize(directory.absolute.path);
    final queue = _queues.putIfAbsent(key, _ProposalQueue.new);
    queue.operations++;
    return queue.run(() => _withFileLock(work)).whenComplete(() {
      if (--queue.operations == 0) _queues.remove(key);
    });
  }

  Future<T> _withFileLock<T>(Future<T> Function() work) async {
    RandomAccessFile? lock;
    try {
      await directory.create(recursive: true);
      if (await FileSystemEntity.type(directory.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        throw const AppError(AppErrorCode.storageFailed);
      }
      final lockFile = _file('proposals.lock');
      await _fileType(lockFile);
      lock = await lockFile.open(mode: FileMode.append);
      await lock.lock(FileLock.blockingExclusive);
      return await work();
    } on FileSystemException {
      throw const AppError(AppErrorCode.storageFailed);
    } finally {
      await lock?.close();
    }
  }

  /// Persists only pending Markdown proposals with their target content hashes.
  /// Deletes any existing record when no proposals remain pending.
  Future<void> save({
    required String workspaceRoot,
    required String sessionId,
    required int turnIndex,
    required List<AiEditProposal> proposals,
  }) {
    final pendingItems = [
      for (final proposal in proposals)
        if (proposal.pending)
          {
            'path': proposal.snapshot.path,
            'wholeFile': !proposal.snapshot.selectedRange,
            'fullLength': proposal.snapshot.raw.length,
            'fullContentHash': contentHash(proposal.snapshot.raw),
            'contentHash': contentHash(proposal.snapshot.content),
            'rangeStart': proposal.snapshot.start,
            'rangeEnd': proposal.snapshot.end,
            'edits': [
              for (final edit in proposal.edits)
                {'old_text': edit.before, 'new_text': edit.after},
            ],
          },
    ];
    final key = keyFor(
      workspaceRoot: workspaceRoot,
      sessionId: sessionId,
      turnIndex: turnIndex,
    );
    if (pendingItems.isEmpty) {
      return delete(
        workspaceRoot: workspaceRoot,
        sessionId: sessionId,
        turnIndex: turnIndex,
      );
    }
    final payload = {
      'version': formatVersion,
      'workspace': p.canonicalize(workspaceRoot),
      'sessionId': sessionId,
      'turnIndex': turnIndex,
      'proposals': pendingItems,
    };
    return _locked(() async {
      final destination = _recordFile(key);
      final staging = _pendingFile(key);
      await _fileType(destination);
      await _fileType(staging);
      final body = jsonEncode(payload);
      final digest = sha256.convert(utf8.encode(body)).toString();
      final envelope =
          '{"version":$formatVersion,"sha256":"$digest","data":$body}';
      try {
        await staging.writeAsString(envelope, flush: true);
        await staging.rename(destination.path);
      } finally {
        if (await staging.exists()) await staging.delete();
      }
    });
  }

  /// Reconstructs live pending proposals for targets whose current authorized
  /// content hash and bounds still match identically. Modified, missing or
  /// unauthorized targets are safely skipped (falling back to inert receipts).
  Future<List<AiEditProposal>> restore({
    required DocumentStore store,
    required Future<LiveDocumentController> Function(String path) document,
    required bool Function() authorized,
    required String sessionId,
    required int turnIndex,
  }) async {
    if (!authorized()) return const [];
    final canonicalRoot = p.canonicalize(store.root.absolute.path);
    final key = keyFor(
      workspaceRoot: canonicalRoot,
      sessionId: sessionId,
      turnIndex: turnIndex,
    );
    final data = await _locked(() async {
      final file = _recordFile(key);
      if (await _fileType(file) == FileSystemEntityType.notFound) return null;
      try {
        final raw = utf8.decode(await file.readAsBytes());
        final envelope = jsonDecode(raw);
        if (envelope is! Map ||
            envelope['version'] != formatVersion ||
            envelope['data'] is! Map<String, dynamic>) {
          return null;
        }
        final inner = envelope['data'] as Map<String, dynamic>;
        final digest = sha256
            .convert(utf8.encode(jsonEncode(inner)))
            .toString();
        if (envelope['sha256'] != digest) return null;
        return inner;
      } catch (_) {
        return null;
      }
    });
    if (data == null ||
        data['version'] != formatVersion ||
        data['workspace'] != canonicalRoot ||
        data['sessionId'] != sessionId ||
        data['turnIndex'] != turnIndex ||
        data['proposals'] is! List) {
      return const [];
    }
    final restored = <AiEditProposal>[];
    for (final rawItem in data['proposals'] as List) {
      if (!authorized()) return const [];
      if (rawItem is! Map<String, dynamic>) continue;
      final path = rawItem['path'];
      final wholeFile = rawItem['wholeFile'];
      final fullLength = rawItem['fullLength'];
      final expectedFullHash = rawItem['fullContentHash'];
      final expectedHash = rawItem['contentHash'];
      final rangeStart = rawItem['rangeStart'];
      final rangeEnd = rawItem['rangeEnd'];
      final rawEdits = rawItem['edits'];
      if (path is! String ||
          !DocumentStore.validRelativePath(path, markdownOnly: true) ||
          wholeFile is! bool ||
          fullLength is! int ||
          fullLength < 0 ||
          expectedFullHash is! String ||
          expectedHash is! String ||
          rangeStart is! int ||
          rangeEnd is! int ||
          rangeStart < 0 ||
          rangeEnd < rangeStart ||
          rangeEnd > fullLength ||
          (wholeFile && (rangeStart != 0 || rangeEnd != fullLength)) ||
          rawEdits is! List ||
          rawEdits.isEmpty) {
        continue;
      }
      try {
        final controller = await document(path);
        final rawText = controller.source.session.text;
        if (rawText.length != fullLength ||
            contentHash(rawText) != expectedFullHash) {
          continue;
        }
        final selection = wholeFile
            ? null
            : AiSelection(
                rangeStart,
                rangeEnd,
                controller.source.session.revision,
                rawText,
              );
        final snapshot = await AiDocumentSnapshot.capture(
          store,
          controller,
          selection,
        );
        if (snapshot.selectedRange == wholeFile ||
            snapshot.start != rangeStart ||
            snapshot.end != rangeEnd ||
            snapshot.raw.length != fullLength ||
            contentHash(snapshot.raw) != expectedFullHash ||
            contentHash(snapshot.content) != expectedHash) {
          continue;
        }
        final items = <Object?>[
          for (final edit in rawEdits)
            if (edit is Map &&
                edit['old_text'] is String &&
                edit['new_text'] is String)
              {
                'path': path,
                'old_text': edit['old_text'],
                'new_text': edit['new_text'],
              },
        ];
        if (items.length != rawEdits.length) continue;
        if (items.singleOrNull
            case {'old_text': '', 'new_text': final String content}
            when wholeFile && rawText.isEmpty) {
          AiEditProposal.validateInitialContent(content);
          restored.add(AiEditProposal.initialContent(snapshot, content));
          continue;
        }
        final proposal = AiEditProposal.validateEdits(items, [snapshot]).single;
        restored.add(proposal);
      } catch (_) {
        // Any disk change, missing file, or invalid patch safely degrades to
        // the inert history receipt.
      }
    }
    return List.unmodifiable(restored);
  }

  /// Removes persisted pending proposals for a turn.
  Future<void> delete({
    required String workspaceRoot,
    required String sessionId,
    required int turnIndex,
  }) {
    final key = keyFor(
      workspaceRoot: workspaceRoot,
      sessionId: sessionId,
      turnIndex: turnIndex,
    );
    return _locked(() async {
      final file = _recordFile(key);
      if (await _fileType(file) != FileSystemEntityType.notFound) {
        await file.delete();
      }
    });
  }
}
