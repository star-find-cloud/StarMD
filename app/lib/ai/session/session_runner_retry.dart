// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// core/src/model-retry.ts:12–88, session/runner/retry.ts:58–75.
part of 'session_runner.dart';

typedef _RetryDecision = ({int attempt, Duration delay});

final class _SessionRetry {
  _SessionRetry(this.clock, this.random);

  final DateTime Function() clock;
  final double Function() random;
  var _attempt = 1;
  var _ordinary = 0;
  var _unreachable = 0;
  var _timeouts = 0;
  DateTime? _unreachableSince;

  static const _unreachableCodes = {
    'ENOTFOUND',
    'EAI_AGAIN',
    'ENETUNREACH',
    'EHOSTUNREACH',
    'ENETDOWN',
  };

  _RetryDecision? decide(
    SessionModelStreamException error, {
    required bool started,
  }) {
    final retryable =
        error.retryable ||
        (started && error.kind == SessionModelErrorKind.interrupted);
    if (!retryable ||
        error.kind == SessionModelErrorKind.contextOverflow ||
        error.kind == SessionModelErrorKind.payloadTooLarge) {
      return null;
    }
    final unreachable =
        error.kind == SessionModelErrorKind.transport &&
        _unreachableCodes.contains(error.code);
    if (error.kind == SessionModelErrorKind.transport &&
        error.code == 'Timeout' &&
        ++_timeouts > 3) {
      return null;
    }
    final int gap;
    if (unreachable) {
      final now = clock();
      _unreachableSince ??= now;
      if (now.difference(_unreachableSince!) >= const Duration(hours: 1)) {
        return null;
      }
      gap = min(30000, _jitter(_gap(++_unreachable, 30000)));
    } else {
      if (_ordinary >= 10) return null;
      gap = max(
        _jitter(_gap(++_ordinary, 10000)),
        min(error.retryAfterMs ?? 0, 15 * 60 * 1000),
      );
    }
    return (attempt: ++_attempt, delay: Duration(milliseconds: gap));
  }

  static int _gap(int attempt, int ceiling) =>
      attempt > 5 ? ceiling : min(ceiling, 2000 << (attempt - 1));

  int _jitter(int milliseconds) => (milliseconds * (.8 + .4 * random())).ceil();
}
