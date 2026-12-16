// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// packages/core/src/tool/{read-filesystem,plugin/read}.ts.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import '../session/session_runner.dart';

const _lineLimit = 2000;
const _byteLimit = 50 * 1024;
const _chunkSize = 256 * 1024;
const _tailLimit = 100;
const _excerptChars = 2000;
const _excerptBytes = 4 * (_excerptChars + 1);

const openCodeReadDescription =
    'Read a text file or list a directory. Text lines use 1-based line numbers. '
    'Use offset and limit for pagination; a page returns at most 2000 lines '
    'or 50 KiB of text. A negative file offset counts back from the end.';

const Map<String, Object?> openCodeReadInput = {
  'type': 'object',
  'properties': {
    'path': {'type': 'string', 'description': 'File or directory to read'},
    'offset': {
      'type': 'integer',
      'description': 'Starting line or directory entry (1-based)',
    },
    'limit': {
      'type': 'integer',
      'minimum': 0,
      'description':
          'Maximum number of lines or directory entries (up to 2000)',
    },
  },
  'required': ['path'],
  'additionalProperties': false,
};

const Map<String, Object?> openCodeReadOutput = {
  'oneOf': [
    {
      'type': 'object',
      'required': ['type', 'offset', 'content'],
      'properties': {
        'type': {'const': 'text'},
        'offset': {'type': 'integer', 'minimum': 1},
        'content': {'type': 'string'},
        'next': {'type': 'integer', 'minimum': 1},
      },
    },
    {
      'type': 'object',
      'required': ['type', 'entries'],
      'properties': {
        'type': {'const': 'directory'},
        'entries': {
          'type': 'array',
          'items': {'type': 'string'},
        },
        'next': {'type': 'integer', 'minimum': 1},
      },
    },
  ],
};

/// Reads an authorized native path. [resource] is the submitted display path.
/// [canAccess] rechecks the root target and each listed child, not just the
/// directory grant. This host leaf neither resolves workspace links nor reads
/// platform document URIs or editor selections.
Future<SessionLocalToolResult> readOpenCodeFile({
  required String absolutePath,
  required String resource,
  required FutureOr<bool> Function(String absolutePath) canAccess,
  int? offset,
  int? limit,
  void Function()? check,
}) async {
  if (limit != null && limit <= 0) {
    return _failure('Limit must be a positive integer');
  }
  check?.call();
  if (!await canAccess(absolutePath)) {
    return _failure(
      'Read is not authorized: $resource',
      type: 'permission.rejected',
    );
  }
  check?.call();
  final pageLimit = math.min(limit ?? _lineLimit, _lineLimit);
  try {
    final type = await FileSystemEntity.type(absolutePath, followLinks: false);
    check?.call();
    if (type == FileSystemEntityType.directory) {
      if (offset != null && offset < 0) {
        return _failure(
          'A negative offset only works for files, and $resource is a directory',
        );
      }
      return await _directory(
        Directory(absolutePath),
        resource,
        offset,
        pageLimit,
        canAccess,
        check,
      );
    }
    if (type == FileSystemEntityType.notFound) {
      return _failure('File not found: $resource');
    }
    if (type != FileSystemEntityType.file) {
      return _failure('Path is not a file or directory: $resource');
    }

    final file = await File(absolutePath).open();
    try {
      check?.call();
      final length = await file.length();
      final sniff = await _range(file, 0, math.min(length, _chunkSize), check);
      if (_looksLikeMedia(sniff)) {
        return _failure(
          'Media read is not available on this host backend: $resource',
        );
      }
      if (offset == null && limit == null && length <= _byteLimit) {
        if (sniff.contains(0)) {
          return _failure('Cannot read binary file: $resource');
        }
        final text = utf8.decode(sniff, allowMalformed: true);
        final lines = text.split('\n');
        final count = lines.length - (lines.last.isEmpty ? 1 : 0);
        if (count <= _lineLimit && utf8.encode(text).length <= _byteLimit) {
          return _textResult(resource, null, _TextPage(1, count, text), count);
        }
      }
      final chunks = _ReadChunks(file, length, sniff, check);
      final requested = offset == null || offset == 0 ? 1 : offset;
      if (requested < 0) {
        final lines = await chunks.countLines();
        final page = await chunks.page(
          math.max(1, lines + 1 + requested),
          pageLimit,
        );
        return _textResult(resource, offset, page, lines);
      }
      var page = await chunks.page(requested, pageLimit);
      final scanned = page.scanned;
      if (requested > scanned) {
        final last = math.min(limit ?? _tailLimit, _tailLimit);
        page = await chunks.page(
          math.max(1, scanned + 1 - last),
          last,
          tail: true,
        );
      }
      return _textResult(resource, offset, page, scanned);
    } finally {
      await file.close();
    }
  } on FileSystemException {
    return _failure('Unable to read $resource');
  } on _ReadBinary {
    return _failure('Cannot read binary file: $resource');
  }
}

