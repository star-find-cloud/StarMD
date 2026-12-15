// Derived from OpenCode v2.5.0; see app/assets/opencode_session/LICENSE.opencode.
// core/src/session/runner/step.ts:77–425.
part of 'session_runner.dart';

const _stepInterrupted = {'type': 'aborted', 'message': 'Step interrupted'};
const _toolInterrupted = {
  'type': 'aborted',
  'message': 'Tool execution interrupted',
};
const _missingHostedResult = {
  'type': 'tool.result-missing',
  'message': 'Provider did not return a tool result',
};
const _unexpectedTool = {
  'type': 'unknown',
  'message': 'Unexpected local tool failure',
};

sealed class _StepResult {
  const _StepResult();
}

final class _StepComplete extends _StepResult {
  const _StepComplete(this.continueTurn);
  final bool continueTurn;
}

final class _StepLength extends _StepResult {
  const _StepLength(this.continueTurn);
  final bool continueTurn;
}

final class _StepRetry extends _StepResult {
  const _StepRetry(this.decision, this.error, {required this.freshAssistant});
  final _RetryDecision decision;
  final _Json error;
  final bool freshAssistant;
}

final class _LocalRun {
  _LocalRun(this.call);
  final SessionToolCall call;
  final cancellation = SessionToolCancellation._();
  late final Future<void> settled;
  bool finished = false;
  ({Object error, StackTrace stack})? publicationFailure;
}

final class _StepAttempt {
  _StepAttempt(this.runner, this.request)
    : writer = _StepWriter(runner, request, runner._clock());

  final OpenCodeSessionRunner runner;
  final SessionRunnerRequest request;
  final _StepWriter writer;
  final _locals = <_LocalRun>[];
  final _fatalTool = Completer<void>();

  Future<_StepResult> run(_SessionRetry policy) async {
    final cancellation = request.cancellation;
    StreamIterator<SessionStreamEvent>? stream;
    Future<void>? providerCleanup;
    Object? streamError;
    ({Object error, StackTrace stack})? publicationFailure;
    final stop = Stream.fromFuture(cancellation.whenInterrupted).listen((_) {
      _stopTools();
      if (stream != null) providerCleanup ??= stream.cancel();
    });
    try {
      try {
        cancellation.check();
        stream = StreamIterator(runner._stream(request));
        while (await stream.moveNext()) {
          cancellation.check();
          if (writer.providerFailed) continue;
          final event = stream.current;
          writer.publish(event);
          if (event is SessionToolCall && !event.providerExecuted) {
            // Called is already committed. Each call owns its own Future,
            // and provider input continues while these execute.
            final local = _LocalRun(event);
            _locals.add(local);
            local.settled = _invoke(local);
          }
        }
      } catch (error, stack) {
        if (error is AppError && error.code == AppErrorCode.storageFailed) {
          publicationFailure = (error: error, stack: stack);
          _stopTools();
        } else {
          streamError = error;
        }
      } finally {
        try {
          await (providerCleanup ?? stream?.cancel());
        } catch (error) {
          streamError ??= error;
        }
        try {
          writer.flush();
          if (writer.started) writer.record(SessionEventKind.stepStreamed);
        } catch (error, stack) {
          publicationFailure ??= (error: error, stack: stack);
          _stopTools();
        }
      }
      var stoppedSiblings = false;
      if (_locals.isNotEmpty) {
        final all = Future.wait<void>([
          for (final local in _locals) local.settled,
        ]);
        await Future.any<void>([all.then((_) {}), _fatalTool.future]);
        if (_fatalTool.isCompleted && _locals.any((local) => !local.finished)) {
          stoppedSiblings = true;
          _stopTools();
        }
        // Dropped provider connections do not undo a running local call.
        // Always wait for its real side effects and cleanup before retrying.
        await all;
      }
      publicationFailure ??= _locals
          .map((local) => local.publicationFailure)
          .whereType<({Object error, StackTrace stack})>()
          .firstOrNull;
      if (publicationFailure case final failure?) {
        Error.throwWithStackTrace(failure.error, failure.stack);
      }

      if (cancellation.reason != null) {
        writer.failUnsettled(_toolInterrupted);
        writer.failAssistant(_stepInterrupted);
        writer.settle();
        cancellation.check();
      }

      final providerError = switch (streamError) {
        final SessionModelStreamException error => error,
        _ when writer.finish?.reason == 'unknown' =>
          const SessionModelStreamException(
            kind: SessionModelErrorKind.interrupted,
            message:
                'The provider response ended with an unknown finish reason.',
          ),
        _ => null,
      };

      final _Json? error =
          writer.failure ??
          providerError?.error ??
          switch (streamError) {
            final _StreamViolation defect => {
              'type': 'unknown',
              'message': defect.message,
            },
            null => null,
            _ => {
              'type': 'unknown',
              'message': 'The model stream failed unexpectedly',
            },
          };
      final retry = writer.providerFailed || providerError == null
          ? null
          : policy.decide(providerError, started: writer.outputStarted);
      if (retry != null && !writer.outputStarted && error != null) {
        writer.start();
        return _StepRetry(retry, error, freshAssistant: false);
      }
      if (error != null) writer.failAssistant(error);
      if (stoppedSiblings) {
        writer.failUnsettled(_toolInterrupted);
        writer.failAssistant(_stepInterrupted);
      } else if (writer.providerFailed) {
        writer.failUnsettled(_toolInterrupted);
      }
      if (!writer.providerFailed && (error != null || streamError == null)) {
        final missing = writer.failUnsettled(
          _missingHostedResult,
          hostedOnly: true,
        );
        if (missing && error == null && writer.finish == null) {
          writer.failAssistant(_missingHostedResult);
        }
        writer.failIncomplete();
      }
      writer.settle();

      if (retry != null && error != null && !stoppedSiblings) {
        return _StepRetry(retry, error, freshAssistant: true);
      }
      if (writer.failure case final failure?) throw SessionRunFailure(failure);
      final continueTurn = !request.toolsDisabled && writer.needsContinuation;
      return writer.finish?.reason == 'length'
          ? _StepLength(continueTurn)
          : _StepComplete(continueTurn);
    } finally {
      await stop.cancel();
    }
  }

  void _stopTools() {
    for (final local in _locals) {
      if (!local.finished) local.cancellation._cancel();
    }
  }

  Future<void> _invoke(_LocalRun local) async {
    final call = local.call;
    try {
      if (request.toolsDisabled) {
        writer.failTool(call.id, const {
          'type': 'tool.execution',
          'message': 'Tools are disabled after the maximum agent steps',
        });
        return;
      }
      final SessionLocalToolResult result;
      try {
        result = await runner._executeTool((
          sessionId: request.sessionId,
          assistantMessageId: request.assistantMessageId,
          call: call,
          cancellation: local.cancellation,
          progress: (metadata) => writer.progress(call.id, metadata),
        ));
      } on _LocalToolCancelled {
        writer.failTool(call.id, _toolInterrupted);
        return;
      } on SessionRunInterrupted {
        writer.failTool(call.id, _toolInterrupted);
        return;
      } catch (_) {
        if (!_fatalTool.isCompleted) _fatalTool.complete();
        writer.failTool(call.id, _unexpectedTool);
        return;
      }
      writer.completeLocal(call.id, result);
    } catch (error, stack) {
      // A projector write failure is not a successful/failed tool result.
      // Wait owned peers out, then report the actual publication failure.
      local.publicationFailure = (error: error, stack: stack);
      if (!_fatalTool.isCompleted) _fatalTool.complete();
    } finally {
      local.finished = true;
    }
  }
}
