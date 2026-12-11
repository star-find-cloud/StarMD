import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show FlutterError;
import 'package:flutter/services.dart'
    show MissingPluginException, PlatformException;

import '../errors/app_error.dart';

/// Boundary that handled a diagnostic failure. IDs are part of the log format.
enum DiagnosticStage {
  startup('startup'),
  action('action'),
  flutter('flutter'),
  platform('platform'),
  background('background'),
  save('save'),
  export('export');

  const DiagnosticStage(this.id);
  final String id;
}

/// Persists sanitized failure events in a subdirectory of private app storage.
/// One active file and one rotated file contain at most 256 KiB by default.
class DiagnosticLog {
  DiagnosticLog(Directory privateDirectory, {int maxFileBytes = 128 * 1024})
    : _maxFileBytes = RangeError.checkValueInInterval(
        maxFileBytes,
        1024,
        128 * 1024,
        'maxFileBytes',
      ),
      _directory = Directory.fromUri(
        privateDirectory.uri.resolve('diagnostics/'),
      );

  static const _maxPending = 128;
  static const _maxFrames = 5;
  static const _platforms = {'android', 'windows', 'linux', 'macos', 'ios'};
  static const _sourceFiles = {
    'main.dart',
    'ai/ai_request_service.dart',
    'ai/chat_session.dart',
    'ai/model_http_transport.dart',
    'core/diagnostics/diagnostic_log.dart',
    'editor/auto_save.dart',
    'editor/live_document_controller.dart',
    'editor/live_document_editor.dart',
    'files/document_drafts.dart',
    'files/document_store.dart',
    'files/linked_documents.dart',
    'files/platform_files.dart',
    'files/workspace_browser.dart',
    'files/workspace_manager.dart',
    'files/workspace_trash.dart',
    'git/remote_repository_service.dart',
    'git/repository_service.dart',
    'merge/merge_drafts.dart',
    'merge/merge_repository.dart',
    'merge/merge_session.dart',
    'models/preferences_store.dart',
    'oauth/chatgpt_login.dart',
    'oauth/chatgpt_session.dart',
    'ui/chat_page.dart',
    'ui/chatgpt_sign_in_dialog.dart',
    'ui/directory_actions.dart',
    'ui/document_saving.dart',
    'ui/file_actions.dart',
    'ui/home_views.dart',
    'ui/merge_page.dart',
    'ui/models_page.dart',
    'ui/remote_views.dart',
    'ui/wiki_page.dart',
    'ui/workspace_loading.dart',
    'wiki/wiki_store.dart',
  };
  static const _fallbackCodes = {
    'fileSystemException',
    'formatException',
    'timeoutException',
    'missingPluginException',
    'platformException',
    'flutterError',
    'typeError',
    'rangeError',
    'assertionError',
    'argumentError',
    'stateError',
    'unsupportedError',
    'unexpectedError',
  };
  static const _nativeCodes = {
    'access',
    'busy',
    'file_manager_unavailable',
    'invalid_directory',
    'invalid_input',
    'invalid_link',
    'picker_failed',
    'storage',
    'too_large',
    'unavailable',
  };
  static final _codes = {
    ..._fallbackCodes,
    for (final code in AppErrorCode.values) code.name,
  };
  static final _platform = _platforms.contains(Platform.operatingSystem)
      ? Platform.operatingSystem
      : 'other';
  static final _instanceId = '$pid-${DateTime.now().microsecondsSinceEpoch}';
  static int _nextOperation = 0;
  static final _stackFrame = RegExp(
    r'^#\d+[ \t]+[^\r\n]+ \(package:starmd/([a-z_./]+):(\d{1,5})(?::\d{1,5})?\)$',
    multiLine: true,
  );
  static final _exportFrame = RegExp(r'^([a-z_./]+):([1-9]\d{0,4})$');
  static final _rowPattern = RegExp(
    r'^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}(?:\d{3})?Z '
    r'ERROR \[Diagnostics\] operation_failed operationId=\d{1,10}-\d{1,20}-\d{1,20} '
    r'platform=([a-z]+) stage=([a-z]+) errorCode=([A-Za-z]+)'
    r'(?: nativeCode=([a-z_]+))?'
    r'(?: frames=([a-z_./0-9:,]+))?$',
  );

  final int _maxFileBytes;
  final Directory _directory;
  Future<void> _tail = Future<void>.value();
  int _pending = 0;

  /// Schedules a private append. Diagnostic failures do not fail the caller.
  void record(DiagnosticStage stage, Object error, [StackTrace? stack]) {
    if (_pending >= _maxPending) return;
    final row = _formatEvent(stage, error, stack);
    _pending++;
    unawaited(
      _enqueue(() async {
        try {
          await _withStore(() => _append(row));
        } on FileSystemException {
          // The diagnostic backend can be unavailable during a storage failure.
        } finally {
          _pending--;
        }
      }),
    );
  }

  /// Returns validated historical and current rows in oldest-first file order.
  /// Appends scheduled before this call are included once they finish.
  Future<String> snapshot() => _enqueue(
    () => _withStore(() async {
      final previous = await _readRows('previous.log');
      final current = await _readRows('current.log');
      return previous + current;
    }),
  );

