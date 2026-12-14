part of 'repository_service.dart';

enum ChangeLineKind { context, addition, deletion }

typedef _Highlight = ({int start, int end});

/// One Git patch row. The number is one-based and belongs to the old file
/// for deletions or the new file otherwise. Highlight ranges are half-open
/// UTF-16 offsets into the text, which excludes the line terminator.
typedef RepositoryChangeLine = ({
  int number,
  String text,
  ChangeLineKind kind,
  List<({int start, int end})> highlights,
});

final _lineEnding = RegExp(r'\r?\n$');

({int additions, int deletions}) _appendHunkLines(
  DiffHunk hunk,
  List<RepositoryChangeLine> lines,
) {
  var additions = 0;
  var deletions = 0;
  final addedRows = <int>[];
  final deletedRows = <int>[];

  void highlightReplacements() {
    for (var i = 0; i < addedRows.length && i < deletedRows.length; i++) {
      final deleted = lines[deletedRows[i]];
      final added = lines[addedRows[i]];
      final highlights = _replacementHighlights(deleted.text, added.text);
      lines[deletedRows[i]] = (
        number: deleted.number,
        text: deleted.text,
        kind: deleted.kind,
        highlights: highlights.deleted,
      );
      lines[addedRows[i]] = (
        number: added.number,
        text: added.text,
        kind: added.kind,
        highlights: highlights.added,
      );
    }
    addedRows.clear();
    deletedRows.clear();
  }

  for (final line in hunk.lines) {
    final kind = switch (line.origin) {
      GitDiffLine.context => ChangeLineKind.context,
      GitDiffLine.addition => ChangeLineKind.addition,
      GitDiffLine.deletion => ChangeLineKind.deletion,
      _ => null,
    };
    if (kind == null) continue;
    switch (kind) {
      case ChangeLineKind.context:
        highlightReplacements();
      case ChangeLineKind.addition:
        additions++;
        addedRows.add(lines.length);
      case ChangeLineKind.deletion:
        deletions++;
        deletedRows.add(lines.length);
    }
    lines.add((
      number: kind == ChangeLineKind.deletion
          ? line.oldLineNumber
          : line.newLineNumber,
      text: line.content.replaceFirst(_lineEnding, ''),
      kind: kind,
      highlights: const [],
    ));
  }
  highlightReplacements();
  return (additions: additions, deletions: deletions);
}

({List<_Highlight> deleted, List<_Highlight> added}) _replacementHighlights(
  String before,
  String after,
) {
  final oldWords = _words.allMatches(before).toList();
  final newWords = _words.allMatches(after).toList();
  final symbols = <String, int>{};
  List<int> encode(List<RegExpMatch> words) => [
    for (final word in words)
      symbols.putIfAbsent(word[0]!, () => symbols.length),
  ];
  final from = encode(oldWords);
  final to = encode(newWords);
  // The diff engine must compare one non-surrogate UTF-16 unit per token.
  if (symbols.length > 0xd800) {
    return (deleted: const [], added: const []);
  }
  final edits = dmp.diff(
    String.fromCharCodes(from),
    String.fromCharCodes(to),
    checklines: false,
  );
  if (!edits.any((edit) => edit.operation == dmp.DIFF_EQUAL)) {
    return (deleted: const [], added: const []);
  }

  var oldOffset = 0;
  var newOffset = 0;
  final deleted = <_Highlight>[];
  final added = <_Highlight>[];
  for (final edit in edits) {
    final length = edit.text.length;
    switch (edit.operation) {
      case dmp.DIFF_EQUAL:
        oldOffset += length;
        newOffset += length;
      case dmp.DIFF_DELETE:
        deleted.add((
          start: oldWords[oldOffset].start,
          end: oldWords[oldOffset + length - 1].end,
        ));
        oldOffset += length;
      case dmp.DIFF_INSERT:
        added.add((
          start: newWords[newOffset].start,
          end: newWords[newOffset + length - 1].end,
        ));
        newOffset += length;
    }
  }
  return (deleted: List.unmodifiable(deleted), added: List.unmodifiable(added));
}

// Group alphabetic words. Han characters remain individually comparable,
// while Unicode mode keeps supplementary characters together.
final _words = RegExp(
  r'(?:(?!\p{Script=Han})[\p{L}\p{N}\p{M}_])+|.\p{M}*',
  unicode: true,
  dotAll: true,
);
