import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import '../files/document_store.dart';
import 'wiki_git.dart';
import 'wiki_check.dart';
import 'wiki_evidence.dart';
import 'wiki_history.dart';
import 'wiki_merge.dart';
import 'wiki_store.dart';

Future<String?> _digest(File file) async => await file.exists()
    ? (await sha256.bind(file.openRead()).first).toString()
    : null;

Future<String> _blobId(File file) async {
  Stream<List<int>> content() async* {
    yield utf8.encode('blob ${await file.length()}\u0000');
    yield* file.openRead();
  }

  return (await sha1.bind(content()).first).toString();
}

class WikiReview {
  WikiReview(
    this.workspace,
    this.directory,
    this.git,
    this.original,
    this.local,
    this.remote,
    this.plan,
  );
  final WikiWorkspace workspace;
  final Directory directory;
  final WikiGitState git;
  final String? original;
  final WikiHistory local, remote;
  final WikiMergePlan plan;
  final String id = wikiId();
  bool _closed = false;
  Future<void> validate() async {
    if (_closed ||
        (await inspectWikiGit(workspace.root)).fingerprint != git.fingerprint ||
        await _digest(await workspace._snapshot()) != original) {
      throw const AppError(AppErrorCode.mergeStale);
    }
  }

  Future<void> cancel() async {
    if (_closed) return;
    _closed = true;
    local.store.close();
    remote.store.close();
    await directory.delete(recursive: true);
  }
}

class WikiWorkspace {
  WikiWorkspace(this.documents, this.privateRoot);
  final Directory privateRoot;
  final DocumentStore documents;
  String get root => documents.root.absolute.path;
  Directory get _home => wikiRuntimeFile(privateRoot, documents.root).parent;
  File get _intent => File(p.join(_home.path, 'pending.json'));

  Future<T> _locked<T>(Future<T> Function() action) =>
      documents.queue.run(() async {
        await _home.create(recursive: true);
        final lock = await File(p.join(_home.path, 'workspace.lock'))
            .open(mode: FileMode.append);
        try {
          try {
            await lock.lock();
          } on FileSystemException {
            throw const AppError(AppErrorCode.repositoryBusy);
          }
          return await action();
        } finally {
          await lock.close();
        }
      });

  Future<String> authorization() async {
    final state = await inspectWikiGit(root);
    if (!state.conflicted || state.mergeHead == null) {
      throw const AppError(AppErrorCode.mergeUnsupported);
    }
    return sha256
        .convert(
          utf8.encode(
            jsonEncode([
              root,
              state.fingerprint,
              await _digest(await _snapshot()),
            ]),
          ),
        )
        .toString();
  }

  Future<File> _snapshot() async {
    await documents.validateRepositoryPath(wikiSnapshotPath);
    final file = File(p.join(root, wikiSnapshotPath));
    for (final suffix in ['-wal', '-shm', '-journal']) {
      if (await FileSystemEntity.type(
            '${file.path}$suffix',
            followLinks: false,
          ) !=
          FileSystemEntityType.notFound) {
        throw const AppError(AppErrorCode.repositoryBusy);
      }
    }
    return file;
  }

  Future<Directory> _scratch() async {
    await _home.create(recursive: true);
    return _home.createTemp('review-');
  }

  Future<List<WikiRelation>> sourceHints() async {
    final git = await _publicationState();
    if (git.mergeHead != null || git.conflicted || await pending) {
      throw const AppError(AppErrorCode.mergeStale);
    }
    return relations();
  }

  /// Query on-disk knowledge without creating an empty tracked database.
  Future<List<WikiRelation>> relations() => _locked(() async {
    final file = await _snapshot();
    if (!await file.exists()) return <WikiRelation>[];
    final db = await WikiStore.open(file);
    try {
      return db.relations.values.toList();
    } finally {
      db.close();
    }
  });

  /// The edit buffer and SQLite WAL stay private. Publish only on explicit save.
  Future<void> edit(WikiRelation? before, WikiRelation? after) =>
      _locked(() async {
        if (before == null && after == null) {
          throw const AppError(AppErrorCode.invalidInput);
        }
        if (await _intent.exists()) {
          throw const AppError(AppErrorCode.repositoryBusy);
        }
        final git = await _publicationState();
        if (git.conflicted) throw const AppError(AppErrorCode.repositoryBusy);
        final file = await _snapshot(), original = await _digest(file);
        final dir = await _scratch();
        try {
          final runtime = File(p.join(dir.path, 'runtime.sqlite'));
          if (original != null) await file.copy(runtime.path);
          final db = await WikiStore.open(
            runtime,
            create: original == null,
            writable: true,
          );
          try {
            final id = before?.id ?? after!.id;
            if (!sameRelation(db.relations[id], before)) {
              throw const AppError(AppErrorCode.mergeStale);
            }
            final history = WikiHistory(db);
            history.write(history.head, {id: after});
            await _preparePublication(db, git, original, false);
          } finally {
            db.close();
          }
          await _resume();
        } finally {
          await dir.delete(recursive: true);
        }
      });

