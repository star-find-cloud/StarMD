import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'wiki_store.dart';

/// Offsets refer to exact UTF-16 source ranges, including internal CRLFs.
typedef WikiParagraph = ({int start, int end, String heading, String digest});

enum WikiLocation { located, missing, ambiguous }

Iterable<WikiParagraph> wikiParagraphs(String source) sync* {
  final headings = <int, String>{};
  final header = RegExp(r'^ {0,3}(#{1,6})[ \t]+(.+?)\s*$');
  final fence = RegExp(r'^ {0,3}(`{3,}|~{3,})');
  String? marker;
  int? start;
  var end = 0;
  WikiParagraph anchor(int start, int end) => (
    start: start,
    end: end,
    heading: jsonEncode(headings.values.toList()),
    digest: sha256
        .convert(
          utf8.encode(
            source.substring(start, end).replaceAll(RegExp(r'\r\n?'), '\n'),
          ),
        )
        .toString(),
  );
  for (final match in RegExp(r'[^\r\n]*(?:\r\n|\r|\n|$)').allMatches(source)) {
    if (match.start == source.length) break;
    final line = match[0]!.replaceFirst(RegExp(r'[\r\n]+$'), '');
    if (marker != null) {
      end = match.start + line.length;
      final trimmed = line.trimRight();
      final closing = fence.firstMatch(trimmed);
      if (closing != null &&
          closing.end == trimmed.length &&
          closing[1]![0] == marker[0] &&
          closing[1]!.length >= marker.length) {
        yield anchor(start!, end);
        start = null;
        marker = null;
      }
      continue;
    }
    final heading = header.firstMatch(line), opening = fence.firstMatch(line);
    final boundary = line.trim().isEmpty || heading != null || opening != null;
    if (boundary && start != null) {
      yield anchor(start, end);
      start = null;
    }
    if (opening != null) {
      marker = opening[1];
      start = match.start;
      end = match.start + line.length;
      continue;
    }
    if (heading != null) {
      final level = heading[1]!.length;
      headings.removeWhere((k, v) => k >= level);
      headings[level] = heading[2]!;
      continue;
    }
    if (!boundary) {
      start ??= match.start;
      end = match.start + line.length;
    }
  }
  if (start != null) yield anchor(start, end);
}

({WikiLocation status, WikiParagraph? paragraph}) locateWikiEvidence(
  WikiRelation row,
  String source,
) {
  final matches = wikiParagraphs(source)
      .where((p) => p.heading == row.headingPath && p.digest == row.digest)
      .take(2)
      .toList();
  return (
    status: switch (matches.length) {
      0 => WikiLocation.missing,
      1 => WikiLocation.located,
      _ => WikiLocation.ambiguous,
    },
    paragraph: matches.length == 1 ? matches.single : null,
  );
}
