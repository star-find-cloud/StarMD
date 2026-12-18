part of 'surface.dart';

/// Global row coordinates without offscreen painters. A Fenwick tree keeps
/// prefix heights and offset lookups logarithmic as estimates are replaced.
/// Cells in a table row share a top, so only its last cell contributes height.
class _ViewportRows {
  _ViewportRows(
    this.rows,
    double lineHeight,
    _ViewportRows? previous,
    this.blockInsets,
  ) : _tree = List.filled(rows.length + 1, 0.0) {
    for (var i = 0; i < rows.length; i++) {
      final row = rows[i];
      final last =
          i + 1 == rows.length ||
          row.kind != RowKind.tableCell ||
          rows[i + 1].tableRowBlock != row.tableRowBlock;
      if (last) {
        final cached = previous?._measured[i];
        if (cached != null &&
            previous!.rows[i].kind == row.kind &&
            previous.blockInsets[previous.rows[i].sourceStart] ==
                blockInsets[row.sourceStart] &&
            previous.rows[i].text == row.text) {
          _measured[i] = cached;
        }
        _tree[i + 1] +=
            _measured[i] ??
            (lineHeight * math.max(1, row.lineCount) +
                (blockInsets[row.sourceStart] ?? 0));
      }
      final k = i + 1;
      final parent = k + (k & -k);
      if (parent < _tree.length) _tree[parent] += _tree[k];
    }
  }

  final List<ProjectedRow> rows;
  final Map<int, double> blockInsets;
  final List<double> _tree;
  final _measured = <int, double>{};

  double top(int index) {
    var sum = 0.0;
    for (var k = index; k > 0; k -= k & -k) {
      sum += _tree[k];
    }
    return sum;
  }

  void measure(int i, double height) {
    if (_measured[i] == height) return;
    final delta = height - (top(i + 1) - top(i));
    _measured[i] = height;
    for (var k = i + 1; k < _tree.length; k += k & -k) {
      _tree[k] += delta;
    }
  }

  int at(double y) {
    var index = 0;
    for (var step = 1 << (rows.length.bitLength - 1); step > 0; step >>= 1) {
      final next = index + step;
      if (next < _tree.length && _tree[next] <= y) {
        index = next;
        y -= _tree[next];
      }
    }
    return math.min(index, rows.length - 1);
  }

  /// Half-open projected interval. Count physical Markdown lines, including
  /// hidden delimiters, and never split a projected block or table row.
  (int, int) range(int first, int last, int margin) {
    final from = rows[first].firstLine - margin;
    final to = rows[last].firstLine + rows[last].lineCount + margin;
    while (first > 0) {
      final before = rows[first - 1];
      if (before.firstLine + before.lineCount <= from) break;
      first--;
    }
    while (last + 1 < rows.length && rows[last + 1].firstLine < to) {
      last++;
    }
    return (first, last + 1);
  }
}
