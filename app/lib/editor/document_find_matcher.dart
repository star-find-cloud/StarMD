import 'dart:async';
import 'dart:isolate';

enum DocumentFindIssue { invalidPattern, timeout, tooManyMatches, unavailable }

/// A half-open UTF-16 range within one input run. Groups include the entire
/// match at index zero for regex searches; literal searches have no groups.
typedef DocumentFindHit = ({
  int run,
  int start,
  int end,
  List<String?>? groups,
});

typedef _ScanResult = ({
  List<DocumentFindHit> hits,
  DocumentFindIssue? issue,
  bool skippedEmpty,
});

typedef _ScanRequest = ({
  SendPort replyTo,
  List<String> texts,
  String query,
  bool caseSensitive,
  bool regex,
});

/// Runs one scan at a time without blocking the caller on pattern evaluation.
final class DocumentFindMatcher {
  void Function()? _cancel;

  /// Returns null if cancelled or superseded. Errors never deliver usable hits.
  Future<
    ({List<DocumentFindHit> hits, DocumentFindIssue? issue, bool skippedEmpty})?
  >
  scan(
    List<String> texts,
    String query, {
    bool caseSensitive = false,
    bool regex = false,
    Duration timeout = const Duration(seconds: 2),
  }) async {
    cancel();
    if (query.isEmpty) {
      return (
        hits: const <DocumentFindHit>[],
        issue: null,
        skippedEmpty: false,
      );
    }

    final elapsed = Stopwatch()..start();
    final result = Completer<_ScanResult?>();
    final port = ReceivePort();
    Isolate? worker;
    late final Timer deadline;

    void cleanup() {
      deadline.cancel();
      port.close();
      worker?.kill(priority: Isolate.immediate);
      _cancel = null;
    }

    void finish(_ScanResult? value) {
      cleanup();
      result.complete(value);
    }

    _cancel = () => finish(null);
    const timedOut = (
      hits: <DocumentFindHit>[],
      issue: DocumentFindIssue.timeout,
      skippedEmpty: false,
    );
    deadline = Timer(timeout, () => finish(timedOut));
    port.listen((message) {
      if (elapsed.elapsed >= timeout) {
        finish(timedOut);
      } else if (message is _ScanResult) {
        finish(message);
      } else {
        // Unexpected worker failures must not look like zero matches.
        final error = message as List<dynamic>;
        cleanup();
        result.completeError(
          RemoteError(error[0] as String, error[1] as String),
        );
      }
    });

    unawaited(
      Isolate.spawn<_ScanRequest>(_findInRuns, (
        replyTo: port.sendPort,
        texts: texts,
        query: query,
        caseSensitive: caseSensitive,
        regex: regex,
      ), onError: port.sendPort).then(
        (isolate) {
          if (result.isCompleted) {
            isolate.kill(priority: Isolate.immediate);
          } else {
            worker = isolate;
          }
        },
        onError: (Object error, StackTrace stack) {
          if (result.isCompleted) return;
          cleanup();
          result.completeError(error, stack);
        },
      ),
    );
    return result.future;
  }

  void cancel() => _cancel?.call();
}

// Keep both the number of objects and the captured text bounded, independently
// of document size. An oversized scan cannot feed a partial Replace All.
const _maxHits = 20000;
const _maxCaptureSlots = 100000;
const _maxCaptureCodeUnits = 4 * 1024 * 1024;

void _findInRuns(_ScanRequest request) {
  final RegExp pattern;
  try {
    pattern = RegExp(
      request.regex ? request.query : RegExp.escape(request.query),
      caseSensitive: request.caseSensitive,
      unicode: true,
    );
  } on FormatException {
    Isolate.exit(request.replyTo, (
      hits: const <DocumentFindHit>[],
      issue: DocumentFindIssue.invalidPattern,
      skippedEmpty: false,
    ));
  }

  final hits = <DocumentFindHit>[];
  var skippedEmpty = false;
  var captureSlots = 0;
  var captureCodeUnits = 0;
  Never overflow() => Isolate.exit(request.replyTo, (
    hits: const <DocumentFindHit>[],
    issue: DocumentFindIssue.tooManyMatches,
    skippedEmpty: skippedEmpty,
  ));

  for (var run = 0; run < request.texts.length; run++) {
    for (final match in pattern.allMatches(request.texts[run])) {
      if (match.start == match.end) {
        skippedEmpty = true;
        continue;
      }
      if (hits.length == _maxHits) overflow();
      List<String?>? groups;
      if (request.regex) {
        captureSlots += match.groupCount + 1;
        if (captureSlots > _maxCaptureSlots) overflow();
        groups = [];
        for (var index = 0; index <= match.groupCount; index++) {
          final group = match.group(index);
          captureCodeUnits += group?.length ?? 0;
          if (captureCodeUnits > _maxCaptureCodeUnits) overflow();
          groups.add(group);
        }
      }
      hits.add((
        run: run,
        start: match.start,
        end: match.end,
        groups: groups == null ? null : List.unmodifiable(groups),
      ));
    }
  }
  Isolate.exit(request.replyTo, (
    hits: List<DocumentFindHit>.unmodifiable(hits),
    issue: null,
    skippedEmpty: skippedEmpty,
  ));
}

