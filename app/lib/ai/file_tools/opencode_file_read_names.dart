// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// packages/core/src/tool/plugin/read.ts: alternatePath, similar and canonical.
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:path/path.dart' as p;

import 'opencode_unicode.dart';

typedef OpenCodeReadNames = ({
  String? corrected,
  List<String> suggestions,
  String? missingFolder,
  String? nearestFolder,
});

const OpenCodeReadNames _nothing = (
  corrected: null,
  suggestions: [],
  missingFolder: null,
  nearestFolder: null,
);
final _spaces = RegExp(r'[\u00a0\u202f]');
final _apostrophes = RegExp(r'[\u2018\u2019]');

/// Examine the nearest authorized existing parent of a missing local path. The
/// caller supplies live authority to list it, to choose an eligible alternate,
/// and (separately) to disclose a candidate name. [inspect] must check the
/// workspace's complete no-link boundary, not just the final component.
/// Returned paths never authorize file I/O: authorize a corrected path
/// independently before attempting the actual read.
///
/// Filename keys preserve Unicode canonical equivalence and the four upstream
/// lookalike folds. Alternates must be unique before individual permissions.
Future<OpenCodeReadNames> findOpenCodeReadNames({
  required String workspaceRoot,
  required String missingPath,
  required FutureOr<bool> Function(String) canListParent,
  required FutureOr<bool> Function(String) canCorrect,
  required FutureOr<bool> Function(String) canSuggest,
  required Future<FileSystemEntityType> Function(String) inspect,
  void Function()? check,
}) async {
  if (!p.isAbsolute(workspaceRoot) ||
      !p.isAbsolute(missingPath) ||
      workspaceRoot != p.normalize(workspaceRoot) ||
      missingPath != p.normalize(missingPath) ||
      !p.isWithin(workspaceRoot, missingPath)) {
    return _nothing;
  }

  var parent = p.dirname(missingPath);
  String? missingFolder;
  check?.call();
  if (!await canListParent(parent)) return _nothing;
  check?.call();
  try {
    if (await inspect(missingPath) != FileSystemEntityType.notFound) {
      return _nothing;
    }
    while (true) {
      check?.call();
      if (!await canListParent(parent)) return _nothing;
      check?.call();
      final type = await inspect(parent);
      if (type == FileSystemEntityType.directory) break;
      if (type != FileSystemEntityType.notFound ||
          p.equals(parent, workspaceRoot) ||
          !p.isWithin(workspaceRoot, parent)) {
        return _nothing;
      }
      missingFolder = parent;
      parent = p.dirname(parent);
    }
    if (!await canListParent(parent)) return _nothing;
    check?.call();
    final wanted = p.basename(missingFolder ?? missingPath);
    final key = _canonical(wanted);

    final ranked = <_RankedName>[];
    String? alternate;
    var matchCount = 0;
    await for (final entry in Directory(parent).list(followLinks: false)) {
      check?.call();
      if (entry is! File && entry is! Directory ||
          missingFolder != null && entry is! Directory) {
        continue;
      }
      final name = p.basename(entry.path);
      if (name == wanted) continue;
      if (entry is File && _canonical(name) == key) {
        alternate = entry.path;
        matchCount++;
      }
      final rank = _rank(name, wanted);
      if (rank != null) {
        ranked.add((
          path: entry.path,
          name: name,
          type: entry is File
              ? FileSystemEntityType.file
              : FileSystemEntityType.directory,
          tier: rank.tier,
          distance: rank.distance,
        ));
      }
    }

    if (!await canListParent(parent)) return _nothing;
    check?.call();
    if (matchCount == 1 &&
        alternate != null &&
        await canCorrect(alternate) &&
        await inspect(alternate) == FileSystemEntityType.file &&
        await canListParent(parent) &&
        await canCorrect(alternate)) {
      check?.call();
      return (
        corrected: alternate,
        suggestions: const <String>[],
        missingFolder: null,
        nearestFolder: null,
      );
    }

    ranked.sort((a, b) {
      final tier = a.tier.compareTo(b.tier);
      if (tier != 0) return tier;
      final distance = a.distance.compareTo(b.distance);
      if (distance != 0) return distance;
      // Deterministic native names without Intl's locale-specific collation.
      final folded = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      return folded == 0 ? a.name.compareTo(b.name) : folded;
    });
    final suggestions = <String>[];
    for (final candidate in ranked) {
      check?.call();
      if (await canSuggest(candidate.path) &&
          await inspect(candidate.path) == candidate.type &&
          await canSuggest(candidate.path)) {
        suggestions.add(candidate.path);
        if (suggestions.length == 3) break;
      }
    }

    if (!await canListParent(parent)) return _nothing;
    // Authorizations may have changed while checking another suggestion. Do
    // not preserve a stale name grant across those awaits.
    final visible = <String>[];
    for (final path in suggestions) {
      check?.call();
      if (await canSuggest(path)) visible.add(path);
    }
    if (!await canListParent(parent)) return _nothing;
    check?.call();
    return (
      corrected: null,
      suggestions: List<String>.unmodifiable(visible),
      missingFolder: missingFolder,
      nearestFolder: missingFolder == null ? null : parent,
    );
  } on FileSystemException {
    // A missing or changed directory cannot provide a safe alternate.
    return _nothing;
  }
}

typedef _RankedName = ({
  String path,
  String name,
  FileSystemEntityType type,
  int tier,
  int distance,
});

String _canonical(String name) =>
    openCodeCanonicalUnicode(name)
        .replaceAll(_spaces, ' ')
        .replaceAll(_apostrophes, "'");

String _stem(String name) {
  final stem = p.basenameWithoutExtension(name);
  return stem.isEmpty ? name : stem;
}

({int tier, int distance})? _rank(String name, String requested) {
  final candidate = name.toLowerCase();
  final target = requested.toLowerCase();
  if (candidate == target) return (tier: 1, distance: 0);
  // Lookalike spellings are either recovered, ambiguous, or ineligible. Do
  // not convert a refused/ambiguous alternate into a suggested filename.
  if (_canonical(candidate) == _canonical(target)) return null;

  final wanted = _stem(target);
  final found = _stem(candidate);
  final int tier;
  if (found == wanted) {
    tier = 2;
  } else if (math.min(found.length, wanted.length) >= 3 &&
      (candidate.contains(target) ||
          target.contains(candidate) ||
          found.contains(wanted) ||
          wanted.contains(found))) {
    tier = 3;
  } else {
    final typos = wanted.length < 3 ? 0 : (wanted.length < 5 ? 1 : 2);
    if (typos == 0 ||
        (found.length - wanted.length).abs() > typos ||
        _distance(found, wanted) > typos) {
      return null;
    }
    tier = 4;
  }
  return (tier: tier, distance: _distance(candidate, target));
}

int _distance(String a, String b) {
  var previous = List.generate(b.length + 1, (index) => index);
  for (var i = 1; i <= a.length; i++) {
    final current = [i];
    for (var j = 1; j <= b.length; j++) {
      current.add(
        math.min(
          math.min(previous[j] + 1, current[j - 1] + 1),
          previous[j - 1] +
              (a.codeUnitAt(i - 1) == b.codeUnitAt(j - 1) ? 0 : 1),
        ),
      );
    }
    previous = current;
  }
  return previous.last;
}
