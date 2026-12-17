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

/// Applies the prototype's replacement tokens only for a regex match.
/// Returns null before materializing output above the supplied editor limit.
String? expandDocumentReplacement(
  String replacement,
  List<String?>? groups, {
  int? limit,
}) {
  if (groups == null) {
    return limit != null && replacement.length > limit ? null : replacement;
  }
  final output = StringBuffer();
  var previous = 0;
  for (final match in _replacementToken.allMatches(replacement)) {
    final token = match.group(1)!;
    final index = token == r'$'
        ? null
        : token == '&'
        ? 0
        : int.parse(token);
    final value = index == null
        ? r'$'
        : index < groups.length
        ? groups[index] ?? ''
        : match.group(0)!;
    if (limit != null &&
        output.length + match.start - previous + value.length > limit) {
      return null;
    }
    output.write(replacement.substring(previous, match.start));
    output.write(value);
    previous = match.end;
  }
  if (limit != null && output.length + replacement.length - previous > limit) {
    return null;
  }
  output.write(replacement.substring(previous));
  return output.toString();
}