  Future<WikiReview> prepare() => _locked(() async {
    if (await _intent.exists()) {
      throw const AppError(AppErrorCode.repositoryBusy);
    }
    final git = await inspectWikiGit(root);
    if (git.mergeHead == null ||
        !git.entries.containsKey(2) ||
        !git.entries.containsKey(3)) {
      throw const AppError(AppErrorCode.mergeUnsupported);
    }
    final file = await _snapshot();
    final original = await _digest(file);
    final dir = await _scratch();
    WikiStore? local, remote, base;
    try {
      Future<WikiStore> load(int stage) async {
        final target = File(p.join(dir.path, 'stage-$stage.sqlite'));
        await copyWikiStage(root, git, stage, target);
        return WikiStore.open(target, writable: true);
      }

      // Git usually leaves ours in the worktree after a binary conflict. An
      // independently edited worktree must never be discarded by applying stages.
      final diskBlob = await _blobId(file);
      if (![git.entries[2], git.entries[3]].contains(diskBlob)) {
        throw const AppError(AppErrorCode.mergeStale);
      }
      local = await load(2);
      remote = await load(3);
      if (local.libraryId != remote.libraryId) {
        throw const AppError(AppErrorCode.wikiLibraryMismatch);
      }
      final leftGap = WikiHistory(local).hasHistoryGap,
          rightGap = WikiHistory(remote).hasHistoryGap;
      if (leftGap || rightGap) {
        if (!git.entries.containsKey(1)) {
          throw const AppError(AppErrorCode.wikiBaseUnavailable);
        }
        base = await load(1);
        if (base.libraryId != local.libraryId) {
          throw const AppError(AppErrorCode.wikiLibraryMismatch);
        }
        // Only the private working copy with missing history gets a new root.
        // Original Git blobs still contain all evidence, including partial logs.
        if (leftGap) {
          final checkpoint = await WikiStore.open(
            File(p.join(dir.path, 'ours-checkpoint.sqlite')),
            create: true,
            checkpoint: local,
          );
          local.close();
          local = checkpoint;
        }
        if (rightGap) {
          final checkpoint = await WikiStore.open(
            File(p.join(dir.path, 'theirs-checkpoint.sqlite')),
            create: true,
            checkpoint: remote,
          );
          remote.close();
          remote = checkpoint;
        }
      }
      final a = WikiHistory(local), b = WikiHistory(remote);
      late WikiMergePlan plan;
      try {
        plan = base == null
            ? prepareWikiMerge(a, b)
            : compareWikiSnapshots(
                base.relations,
                local.relations,
                remote.relations,
                a.head,
                b.head,
              );
      } on AppError catch (error) {
        if (error.code != AppErrorCode.wikiBaseUnavailable ||
            !git.entries.containsKey(1)) {
          rethrow;
        }
        base = await load(1);
        plan = prepareWikiMerge(a, b, gitBase: base);
      }
      final review = WikiReview(this, dir, git, original, a, b, plan);
      await review.validate();
      return review;
    } catch (_) {
      local?.close();
      remote?.close();
      base?.close();
      base = null;
      await dir.delete(recursive: true);
      rethrow;
    } finally {
      base?.close();
    }
  });

  Future<void> apply(WikiReview review, Map<String, WikiRelation?> choices) =>
      _locked(() async {
        if (!identical(review.workspace, this) || await _intent.exists()) {
          throw const AppError(AppErrorCode.mergeStale);
        }
        await review.validate();
        final runtime = File(
          p.join(review.directory.path, 'apply-${wikiId()}.sqlite'),
        );
        await review.local.store.snapshot(runtime);
        final result = await WikiStore.open(runtime, writable: true);
        try {
          review.plan.finish(WikiHistory(result), review.remote, choices);
          await _preparePublication(result, review.git, review.original, true);
        } finally {
          result.close();
          await runtime.delete();
        }
        await _resume();
        await review.cancel();
      });

