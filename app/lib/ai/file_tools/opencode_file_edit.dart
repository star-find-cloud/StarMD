// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// packages/core/src/tool/plugin/edit.ts.

typedef _Match = ({int start, int end});

String openCodeMatchTypography(String value) => value
    .replaceAll(RegExp('[‘’‚‛]'), "'")
    .replaceAll(RegExp('[“”„‟]'), '"')
    .replaceAll(RegExp('[‐‑‒–—―−]'), '-')
    .replaceAll(RegExp(r'[\u00A0\u2002-\u200A\u202F\u205F\u3000]'), ' ');

List<_Match> _occurrences(String text, String query) {
  final result = <_Match>[];
  var offset = 0;
  while ((offset = text.indexOf(query, offset)) >= 0) {
    result.add((start: offset, end: offset + query.length));
    offset += query.length;
  }
  return result;
}

List<_Match> _lineOccurrences(String text, String query) {
  final hasNewline = query.endsWith('\n');
  final expected = query.split('\n');
  if (hasNewline) expected.removeLast();
  final lines = RegExp(r'[^\n]*(?:\n|$)')
      .allMatches(text)
      .where((match) => match.end > match.start)
      .toList();
  final result = <_Match>[];
  for (var i = 0; i + expected.length <= lines.length; i++) {
    var equal = true;
    for (var j = 0; j < expected.length; j++) {
      if (openCodeMatchTypography(lines[i + j][0]!.trimRight()) !=
          openCodeMatchTypography(expected[j].trimRight())) {
        equal = false;
        break;
      }
    }
    if (!equal) continue;
    final first = lines[i];
    final last = lines[i + expected.length - 1];
    final ending = last[0]!.endsWith('\n');
    if (hasNewline && !ending) continue;
    final end = last.end - (!hasNewline && ending ? 1 : 0);
    if (result.isEmpty || result.last.end <= first.start) {
      result.add((start: first.start, end: end));
    }
  }
  return result;
}

String _ending(String text, String fallback) {
  final whole = '\n'.allMatches(text).length;
  if (whole == 0) return fallback;
  final crlf = '\r\n'.allMatches(text).length;
  return switch (crlf.compareTo(whole - crlf)) {
    0 => fallback,
    > 0 => '\r\n',
    _ => '\n',
  };
}

// Map retained lines by LCS, then pair changed lines within each gap.
List<int?> _align(List<String> before, List<String> after) {
  final width = after.length + 1;
  final table = List<int>.filled((before.length + 1) * width, 0);
  for (var i = before.length - 1; i >= 0; i--) {
    for (var j = after.length - 1; j >= 0; j--) {
      final index = i * width + j;
      final remove = table[index + width], insert = table[index + 1];
      table[index] = before[i] == after[j]
          ? table[index + width + 1] + 1
          : (remove >= insert ? remove : insert);
    }
  }
  final result = List<int?>.filled(after.length, null);
  var i = 0, j = 0, firstBefore = 0, firstAfter = 0;
  void flush() {
    for (var k = 0; firstBefore + k < i && firstAfter + k < j; k++) {
      result[firstAfter + k] = firstBefore + k;
    }
  }

  while (i < before.length && j < after.length) {
    if (before[i] == after[j]) {
      flush();
      result[j++] = i++;
      firstBefore = i;
      firstAfter = j;
    } else if (table[(i + 1) * width + j] >= table[i * width + j + 1]) {
      i++;
    } else {
      j++;
    }
  }
  i = before.length;
  j = after.length;
  flush();
  return result;
}

String _withRegionEndings(String region, String replacement, String fallback) {
  if (!replacement.contains('\n')) return replacement;
  if (!region.contains('\n')) return replacement.replaceAll('\n', fallback);
  if (fallback == '\n' && !region.contains('\r\n')) return replacement;
  if (fallback == '\r\n' && !RegExp(r'(?<!\r)\n').hasMatch(region)) {
    return replacement.replaceAll('\n', '\r\n');
  }
  final endings = RegExp(r'\r?\n')
      .allMatches(region)
      .map((m) => m[0]!)
      .toList();
  final after = replacement.split('\n');
  String key(String line) => openCodeMatchTypography(line.trimRight());
  final source = _align(
    region.split(RegExp(r'\r?\n')).map(key).toList(),
    after.map(key).toList(),
  );
  final output = StringBuffer();
  for (var i = 0; i < after.length; i++) {
    output.write(after[i]);
    if (i == after.length - 1) continue;
    final from = source[i];
    output.write(
      from != null && from < endings.length ? endings[from] : fallback,
    );
  }
  return output.toString();
}

