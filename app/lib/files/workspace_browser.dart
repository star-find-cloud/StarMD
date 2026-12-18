import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import 'document_store.dart';

/// Workspace-owned path index shared by on-demand browsing and background
/// discovery. No path or preview is retained across browser disposal.
class WorkspaceBrowser extends ChangeNotifier {
  WorkspaceBrowser(this.store, {this.excludeDirectory});

  final DocumentStore store;
  final bool Function(String absolutePath)? excludeDirectory;
  final _ioZone = Zone.current;
  final _pages = <String, DirectoryPage>{};
  final _directories = <String>{};
  final _files = <String>{};
  final _resources = <String>{};
  final _emptyDirectories = <String>{};
  final _errors = <String>{};
  final _visible = <String, Set<String>>{};
  final _visibleLists = <String, List<String>>{};
  final _pending = <String>{''};
  final _loads = <String, Completer<void>>{};
  final _previewRevisions = <String, int>{};
  int _nextPreviewRevision = 0;
  final _previewLoads = <String, Future<String?>>{};
  final _previews = <String, String?>{};
  final _previewErrors = <String>{};
  Future<void>? _discovery;
  bool _started = false;
  bool _disposed = false;
  Timer? _notification;
  int _indexRevision = 0;
  int _pathRevision = 0;
  int _unreadableRevision = 0;

  int get indexRevision => _indexRevision;

  /// Changes only when file or directory membership changes. Consumers can
  /// retain sorted path snapshots across preview updates and ordinary saves.
  int get pathRevision => _pathRevision;
  int get authorizationRevision => _pathRevision + _unreadableRevision;
  bool get discovering => _discovery != null;
  bool get discovered =>
      _started && !discovering && _pending.isEmpty && _loads.isEmpty;
  bool get indexIncomplete => _errors.isNotEmpty;
  Iterable<String> get unreadableDirectories => UnmodifiableSetView(_errors);
  bool get incomplete => indexIncomplete || _previewErrors.isNotEmpty;
  bool get complete => discovered && !indexIncomplete;

  Iterable<String> get files => UnmodifiableSetView(_files);
  Iterable<String> get resourceFiles => UnmodifiableSetView(_resources);
  Iterable<String> get browsableFiles sync* {
    yield* _files;
    yield* _resources;
  }

  Iterable<String> get directories => UnmodifiableSetView(_directories);
  Iterable<String> get emptyDirectories =>
      UnmodifiableSetView(_emptyDirectories);
  DirectoryPage? page(String relative) => _pages[relative];
  int previewRevision(String relative) => _previewRevisions[relative] ?? 0;
  bool unreadable(String relative) => _errors.contains(relative);

  bool hasBrowsableFiles(String relative) =>
      (_pages[relative]?.files.isNotEmpty ?? false) ||
      (_pages[relative]?.resourceFiles.isNotEmpty ?? false) ||
      (_visible[relative]?.isNotEmpty ?? false);
  List<String> visibleDirectories(String relative) =>
      _visibleLists[relative] ??= List.unmodifiable(
        (_visible[relative]?.toList() ?? <String>[])..sort(),
      );

  static String _parent(String path) {
    final slash = path.lastIndexOf('/');
    return slash == -1 ? '' : path.substring(0, slash);
  }

  void _notify() {
    if (_disposed || _notification != null) return;
    _notification = Timer(const Duration(milliseconds: 16), () {
      _notification = null;
      if (!_disposed) notifyListeners();
    });
  }

  /// Bubble evidence only while an ancestor changes between visible and hidden.
  void _updateEvidence(String path, bool previouslyVisible) {
    while (path.isNotEmpty) {
      final visible = hasBrowsableFiles(path);
      if (visible == previouslyVisible) break;
      final parent = _parent(path);
      previouslyVisible = hasBrowsableFiles(parent);
      final children = _visible.putIfAbsent(parent, () => <String>{});
      if (visible) {
        children.add(path);
      } else {
        children.remove(path);
      }
      _visibleLists.remove(parent);
      path = parent;
    }
  }

  /// Explicit requests share an ongoing background enumeration. Descendant
  /// errors remain queryable until an explicit refresh. Root failure propagates.
  /// [refresh] rechecks this indexed directory, not its subtree.
  Future<void> load(String relative, {bool refresh = false}) {
    if (_disposed) return Future.value();
    final running = _loads[relative];
    if (running != null) return running.future;
    if (refresh && (relative.isEmpty || _directories.contains(relative))) {
      return _refresh(relative);
    }
    if (_errors.contains(relative) && relative.isEmpty) {
      return Future.error(const AppError(AppErrorCode.storageFailed));
    }
    if (_pages.containsKey(relative) ||
        _errors.contains(relative) ||
        (relative.isNotEmpty && !_directories.contains(relative))) {
      return Future.value();
    }
    return _read(relative);
  }

