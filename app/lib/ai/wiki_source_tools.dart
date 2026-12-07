import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import '../core/errors/app_error.dart';
import '../wiki/wiki_evidence.dart';
import '../wiki/wiki_store.dart';
import '../wiki/wiki_workspace.dart';
import 'context_budget.dart';
import 'model_tool_protocol.dart';

typedef _Source = ({
  String path,
  String text,
  WikiParagraph anchor,
  String terms,
});

/// Per-request index. Only saved whole documents in the frozen chat grant enter it.
class WikiSourceTools {
  WikiSourceTools(this.workspace, this.paths, this.excluded);
  final WikiWorkspace workspace;
  final Set<String> paths;
  final Set<String> excluded;
  final _digests = <String, Digest>{};

  Future<void> validate() async {
    for (final e in _digests.entries) {
      try {
        final file = await workspace.documents.resolve(e.key);
        if (await file.length() > 4 * 1024 * 1024 ||
            await sha256.bind(file.openRead()).first != e.value) {
          throw const AppError(AppErrorCode.aiContextChanged);
        }
      } on FileSystemException {
        throw const AppError(AppErrorCode.aiContextChanged);
      }
    }
  }

  final _sources = <String, _Source>{};
  final _gaps = <String>{};
  bool _ready = false;
  bool get used => _ready;
  static const definitions = [
    ModelTool(
      'wiki_find_sources',
      'Find verified anchors in authorized saved sources. Query matches rank first; other passages follow in source order to check exceptions. Page through all candidates.',
      {
        'query': {'type': 'string'},
        'offset': {'type': 'integer', 'minimum': 0},
      },
      optional: {'offset'},
    ),
    ModelTool(
      'wiki_read_source',
      'Read exact current source by ref. Continue at next_offset_utf16 until -1.',
      {
        'ref': {'type': 'string'},
        'offset': {'type': 'integer', 'minimum': 0},
      },
      optional: {'offset'},
    ),
  ];

  Future<void> _index() async {
    if (_ready) return;
    var size = 0;
    final hints = <(String, String, String), List<WikiRelation>>{};
    try {
      for (final row in await workspace.sourceHints()) {
        if (paths.contains(row.path)) {
          (hints[(row.path, row.headingPath, row.digest)] ??= []).add(row);
        }
      }
    } on AppError catch (e) {
      _gaps.add('wiki_unavailable_or_conflicted');
      if (e.code == AppErrorCode.mergeStale ||
          e.code == AppErrorCode.mergeUnsupported) {
        _ready = true;
        return;
      }
    }
    var inspected = 0;
    for (final path in paths.toList()..sort()) {
      if (++inspected > 256) {
        _gaps.add('index_budget');
        break;
      }
      if (size >= 4 * 1024 * 1024 || _sources.length >= 8192) {
        _gaps.add('index_budget');
        break;
      }
      if (excluded.contains(path)) {
        _gaps.add('selection_or_draft_excluded');
        continue;
      }
      late String source;
      try {
        final file = await workspace.documents.resolve(path);
        final length = await file.length();
        if (length > 4 * 1024 * 1024 - size) {
          _gaps.add('index_budget');
          continue;
        }
        final bytes = await file.readAsBytes();
        size += bytes.length;
        source = utf8.decode(bytes);
        _digests[path] = sha256.convert(bytes);
      } on FileSystemException {
        _gaps.add('unavailable_source');
        continue;
      } on FormatException {
        _gaps.add('unavailable_source');
        continue;
      } on AppError {
        _gaps.add('unavailable_source');
        continue;
      }
      if (RegExp(r'^(<{7,}|>{7,})( |$)', multiLine: true).hasMatch(source)) {
        _gaps.add('conflicted_source');
        continue;
      }
      final seen = <String>{};
      for (final anchor in wikiParagraphs(source)) {
        if (_sources.length >= 8192) {
          _gaps.add('index_budget');
          break;
        }
        final ref = sha256
            .convert(
              utf8.encode(jsonEncode([path, anchor.heading, anchor.digest])),
            )
            .toString();
        if (!seen.add(ref)) {
          _sources.remove(ref);
          _gaps.add('ambiguous_anchor');
          continue;
        }
        final rows = hints.remove((path, anchor.heading, anchor.digest)) ?? [];
        _sources[ref] = (
          path: path,
          text: source.substring(anchor.start, anchor.end),
          anchor: anchor,
          terms: rows
              .map((row) => '${row.concept} ${row.facet} ${row.claim}')
              .join(' ')
              .toLowerCase(),
        );
      }
    }
    if (hints.isNotEmpty) _gaps.add('stale_or_unverified_hints');
    _ready = true;
  }

  Future<String> execute(String name, Map<String, dynamic> args) async {
    final offset = args['offset'] as int? ?? 0;
    if (offset < 0) throw const FormatException();
    if (name == 'wiki_read_source') {
      final source = _sources[args['ref']];
      if (source == null) return '{"status":"unknown_or_expired_ref"}';
      return jsonEncode({
        'status': 'ok',
        'path': source.path,
        'start_utf16': source.anchor.start,
        ...contextPage(source.text, offset),
      });
    }
    final query = (args['query'] as String).trim().toLowerCase();
    if (query.length > 256) throw const FormatException();
    await _index();
    final matches = <String>[], qualifiers = <String>[], others = <String>[];
    final qualifier = RegExp(
      r'例外|除外|不适用|促销|舍入|取整|公式|算法|except|override|exempt|rounding|promotion',
      caseSensitive: false,
    );
    for (final entry in _sources.entries) {
      final s = entry.value;
      final match = [
        s.path,
        s.anchor.heading,
        s.text,
        s.terms,
      ].any((v) => v.toLowerCase().contains(query));
      if (match) {
        matches.add(entry.key);
      } else if (qualifier.hasMatch(s.text) ||
          qualifier.hasMatch(s.anchor.heading) ||
          qualifier.hasMatch(s.terms)) {
        qualifiers.add(entry.key);
      } else {
        others.add(entry.key);
      }
    }
    final ordered = [...matches, ...qualifiers, ...others];
    if (offset > ordered.length) throw const FormatException();
    final page = ordered.skip(offset).take(8).toList();
    return jsonEncode({
      'status': 'ok',
      'coverage': 'authorized_saved_documents_only',
      'gaps': _gaps.toList(),
      'next_offset': offset + page.length < ordered.length
          ? offset + page.length
          : -1,
      'candidates': [
        for (final ref in page)
          {
            'ref': ref,
            'path': _sources[ref]!.path,
            'start_utf16': _sources[ref]!.anchor.start,
            'preview': contextPage(
              _sources[ref]!.text,
              0,
              limit: 100,
            )['content'],
          },
      ],
    });
  }
}