Future<SessionLocalToolResult> _directory(
  Directory folder,
  String resource,
  int? requested,
  int limit,
  FutureOr<bool> Function(String absolutePath) canAccess,
  void Function()? check,
) async {
  final visible = <({String name, bool directory})>[];
  await for (final entry in folder.list(followLinks: false)) {
    check?.call();
    if (entry is! File && entry is! Directory) continue;
    final allowed = await canAccess(entry.path);
    check?.call();
    if (!allowed) continue;
    visible.add((name: p.basename(entry.path), directory: entry is Directory));
  }
  visible.sort((a, b) {
    if (a.directory != b.directory) return a.directory ? -1 : 1;
    final folded = a.name.toLowerCase().compareTo(b.name.toLowerCase());
    return folded != 0 ? folded : b.name.compareTo(a.name);
  });
  final start = requested == null || requested == 0 ? 1 : requested;
  final entries = visible
      .skip(start - 1)
      .take(limit)
      .map((entry) => entry.name + (entry.directory ? p.separator : ''))
      .toList();
  final next = start - 1 + entries.length < visible.length
      ? start + entries.length
      : null;
  return _readResult(
    {'type': 'directory', 'entries': entries, 'next': ?next},
    [
      entries.isEmpty
          ? 'Read directory $resource, 0 entries'
          : 'Read directory $resource, entries $start-${start + entries.length - 1}',
      ...entries,
      if (next != null) _continue(next),
    ].join('\n'),
    next != null,
  );
}

final class _ReadBinary implements Exception {
  const _ReadBinary();
}

typedef _Oversized = ({int line, int bytes, String excerpt});

final class _TextPage {
  const _TextPage(
    this.offset,
    this.count,
    this.content, {
    this.next,
    this.oversized,
    this.scanned = 0,
  });
  final int offset, count, scanned;
  final String content;
  final int? next;
  final _Oversized? oversized;
}

Future<Uint8List> _range(
  RandomAccessFile file,
  int start,
  int length,
  void Function()? check,
) async {
  check?.call();
  await file.setPosition(start);
  final bytes = await file.read(length);
  check?.call();
  return bytes;
}

/// Span positions are byte offsets in the original file. A page retains only
/// its own decoded lines; line skipping/negative offsets scan bounded chunks.
final class _ReadChunks {
  const _ReadChunks(this.file, this.length, this.first, this.check);
  final RandomAccessFile file;
  final int length;
  final Uint8List first;
  final void Function()? check;

  Future<Uint8List> _chunk(int byte) => byte == 0
      ? Future.value(first)
      : _range(file, byte, math.min(length - byte, _chunkSize), check);

  Future<int> countLines() async {
    var consumed = 0;
    var count = 0;
    int? last;
    while (consumed < length) {
      final chunk = await _chunk(consumed);
      if (chunk.isEmpty) break;
      for (final byte in chunk) {
        if (byte == 10) count++;
      }
      consumed += chunk.length;
      last = chunk.last;
    }
    return last == null || last == 10 ? count : count + 1;
  }

  Future<_TextPage> page(int start, int limit, {bool tail = false}) async {
    var byte = 0;
    var lineStart = 0;
    var line = 0;
    var offset = start;
    var used = 0;
    var consumed = 0;
    int? firstNul, next;
    _Oversized? oversized;
    final entries = <String>[];
    Uint8List chunk = first;
    var chunkStart = 0;

    Future<void> collect(int end, {required bool terminated}) async {
      if (!tail && (entries.length >= limit || used >= _byteLimit)) {
        next = line;
        return;
      }
      final bytes = end - lineStart;
      final huge = bytes > _byteLimit;
      if (huge && !tail && entries.isNotEmpty) {
        next = line;
        return;
      }
      final take = huge ? _excerptBytes : bytes;
      final data =
          lineStart >= chunkStart &&
              lineStart + take <= chunkStart + chunk.length
          ? Uint8List.sublistView(
              chunk,
              lineStart - chunkStart,
              lineStart - chunkStart + take,
            )
          : lineStart + take <= first.length
          ? Uint8List.sublistView(first, lineStart, lineStart + take)
          : await _range(file, lineStart, take, check);
      var text = utf8.decode(data, allowMalformed: true);
      // Dart's decoder strips the leading BOM of any buffer. Upstream
      // preserves in-content BOMs, except at an actual page decoding start.
      final stripsBom =
          lineStart == 0 || (!tail && line == start && first.length < length);
      if (!stripsBom && _bom(data)) text = '\uFEFF$text';

      if (huge) {
        oversized = (
          line: line,
          bytes: bytes,
          excerpt: _utf16Head(text, _excerptChars),
        );
        consumed = end + (terminated ? 1 : 0);
        if (tail) {
          entries.clear();
          used = 0;
          offset = line + 1;
        } else if (consumed < length) {
          next = line + 1;
        }
        return;
      }
      if (text.endsWith('\r')) text = text.substring(0, text.length - 1);
      final cost = utf8.encode(text).length + (entries.isEmpty ? 0 : 1);
      if (!tail && entries.isNotEmpty && used + cost > _byteLimit) {
        next = line;
        return;
      }
      entries.add(text);
      used += cost;
      consumed = end + (terminated ? 1 : 0);
      if (tail) {
        while (used > _byteLimit && entries.length > 1) {
          used -= utf8.encode(entries.removeAt(0)).length + 1;
          offset++;
        }
      }
    }

    while (byte < length) {
      chunkStart = byte;
      chunk = await _chunk(byte);
      if (chunk.isEmpty) break;
      for (var i = 0; i < chunk.length; i++) {
        final value = chunk[i];
        if (value == 0) firstNul ??= byte + i;
        if (value != 10) continue;
        line++;
        if (line >= start) await collect(byte + i, terminated: true);
        if (next != null) break;
        lineStart = byte + i + 1;
      }
      byte += chunk.length;
      // A byte already beyond the consumed page proves a continuation, even
      // if the next physical line has no LF for many chunks.
      if (!tail &&
          next == null &&
          consumed < byte &&
          (entries.length >= limit ||
              used >= _byteLimit ||
              (entries.isNotEmpty && byte - lineStart > _byteLimit))) {
        next = start + entries.length;
      }
      if (next != null) break;
    }
    if (next == null && lineStart < byte) {
      line++;
      if (line >= start) await collect(byte, terminated: false);
    }
    if (tail) consumed = byte;
    if (firstNul != null && firstNul < consumed) throw const _ReadBinary();
    final shown = entries.isEmpty ? oversized : null;
    return _TextPage(
      shown?.line ?? offset,
      entries.length,
      entries.join('\n'),
      next: next,
      oversized: shown,
      scanned: line,
    );
  }
}