  void _cancelRead(String relative) => _loads.remove(relative)?.complete();

  Future<void> _read(String relative) {
    _pending.remove(relative);
    _cancelRead(relative);
    final read = _loads[relative] = Completer<void>();
    unawaited(_enumerate(relative, read));
    return read.future;
  }

  Future<void> _enumerate(String relative, Completer<void> read) async {
    try {
      final next = await store.listDirectory(
        relative,
        excludeDirectory: excludeDirectory,
      );
      if (read.isCompleted) return;
      _replace(relative, next);
      if (_errors.remove(relative)) _unreadableRevision++;
      read.complete();
    } catch (error, trace) {
      if (read.isCompleted) return;
      _replace(relative, null);
      if (_errors.add(relative)) _unreadableRevision++;
      if (relative.isEmpty || error is! AppError) {
        read.completeError(error, trace);
      } else {
        read.complete();
      }
    } finally {
      if (identical(_loads[relative], read)) {
        _loads.remove(relative);
        _indexRevision++;
        _notify();
      }
    }
  }

  void _replace(String relative, DirectoryPage? next) {
    final old = _pages[relative];
    final sameFiles = listEquals(
      old?.files ?? const [],
      next?.files ?? const [],
    );
    final sameDirectories = listEquals(
      old?.directories ?? const [],
      next?.directories ?? const [],
    );
    final sameResources = listEquals(
      old?.resourceFiles ?? const [],
      next?.resourceFiles ?? const [],
    );
    if (!sameFiles || !sameDirectories) _pathRevision++;
    if (old != null &&
        next != null &&
        sameFiles &&
        sameDirectories &&
        sameResources &&
        old.isEmpty == next.isEmpty) {
      return;
    }
    final wasVisible = hasBrowsableFiles(relative);
    final newFiles = next?.files ?? const <String>[];
    final newDirectories = next?.directories ?? const <String>[];
    final newResources = next?.resourceFiles ?? const <String>[];
    if (old != null) {
      final keepFiles = newFiles.toSet();
      final keepDirectories = newDirectories.toSet();
      final keepResources = newResources.toSet();
      _resources.removeAll(
        old.resourceFiles.where((f) => !keepResources.contains(f)),
      );
      for (final file in old.files) {
        if (!keepFiles.contains(file)) _forgetFile(file);
      }
      for (final child in old.directories) {
        if (!keepDirectories.contains(child)) {
          _forgetDirectory(child);
          _visible[relative]?.remove(child);
          _visibleLists.remove(relative);
        }
      }
    }
    if (next == null) {
      _pages.remove(relative);
    } else {
      _pages[relative] = next;
    }
    if (relative.isNotEmpty && (next?.isEmpty ?? false)) {
      _emptyDirectories.add('$relative/');
    } else {
      _emptyDirectories.remove('$relative/');
    }
    _files.addAll(newFiles);
    _resources.addAll(newResources);
    for (final child in newDirectories) {
      if (_directories.add(child)) _pending.add(child);
    }
    _updateEvidence(relative, wasVisible);
  }

  void _forgetFile(String file) {
    _files.remove(file);
    _previewLoads.remove(file);
    _previews.remove(file);
    _previewErrors.remove(file);
    _previewRevisions.remove(file);
  }

  void _forgetDirectory(String path) {
    final old = _pages.remove(path);
    if (old != null) {
      _resources.removeAll(old.resourceFiles);
      for (final file in old.files) {
        _forgetFile(file);
      }
      for (final child in old.directories) {
        _forgetDirectory(child);
      }
    }
    _cancelRead(path);
    _pending.remove(path);
    _directories.remove(path);
    _emptyDirectories.remove('$path/');
    if (_errors.remove(path)) _unreadableRevision++;
    _visible.remove(path);
    _visibleLists.remove(path);
  }

  /// Recheck indexed directories before a user-requested reference refresh.
  /// Newly discovered children are scanned by the normal lazy index.
  Future<void> refreshIndex({required bool Function() current}) async {
    final indexed = _directories.toList()..sort();
    for (final path in ['', ...indexed]) {
      if (_disposed || !current()) return;
      // Refreshing a parent can remove a subtree from this older snapshot.
      if (path.isNotEmpty && !_directories.contains(path)) continue;
      try {
        await _refresh(path);
      } on AppError {
        // Existing unreadable-directory state is included in lookup results.
      }
    }
  }

  /// Drain newly found directories, sharing loads with interactive expansion.
  Future<void> discover() {
    if (_disposed) return Future.value();
    _started = true;
    return _discovery ??= _drain().whenComplete(() {
      _discovery = null;
      _notify();
    });
  }

