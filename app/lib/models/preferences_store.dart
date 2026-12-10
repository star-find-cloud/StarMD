import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../core/errors/app_error.dart';
import '../files/document_store.dart';
import 'model_config.dart';

class Preferences {
  Preferences({
    this.language = 'system',
    this.cards = true,
    this.dark = false,
    bool this._autoSave = false,
    bool this._foldersFirst = false,
    this.chatGptHostId,
    List<ModelConfig> models = const [],
    this.defaultModel,
    Map<String, String> efforts = const {},
  }) : _efforts = Map.unmodifiable(efforts),
       models = List.unmodifiable(models) {
    if (!['system', 'en', 'zh'].contains(language) ||
        models.map((m) => m.id).toSet().length != models.length ||
        efforts.values.any((e) => !ModelConfig.validEffort(e)) ||
        (defaultModel != null && !models.any((m) => m.id == defaultModel))) {
      throw const AppError(AppErrorCode.preferencesIncompatible);
    }
  }
  final String language;
  final bool cards;
  final bool dark;
  // Hot reload retains preference objects constructed before this field existed.
  final bool? _foldersFirst;
  bool get foldersFirst => _foldersFirst ?? false;
  final bool? _autoSave;
  bool get autoSave => _autoSave ?? false;
  final String? chatGptHostId;
  final List<ModelConfig> models;
  final Map<String, String>? _efforts;
  Map<String, String> get efforts => _efforts ?? const {};
  final String? defaultModel;
  Map<String, Object?> toJson() => {
    'version': 1,
    'language': language,
    'cards': cards,
    'autoSave': autoSave,
    if (dark) 'dark': true,
    if (foldersFirst) 'foldersFirst': true,
    if (chatGptHostId != null) 'chatGptHostId': chatGptHostId,
    'models': models.map((m) => m.toJson()).toList(),
    'default': defaultModel,
    if (efforts.isNotEmpty) 'efforts': efforts,
  };
  factory Preferences.fromJson(Map<String, dynamic> data) {
    if (data['version'] != 1 ||
        (data.containsKey('autoSave') && data['autoSave'] is! bool)) {
      throw const AppError(AppErrorCode.preferencesIncompatible);
    }
    return Preferences(
      language: data['language'] as String,
      cards: data['cards'] as bool,
      autoSave: data['autoSave'] as bool? ?? false,
      dark: data['dark'] as bool? ?? false,
      foldersFirst: data['foldersFirst'] as bool? ?? false,
      chatGptHostId: data['chatGptHostId'] as String?,
      models: (data['models'] as List)
          .map((m) => ModelConfig.fromJson(m as Map<String, dynamic>))
          .toList(),
      defaultModel: data['default'] as String?,
      efforts: (data['efforts'] as Map?)?.cast<String, String>() ?? const {},
    );
  }
}

/// Application-owned, outside the worktree. Atomic replacement with a private
/// advisory lock and a byte baseline rejects competing application writers.
class PreferencesStore {
  PreferencesStore(this.file, {this.initializeEditor = false});
  final File file;

  /// Only the editor startup owns first-launch detection. It must load before
  /// the workspace manager creates its manifest lock in this private folder.
  final bool initializeEditor;
  final _queue = WorkspaceQueue();
  String? _baseline;
  bool _loaded = false;
  Future<void> _checkPath() async {
    var parent = file.parent.absolute;
    while (!await parent.exists()) {
      if (p.equals(parent.path, parent.parent.path) ||
          await FileSystemEntity.type(parent.path, followLinks: false) !=
              FileSystemEntityType.notFound) {
        throw const AppError(AppErrorCode.preferencesStorageFailed);
      }
      parent = parent.parent;
    }
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (!p.equals(
          p.normalize(await parent.resolveSymbolicLinks()),
          p.normalize(parent.path),
        ) ||
        (type != FileSystemEntityType.file &&
            type != FileSystemEntityType.notFound)) {
      throw const AppError(AppErrorCode.preferencesStorageFailed);
    }
  }

  Preferences _decode(String? raw) {
    if (raw == null) return Preferences();
    try {
      return Preferences.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      throw const AppError(AppErrorCode.preferencesIncompatible);
    }
  }

  Future<String?> _read() async =>
      await file.exists() ? file.readAsString() : null;
  Future<Preferences> load() => _queue.run(() async {
    _loaded = false;
    try {
      await _checkPath();
      final raw = await _read();
      // Old installations can have no settings but still own a workspace
      // lock, a draft journal or other private application data. Never infer
      // first launch from Markdown files in the user's working directory.
      final firstLaunch =
          initializeEditor &&
          raw == null &&
          (!await file.parent.exists() ||
              await file.parent.list(followLinks: false).isEmpty);
      final value = firstLaunch ? Preferences(autoSave: true) : _decode(raw);
      _baseline = raw;
      _loaded = true;
      if (firstLaunch) {
        // Commit the new-install default before the first workspace lock exists.
        // Never expose it in memory if the guarded write fails.
        await _write(value);
      }
      return value;
    } on FileSystemException {
      throw const AppError(AppErrorCode.preferencesStorageFailed);
    }
  });
  Future<void> save(Preferences value) => _queue.run(() => _write(value));

  Future<void> _write(Preferences value) async {
    Directory? temporary;
    RandomAccessFile? lock;
    try {
      await _checkPath();
      await file.parent.create(recursive: true);
      final lockFile = File('${file.path}.lock');
      if (await FileSystemEntity.type(lockFile.path, followLinks: false) ==
          FileSystemEntityType.link) {
        throw const AppError(AppErrorCode.preferencesStorageFailed);
      }
      lock = await lockFile.open(mode: FileMode.append);
      await lock.lock(FileLock.exclusive);
      final raw = await _read();
      _decode(raw); // Unknown records are never replaced, including after load.
      if (!_loaded || raw != _baseline) {
        throw const AppError(AppErrorCode.preferencesChanged);
      }
      temporary = await file.parent.createTemp('.preferences-');
      final output = File(p.join(temporary.path, 'settings'));
      final next = jsonEncode(value.toJson());
      await output.writeAsString(next, flush: true);
      await _checkPath();
      await output.rename(file.path);
      _baseline = next;
    } on FileSystemException {
      throw const AppError(AppErrorCode.preferencesStorageFailed);
    } finally {
      await lock?.close();
      if (temporary != null) {
        try {
          final output = File(p.join(temporary.path, 'settings'));
          if (await output.exists()) await output.delete();
          await temporary.delete();
        } on FileSystemException {
          /* The authoritative settings file is intact. */
        }
      }
    }
  }
}