final _replacementToken = RegExp(r'\$(\d{1,2}|&|\$)');

/// A replacement parsed once for all matches in one operation.
final class DocumentReplacementTemplate {
  DocumentReplacementTemplate(this.replacement) {
    var previous = 0;
    var literal = StringBuffer();
    var order = 0;
    String? lastToken;
    void flushLiteral() {
      if (literal.isEmpty) return;
      final text = literal.toString();
      _literalLength += text.length;
      _literals.add((order: order++, value: text, times: 1));
      literal = StringBuffer();
      lastToken = null;
    }

    for (final match in _replacementToken.allMatches(replacement)) {
      if (match.start > previous) {
        literal.write(replacement.substring(previous, match.start));
      }
      previous = match.end;
      final token = match.group(1)!;
      if (token == r'$') {
        literal.write(r'$');
        continue;
      }

      flushLiteral();
      final reference = _references.putIfAbsent(
        token,
        () => _ReplacementReference(
          token == '&' ? 0 : int.parse(token),
          match.group(0)!,
        ),
      );
      reference.count++;
      if (token == lastToken) {
        final last = reference.runs.last;
        reference.runs[reference.runs.length - 1] = (
          order: last.order,
          times: last.times + 1,
        );
      } else {
        reference.runs.add((order: order++, times: 1));
      }
      lastToken = token;
    }
    literal.write(replacement.substring(previous));
    flushLiteral();
    _constant = _references.isEmpty ? _literals.firstOrNull?.value ?? '' : null;
  }

  final String replacement;
  final _literals = <_ReplacementPiece>[];
  final _references = <String, _ReplacementReference>{};
  late final String? _constant;
  late final String _literalOutput = _literals
      .map((piece) => piece.value)
      .join();
  int _literalLength = 0;

  /// A null capture contributes no text. Missing group numbers preserve the
  /// exact token spelling. Null groups means literal search and replacement.
  ///
  /// Measures the output before allocating it, and does not walk any of the
  /// per-occurrence runs for empty captures.
  String? expand(List<String?>? groups, {int? limit}) {
    final constant = groups == null ? replacement : _constant;
    if (constant != null) {
      return limit != null && constant.length > limit ? null : constant;
    }

    var length = _literalLength;
    if (limit != null && length > limit) return null;
    final active = <(_ReplacementReference, String)>[];
    for (final reference in _references.values) {
      final value = reference.index < groups!.length
          ? groups[reference.index] ?? ''
          : reference.token;
      if (value.isEmpty) continue;
      if (limit != null && reference.count > (limit - length) ~/ value.length) {
        return null;
      }
      length += reference.count * value.length;
      active.add((reference, value));
    }
    if (length == 0) return '';
    if (active.isEmpty) return _literalOutput;
    if (_literals.isEmpty && active.length == 1) {
      final (reference, value) = active.single;
      return value * reference.count;
    }

    final ordered = [
      ..._literals,
      for (final (reference, value) in active)
        for (final run in reference.runs)
          (order: run.order, value: value, times: run.times),
    ]..sort((a, b) => a.order.compareTo(b.order));
    final result = StringBuffer();
    for (final piece in ordered) {
      result.write(piece.times == 1 ? piece.value : piece.value * piece.times);
    }
    return result.toString();
  }
}

typedef _ReplacementPiece = ({int order, String value, int times});

final class _ReplacementReference {
  _ReplacementReference(this.index, this.token);

  final int index;
  final String token;
  final runs = <({int order, int times})>[];
  int count = 0;
}

/// Applies the prototype's replacement tokens only for a regex match.
/// Returns null before materializing output above the supplied editor limit.
String? expandDocumentReplacement(
  String replacement,
  List<String?>? groups, {
  int? limit,
}) => groups == null
    ? (limit != null && replacement.length > limit ? null : replacement)
    : DocumentReplacementTemplate(replacement).expand(groups, limit: limit);