int _before(List<int> positions, int offset) {
  var low = 0, high = positions.length;
  while (low < high) {
    final mid = (low + high) >> 1;
    if (positions[mid] < offset) {
      low = mid + 1;
    } else {
      high = mid;
    }
  }
  return low;
}

/// Apply the upstream exact, typography and line-trailing-whitespace tiers.
/// Adjacent byte content remains unchanged, including original line endings.
({String text, int matches}) deriveOpenCodeEdit(
  String source,
  String oldString,
  String newString, {
  required bool replaceAll,
}) {
  if (oldString == newString) {
    throw const FormatException(
      'No changes to apply: oldString and newString are identical.',
    );
  }
  if (oldString.isEmpty) {
    throw const FormatException(
      'oldString must not be empty. Use write to create or overwrite a file.',
    );
  }
  final endingsOnly =
      oldString.replaceAll('\r', '') == newString.replaceAll('\r', '');
  final view = endingsOnly ? source : source.replaceAll('\r\n', '\n');
  final search = endingsOnly ? oldString : oldString.replaceAll('\r\n', '\n');
  final replacement = endingsOnly
      ? newString
      : newString.replaceAll('\r\n', '\n');
  var matches = _occurrences(view, search);
  if (!endingsOnly && matches.isEmpty) {
    matches = _occurrences(
      openCodeMatchTypography(view),
      openCodeMatchTypography(search),
    );
    if (matches.isEmpty) matches = _lineOccurrences(view, search);
  }
  if (matches.isEmpty || (!replaceAll && matches.length != 1)) {
    return (text: source, matches: matches.length);
  }
  final removed = <int>[];
  if (!endingsOnly) {
    for (final match in '\r\n'.allMatches(source)) {
      removed.add(match.start - removed.length);
    }
  }
  final fileEnding = _ending(source, '\n');
  final output = StringBuffer();
  var offset = 0;
  for (final match in matches) {
    final start = match.start + _before(removed, match.start);
    final end = match.end + _before(removed, match.end);
    final region = source.substring(start, end);
    output.write(source.substring(offset, start));
    output.write(
      endingsOnly || !source.contains('\r')
          ? replacement
          : _withRegionEndings(
              region,
              replacement,
              _ending(region, fileEnding),
            ),
    );
    offset = end;
  }
  output.write(source.substring(offset));
  return (text: output.toString(), matches: matches.length);
}

/// The upstream miss hint only exposes matched lines to an already authorized
/// reader. A write permission alone must never reveal the file.
String? openCodeEditMissHint(
  String source,
  String oldString,
  String newString,
) {
  final view = source.replaceAll('\r\n', '\n');
  final replacement = newString.replaceAll('\r\n', '\n');
  if (replacement.trim().length >= 20 &&
      openCodeMatchTypography(view)
          .contains(openCodeMatchTypography(replacement))) {
    return 'newString is already in the file, so this edit may already be applied.';
  }
  String key(String line) =>
      openCodeMatchTypography(line).replaceAll(RegExp(r'\s+'), ' ').trim();
  final distinct = RegExp(r'[\p{L}\p{N}]', unicode: true);
  final lines = view.split('\n');
  final search = oldString.replaceAll('\r\n', '\n').split('\n');
  final positions = <String, List<int>>{};
  for (var i = 0; i < lines.length; i++) {
    final value = key(lines[i]);
    if (distinct.hasMatch(value)) (positions[value] ??= []).add(i);
  }
  final votes = <int, int>{};
  var wanted = 0;
  for (var i = 0; i < search.length; i++) {
    final value = key(search[i]);
    if (!distinct.hasMatch(value)) continue;
    wanted++;
    for (final hit in positions[value] ?? const []) {
      votes.update(hit - i, (count) => count + 1, ifAbsent: () => 1);
    }
  }
  var start = 0, count = 0;
  for (final vote in votes.entries) {
    if (vote.value > count) {
      start = vote.key;
      count = vote.value;
    }
  }
  if (count == 0 || count * 2 < wanted) return null;
  final matched = <int>[];
  for (var i = 0; i < search.length; i++) {
    final at = start + i;
    final value = key(search[i]);
    if (value.isNotEmpty &&
        at >= 0 &&
        at < lines.length &&
        key(lines[at]) == value) {
      matched.add(at);
    }
  }
  final from = matched.first;
  final end = matched.last + 1 < from + 12 ? matched.last + 1 : from + 12;
  return [
    'The closest lines in the file:',
    for (var i = from; i < end; i++)
      '${i + 1}: ${lines[i].length > 200 ? '${lines[i].substring(0, 200)}…' : lines[i]}',
  ].join('\n');
}
