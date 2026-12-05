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
  for (final match in RegExp(r'[^\r\n]*(?:\r\n|\r|\n|$)').allMatches(source)) {
    final line = match[0]!.replaceFirst(RegExp(r'[\r\n]+$'), '');
    final heading = header.firstMatch(line), opening = fence.firstMatch(line);
    final boundary =
        line.trim().isEmpty ||
        marker != null ||
        heading != null ||
        opening != null;
    if (boundary && start != null) {
      yield (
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
      start = null;
    }
    if (marker != null) {
      if (line.trim().length >= marker.length &&
          line.trim().split('').every((c) => c == marker![0])) {
        marker = null;
      }
      continue;
    }
    if (opening != null) {
      marker = opening[1];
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