  Future<void> _drain() async {
    while (!_disposed) {
      if (_pending.isNotEmpty) {
        await load(_pending.first);
      } else if (_loads.isNotEmpty) {
        await _loads.values.first.future;
      } else {
        break;
      }
    }
  }

  /// Forget a committed removal immediately, including stale reads already in
  /// flight. An affected parent's physical emptiness is rechecked on disk.
  void remove(String relative) {
    if (_disposed || relative.isEmpty) return;
    final parent = _parent(relative);
    final old = _pages[parent];
    _cancelRead(parent);
    if (old != null) {
      _replace(
        parent,
        DirectoryPage(
          old.directories.where((it) => it != relative).toList(),
          old.files.where((it) => it != relative).toList(),
          false,
          resourceFiles: old.resourceFiles
              .where((it) => it != relative)
              .toList(),
        ),
      );
    }
    _indexRevision++;
    _notify();
    if (old != null || parent.isEmpty || _directories.contains(parent)) {
      unawaited(
        _refresh(parent).onError<AppError>((_, _) {
          // The affected directory now has an explicit unreadable state.
        }),
      );
    }
  }

  /// Recheck the affected siblings and start discovery only for new children.
  /// A save also invalidates any cached preview of the affected file.
  Future<void> refreshParent(String relative) => refreshPaths([relative]);

  Future<void> refreshPaths(Iterable<String> paths) async {
    if (_disposed) return;
    final parents = <String>{};
    for (final relative in paths) {
      if (!DocumentStore.validRelativePath(relative)) continue;
      _previews.remove(relative);
      _previewLoads.remove(relative);
      _previewErrors.remove(relative);
      if (_files.contains(relative)) {
        _previewRevisions[relative] = ++_nextPreviewRevision;
      }
      var parent = _parent(relative);
      parents.add(parent);
      while (parent.isNotEmpty && !_directories.contains(parent)) {
        parent = _parent(parent);
        parents.add(parent);
      }
    }
    // Ancestors must publish new children before those children can be read.
    for (final parent in parents.toList()..sort()) {
      if (_disposed) return;
      if (parent.isEmpty || _directories.contains(parent)) await _read(parent);
    }
    if (_started && !_disposed && _pending.isNotEmpty) unawaited(discover());
  }

  Future<void> _refresh(String relative) async {
    await _read(relative);
    if (_started && !_disposed && _pending.isNotEmpty) unawaited(discover());
  }

  /// Only mounted document cards request previews. Cache bounded to the most
  /// recent cards, sharing concurrent reads and rejecting stale completions.
  ///
  /// The workspace owns the file handle from open through close, even when a
  /// card requests a preview from a different frame callback zone.
  Future<String?> preview(String path) {
    if (_disposed ||
        !_files.contains(path) ||
        (excludeDirectory?.call(p.join(store.root.absolute.path, path)) ??
            false)) {
      return Future.value();
    }
    if (_previews.containsKey(path)) {
      final cached = _previews.remove(path);
      _previews[path] = cached;
      return Future.value(cached);
    }
    final existing = _previewLoads[path];
    if (existing != null) return existing;
    late final Future<String?> future;
    future = _ioZone
        .run(() => Future.sync(() => store.preview(path)))
        .then<String?>(
          (text) => text,
          onError: (Object error, StackTrace trace) {
            if (error is AppError || error is FileSystemException) return null;
            Error.throwWithStackTrace(error, trace);
          },
        )
        .then((value) {
          if (_disposed || !identical(_previewLoads[path], future)) return null;
          _previews[path] = value;
          if (value == null) {
            if (_previewErrors.add(path)) _notify();
          } else if (_previewErrors.remove(path)) {
            _notify();
          }
          if (_previews.length > 256) _previews.remove(_previews.keys.first);
          return value;
        })
        .whenComplete(() {
          if (identical(_previewLoads[path], future)) {
            _previewLoads.remove(path);
          }
        });
    _previewLoads[path] = future;
    return future;
  }

  /// Finish the preview already reading this file before handing it to an
  /// editor. In Windows a live preview handle can prevent atomic replacement.
  /// The caller keeps new card requests suspended until the editor is shown.
  Future<void> finishPreview(String path) async {
    final pending =
        _previewLoads[path] ??
        (Platform.isWindows
            ? _previewLoads.entries
                  .where((entry) => p.equals(entry.key, path))
                  .firstOrNull
                  ?.value
            : null);
    if (pending != null) await pending;
  }

  @override
  void dispose() {
    _disposed = true;
    _notification?.cancel();
    _pending.clear();
    for (final read in _loads.values) {
      read.complete();
    }
    _loads.clear();
    _previewLoads.clear();
    super.dispose();
  }
}