  Future<T> _enqueue<T>(Future<T> Function() task) {
    final result = _tail.then((_) => task());
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<T> _withStore<T>(Future<T> Function() action) async {
    final type = await FileSystemEntity.type(
      _directory.path,
      followLinks: false,
    );
    if (type == FileSystemEntityType.notFound) {
      await _directory.create(recursive: true);
    } else if (type != FileSystemEntityType.directory) {
      throw const FileSystemException('Unexpected diagnostic directory type');
    }
    final file = (await _plainFile('writer.lock')).file;
    final lock = await file.open(mode: FileMode.append);
    try {
      await lock.lock(FileLock.blockingExclusive);
      return await action();
    } finally {
      await lock.close();
    }
  }

  Future<({File file, bool exists})> _plainFile(String name) async {
    final file = File.fromUri(_directory.uri.resolve(name));
    final type = await FileSystemEntity.type(file.path, followLinks: false);
    if (type != FileSystemEntityType.file &&
        type != FileSystemEntityType.notFound) {
      throw const FileSystemException('Unexpected diagnostic file type');
    }
    return (file: file, exists: type == FileSystemEntityType.file);
  }

  Future<void> _append(String row) async {
    final current = await _plainFile('current.log');
    final length = current.exists ? await current.file.length() : 0;
    if (length > _maxFileBytes) {
      await current.file.delete();
    } else if (length + 1 + row.length > _maxFileBytes) {
      final previous = await _plainFile('previous.log');
      if (previous.exists) await previous.file.delete();
      await current.file.rename(previous.file.path);
    }
    // A leading delimiter keeps the next complete record usable after a
    // process exits halfway through its previous append.
    await current.file.writeAsString(
      '\n$row',
      mode: FileMode.append,
      flush: true,
    );
  }

  Future<String> _readRows(String name) async {
    final entry = await _plainFile(name);
    if (!entry.exists || await entry.file.length() > _maxFileBytes) return '';
    final file = await entry.file.open();
    try {
      final bytes = await file.read(_maxFileBytes + 1);
      if (bytes.length > _maxFileBytes) return '';
      final lines = utf8.decode(bytes, allowMalformed: true).split('\n');
      final result = StringBuffer();
      // An interrupted write can leave the final record incomplete.
      for (final row in lines.take(lines.length - 1)) {
        if (_isValidRow(row)) result.writeln(row);
      }
      return result.toString();
    } finally {
      await file.close();
    }
  }

  static String _formatEvent(
    DiagnosticStage stage,
    Object error,
    StackTrace? stack,
  ) {
    final timestamp = DateTime.now().toUtc().toIso8601String();
    final op = '$_instanceId-${++_nextOperation}';
    final code = switch (error) {
      AppError() => error.code.name,
      FileSystemException() => 'fileSystemException',
      FormatException() => 'formatException',
      TimeoutException() => 'timeoutException',
      MissingPluginException() => 'missingPluginException',
      PlatformException() => 'platformException',
      FlutterError() => 'flutterError',
      TypeError() => 'typeError',
      RangeError() => 'rangeError',
      AssertionError() => 'assertionError',
      ArgumentError() => 'argumentError',
      StateError() => 'stateError',
      UnsupportedError() => 'unsupportedError',
      _ => 'unexpectedError',
    };
    final nativeCode = switch (error) {
      PlatformException(:final code) when _nativeCodes.contains(code) =>
        ' nativeCode=$code',
      _ => '',
    };
    final frames = _safeFrames(stack);
    final source = frames.isEmpty ? '' : ' frames=${frames.join(',')}';
    return '$timestamp ERROR [Diagnostics] operation_failed operationId=$op '
        'platform=$_platform stage=${stage.id} errorCode=$code$nativeCode$source\n';
  }

  static List<String> _safeFrames(StackTrace? stack) {
    if (stack == null) return const [];
    String raw;
    try {
      raw = stack.toString();
    } on Object {
      return const [];
    }
    const scanLimit = 8192;
    final lines = raw.length <= scanLimit ? raw : raw.substring(0, scanLimit);
    final frames = <String>[];
    for (final match in _stackFrame.allMatches(lines)) {
      final path = match.group(1)!;
      final line = int.parse(match.group(2)!);
      if (!_sourceFiles.contains(path) || line == 0) continue;
      frames.add('$path:$line');
      if (frames.length == _maxFrames) break;
    }
    return frames;
  }

  static bool _isValidRow(String row) {
    final match = _rowPattern.firstMatch(row);
    if (match == null || match.end != row.length) return false;
    final platform = match.group(1);
    if (platform != 'other' && !_platforms.contains(platform)) return false;
    if (!DiagnosticStage.values.any((stage) => stage.id == match.group(2)) ||
        !_codes.contains(match.group(3))) {
      return false;
    }
    final nativeCode = match.group(4);
    if (nativeCode != null &&
        (match.group(3) != 'platformException' ||
            !_nativeCodes.contains(nativeCode))) {
      return false;
    }
    final frames = match.group(5)?.split(',');
    if (frames == null) return true;
    return frames.length <= _maxFrames &&
        frames.every((frame) {
          final source = _exportFrame.firstMatch(frame);
          return source != null && _sourceFiles.contains(source.group(1));
        });
  }
}