  /// Persist the result and the exact expected refs/index/disk before publishing.
  Future<void> _preparePublication(
    WikiStore result,
    WikiGitState git,
    String? original,
    bool stage,
  ) async {
    final token = wikiId();
    final output = File(p.join(_home.path, '$token.sqlite'));
    await result.snapshot(output);
    final next = File(p.join(_home.path, '$token.json'));
    try {
      await next.writeAsString(
        jsonEncode({
          'token': token,
          'refs': git.refs,
          'git': git.fingerprint,
          'original': original,
          'digest': await _digest(output),
          'stage': stage,
        }),
        flush: true,
      );
      await next.rename(_intent.path);
    } catch (_) {
      if (await next.exists()) await next.delete();
      await output.delete();
      rethrow;
    }
  }

  Future<bool> publicationOnDisk() async {
    if (!await _intent.exists()) return false;
    final record = jsonDecode(await _intent.readAsString()) as Map;
    return await _digest(await _snapshot()) == record['digest'];
  }

  Future<bool> get pending => _intent.exists();
  Future<bool> get hasSnapshot async => (await _snapshot()).exists();

  Future<WikiGitState> _publicationState() async {
    if (await FileSystemEntity.type('$root/.git', followLinks: false) ==
        FileSystemEntityType.notFound) {
      return WikiGitState('', '', null, {});
    }
    return inspectWikiGit(root);
  }

  Future<String?> get snapshotDigest async => _digest(await _snapshot());

  /// Pins a build to its original worktree snapshot and repository state.
  Future<WikiGitState> bootstrapState({String? original}) async {
    final state = await buildRepositoryState();
    if (await snapshotDigest != original) {
      throw const AppError(AppErrorCode.mergeStale);
    }
    return state;
  }

  Future<WikiGitState> buildRepositoryState() async {
    final state = await _publicationState();
    if (state.mergeHead != null || state.conflicted || await pending) {
      throw const AppError(AppErrorCode.mergeStale);
    }
    return state;
  }

  Future<void> deleteSnapshot(String original) => _locked(() async {
    await bootstrapState(original: original);
    await (await _snapshot()).delete();
  });

  Future<void> decide(
    String original,
    WikiClaimGroup selected,
    WikiFinding status,
    Map<String, String> notes, {
    String? accepted,
  }) async {
    final git = await bootstrapState(original: original);
    final rows = {for (final r in await relations()) r.id: r};
    final group = WikiClaimGroup.from(rows.values)
        .where((g) => g.signature == selected.signature)
        .firstOrNull;
    if (group == null || !group.reviewable) {
      throw const AppError(AppErrorCode.mergeStale);
    }
    if (!status.manual ||
        group.rows.any(
          (r) =>
              (notes[r.id] ?? '').trim().isEmpty || notes[r.id]!.length > 2000,
        ) ||
        status == WikiFinding.accepted &&
            !group.rows.any((r) => r.id == accepted)) {
      throw const AppError(AppErrorCode.invalidInput);
    }
    for (final r in group.rows) {
      rows[r.id] = r.checked(
        (r.check ?? const WikiCheck()).assess(
          status,
          group.signature,
          notes[r.id]!.trim(),
          chosen: status == WikiFinding.accepted && r.id == accepted,
        ),
      );
    }
    await publishBootstrap(
      git,
      rows,
      () async {
        for (final r in group.rows) {
          final file = await documents.resolve(r.path);
          if (!await file.exists() ||
              await file.length() > 4 * 1024 * 1024 ||
              (r.check?.sourceDigest.isNotEmpty == true &&
                  await _digest(file) != r.check!.sourceDigest) ||
              locateWikiEvidence(r, await file.readAsString()).status !=
                  WikiLocation.located) {
            throw const AppError(AppErrorCode.fileChangedExternally);
          }
        }
      },
      original: original,
      reviewTogether: true,
    );
  }