bool _bom(Uint8List bytes) =>
    bytes.length >= 3 &&
    bytes[0] == 0xef &&
    bytes[1] == 0xbb &&
    bytes[2] == 0xbf;

String _utf16Head(String text, int units) {
  if (text.length <= units) return text;
  final before = text.codeUnitAt(units - 1);
  final after = text.codeUnitAt(units);
  final splitPair =
      before >= 0xd800 &&
      before <= 0xdbff &&
      after >= 0xdc00 &&
      after <= 0xdfff;
  return text.substring(0, splitPair ? units - 1 : units);
}

bool _looksLikeMedia(Uint8List bytes) {
  bool has(List<int> prefix, [int offset = 0]) =>
      bytes.length >= offset + prefix.length &&
      Iterable<int>.generate(prefix.length)
          .every((i) => bytes[offset + i] == prefix[i]);
  return has([137, 80, 78, 71, 13, 10, 26, 10]) ||
      has([255, 216, 255]) ||
      has('GIF87a'.codeUnits) ||
      has('GIF89a'.codeUnits) ||
      has('%PDF-'.codeUnits) ||
      (has('RIFF'.codeUnits) &&
          (has('WEBP'.codeUnits, 8) || has('WAVE'.codeUnits, 8))) ||
      has('ID3'.codeUnits) ||
      has('fLaC'.codeUnits) ||
      has('OggS'.codeUnits) ||
      has('ftyp'.codeUnits, 4);
}

String _sizeText(int bytes) => bytes >= 1024 * 1024
    ? '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB'
    : '${(bytes / 1024).ceil()} KB';

String _continue(int next) =>
    '[Output truncated. Continue reading with offset: $next]';

SessionLocalToolResult _textResult(
  String resource,
  int? requested,
  _TextPage page,
  int lines,
) {
  final pastEnd = requested != null && page.offset < requested;
  final suffix = pastEnd
      ? ' (offset $requested is past the end; the file has $lines ${lines == 1 ? 'line' : 'lines'})'
      : '';
  final oversized = page.oversized;
  final content = page.count == 0
      ? const <String>[]
      : page.content.split('\n').take(page.count).toList();
  final text = [
    if (oversized != null) ...[
      'Read file $resource, line ${oversized.line}$suffix',
      '${oversized.line}: [line ${oversized.line} is ${_sizeText(oversized.bytes)}; '
          'only its first 2,000 characters are shown below]',
      oversized.excerpt,
    ] else ...[
      (content.isEmpty
              ? 'Read file $resource, 0 lines'
              : 'Read file $resource, lines ${page.offset}-${page.offset + content.length - 1}') +
          suffix,
      for (final (index, line) in content.indexed)
        '${page.offset + index}: $line',
    ],
    if (page.next case final next?) _continue(next),
  ].join('\n');
  return _readResult(
    {
      'type': 'text',
      'offset': page.offset,
      'content': page.content,
      'next': ?page.next,
    },
    text,
    page.next != null || oversized != null,
  );
}

SessionLocalToolResult _readResult(
  Map<String, Object?> output,
  String text,
  bool truncated,
) => SessionLocalToolResult(
  output: (value: output),
  content: [
    {'type': 'text', 'text': text},
  ],
  metadata: {'truncated': truncated},
);

SessionLocalToolResult _failure(
  String message, {
  String type = 'tool.execution',
}) => SessionLocalToolResult(error: {'type': type, 'message': message});