  Future<void> publishBootstrap(
    WikiGitState expected,
    Map<String, WikiRelation> rows,
    Future<void> Function() validateSources, {
    String? original,
    void Function()? checkCancellation,
    bool reviewTogether = false,
  }) => _locked(() async {
    if ((await bootstrapState(original: original)).fingerprint !=
        expected.fingerprint) {
      throw const AppError(AppErrorCode.mergeStale);
    }
    final scratch = await _scratch();
    try {
      final runtime = File(p.join(scratch.path, 'build.sqlite'));
      if (original != null) await (await _snapshot()).copy(runtime.path);
      final store = await WikiStore.open(
        runtime,
        create: original == null,
        writable: true,
      );
      try {
        final history = WikiHistory(store);
        history.write(history.head, {
          if (original != null)
            for (final id in store.relations.keys) id: null,
          ...rows,
        }, reviewTogether: reviewTogether);
        // A first build has a single publication step and never changes the
        // index. An interrupted pre-publication build resumes from its batches.
        final target = await _snapshot();
        await target.parent.create(recursive: true);
        final staging = await target.parent.createTemp('.starmd-wiki-');
        try {
          final output = File(p.join(staging.path, 'snapshot'));
          await store.snapshot(output);
          await validateSources();
          if ((await bootstrapState(original: original)).fingerprint !=
              expected.fingerprint) {
            throw const AppError(AppErrorCode.mergeStale);
          }
          checkCancellation?.call();
          if (original == null) {
            await _installFirstSnapshot(output, target);
          } else {
            await documents.replace(output, target);
          }
        } finally {
          await staging.delete(recursive: true);
        }
      } finally {
        store.close();
      }
    } finally {
      await scratch.delete(recursive: true);
    }
  });

  // The target can appear after validation, for example during an external
  // checkout. MoveFileW fails if it already exists, even in that last window.
  static Future<void> _installFirstSnapshot(File source, File target) async {
    if (!Platform.isWindows) {
      throw const AppError(AppErrorCode.mergeUnsupported);
    }
    final move = DynamicLibrary.open('kernel32.dll')
        .lookupFunction<
          Int32 Function(Pointer<Utf16>, Pointer<Utf16>),
          int Function(Pointer<Utf16>, Pointer<Utf16>)
        >('MoveFileW');
    String nativePath(File file) {
      final path = p.windows.normalize(file.absolute.path);
      if (path.startsWith(r'\\?\')) return path;
      return path.startsWith(r'\\')
          ? r'\\?\UNC\' + path.substring(2)
          : r'\\?\' + path;
    }

    final installed = using(
      (arena) => move(
        nativePath(source).toNativeUtf16(allocator: arena),
        nativePath(target).toNativeUtf16(allocator: arena),
      ),
    );
    if (installed == 0) {
      throw AppError(
        await target.exists()
            ? AppErrorCode.mergeStale
            : AppErrorCode.storageFailed,
      );
    }
  }

  Future<void> recover() => _locked(_resume);

  Future<void> _resume() async {
    if (!await _intent.exists()) return;
    final intent = jsonDecode(await _intent.readAsString()) as Map;
    final token = intent['token'] as String;
    if (!RegExp(r'^[a-f0-9]{32}$').hasMatch(token)) {
      throw const AppError(AppErrorCode.mergeDraftIncompatible);
    }
    final output = File(p.join(_home.path, '$token.sqlite'));
    final digest = intent['digest'] as String;
    if (await _digest(output) != digest) {
      throw const AppError(AppErrorCode.mergeDraftIncompatible);
    }
    final snapshot = await _snapshot();
    final git = await _publicationState();
    final disk = await _digest(snapshot);
    if (git.refs != intent['refs'] ||
        (disk != intent['original'] && disk != digest)) {
      throw const AppError(AppErrorCode.mergeStale);
    }
    final blob = await _blobId(output);
    final stage = intent['stage'] == true;
    final staged =
        stage && disk == digest && !git.conflicted && git.entries[0] == blob;
    if (!staged && git.fingerprint != intent['git']) {
      throw const AppError(AppErrorCode.mergeStale);
    }
    if (disk != digest) {
      await snapshot.parent.create(recursive: true);
      final dir = await snapshot.parent.createTemp('.starmd-wiki-');
      try {
        final tmp = File(p.join(dir.path, 'snapshot'));
        final sink = tmp.openWrite();
        try {
          await sink.addStream(output.openRead());
          await sink.flush();
        } finally {
          await sink.close();
        }
        if ((await _publicationState()).fingerprint != git.fingerprint ||
            await _digest(await _snapshot()) != disk) {
          throw const AppError(AppErrorCode.mergeStale);
        }
        await documents.replace(tmp, snapshot);
      } finally {
        await dir.delete(recursive: true);
      }
    }
    if (stage && !staged) {
      try {
        await stageWiki(root, git.fingerprint, digest);
      } on AppError {
        rethrow;
      } catch (_) {
        throw const AppError(AppErrorCode.mergeIndexUpdateFailed);
      }
    }
    await _intent.delete();
    await output.delete();
  }
}
