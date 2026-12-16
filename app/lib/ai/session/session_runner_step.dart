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

final class _StepCompacted extends _StepResult {
  const _StepCompacted();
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
  _Json? terminalError;
  ({Object error, StackTrace stack})? publicationFailure;
}

final class _StepAttempt {
  _StepAttempt(this.runner, this.executeTool, this.request)
    : writer = _StepWriter(runner, request, runner._clock());

  final OpenCodeSessionRunner runner;
  final SessionToolExecutor? executeTool;
  final SessionRunnerRequest request;
  final _StepWriter writer;
  final _locals = <_LocalRun>[];
  bool _toolAborted = false;
  bool _toolDeclined = false;
  bool _workspaceReloaded = false;
  bool _adapterDefect = false;
  bool _joiningTools = false;
  bool _localPublicationFailed = false;

  Future<_StepResult> run(
    _SessionRetry policy, {
    Future<bool> Function(SessionModelErrorKind cause)? recoverOverflow,
  }) async {
    final cancellation = request.cancellation;
    StreamIterator<SessionStreamEvent>? stream;
    Future<void>? providerCleanup;
    Object? streamError;
    ({Object error, StackTrace stack})? publicationFailure;
    final stop = Stream.fromFuture(cancellation.whenInterrupted)
        .listen((reason) {
          _stopTools(graceful: reason == SessionInterruptionReason.user);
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
          if (event is SessionToolCall &&
              !event.providerExecuted &&
              !_toolAborted &&
              !_localPublicationFailed) {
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
      // Upstream drains the provider before joining this tool batch. Either
      // exit may have happened during streaming, or arise while joining.
      _joiningTools = true;
      if (_adapterDefect || _toolDeclined || _workspaceReloaded) _stopTools();
      // A dropped provider does not undo a local call. The sole exception
      // to waiting for its result is a hard-close acknowledgement that proves
      // the adapter can no longer perform any effects.
      await Future.wait<void>([for (final local in _locals) local.settled]);
      publicationFailure ??= _locals
          .map((local) => local.publicationFailure)
          .whereType<({Object error, StackTrace stack})>()
          .firstOrNull;
      if (publicationFailure case final failure?) {
        Error.throwWithStackTrace(failure.error, failure.stack);
      }

      if (cancellation.reason != null) {
        _publishLocalTerminals();
        writer.failUnsettled(_toolInterrupted);
        writer.failAssistant(_stepInterrupted);
        writer.settle();
        cancellation.check();
      }

      // step.ts:258–271: recover before publishing a failed assistant, and
      // only when no output has started. The summary builder needs to know
      // whether the rejection was for bytes or tokens. In either case a
      // dispatched local tool must never be repeated here.
      if (!writer.outputStarted &&
          streamError is SessionModelStreamException &&
          (streamError.kind == SessionModelErrorKind.contextOverflow ||
              streamError.kind == SessionModelErrorKind.payloadTooLarge) &&
          recoverOverflow != null &&
          await recoverOverflow(streamError.kind)) {
        cancellation.check();
        return const _StepCompacted();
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
      if (retry != null &&
          !_toolAborted &&
          !_toolDeclined &&
          !_workspaceReloaded &&
          !writer.outputStarted &&
          error != null) {
        writer.start();
        return _StepRetry(retry, error, freshAssistant: false);
      }
      if (error != null) writer.failAssistant(error);
      _publishLocalTerminals();
      if (_toolAborted || _toolDeclined || _workspaceReloaded) {
        writer.failUnsettled(_toolInterrupted);
        writer.failAssistant(_stepInterrupted);
      } else if (_adapterDefect) {
        writer.failUnsettled(_unexpectedTool);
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

      // step.ts:408–424 checks the stream's actual exit, not the error
      // projected from a normal finish frame. On a clean stream exit a
      // workspace handoff takes priority over a recorded in-step decline.
      if (streamError == null) {
        if (_workspaceReloaded) return const _StepComplete(true);
        if (_toolDeclined) {
          throw const SessionRunInterrupted(SessionInterruptionReason.user);
        }
      }
      if (retry != null &&
          error != null &&
          !_toolAborted &&
          !_toolDeclined &&
          !_workspaceReloaded) {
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

  void _stopTools({bool graceful = false, _LocalRun? except}) {
    for (final local in _locals) {
      if (local != except && !local.finished) {
        local.cancellation._cancel(graceful: graceful);
      }
    }
  }

  void _publishLocalTerminals() {
    // Permission replies may arrive in a different order from calls. The
    // durable abnormal terminals use call order after the provider and tools
    // have settled; a batch interrupt is classified before the defect fallback.
    for (final local in _locals) {
      if (local.terminalError case final error?) {
        writer.failTool(local.call.id, error);
      }
    }
  }

  void _interruptTool(_LocalRun local, {_Json? error}) {
    local.terminalError = error;
    if (!_toolAborted && request.cancellation.reason == null) {
      _toolAborted = true;
      _stopTools(except: local);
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
      final execute = executeTool;
      if (execute == null) {
        writer.failTool(call.id, {
          'type': 'tool.execution',
          'message':
              'No tool named "${call.name}" is currently available. '
              'Please use a tool from the available tool list.',
        });
        return;
      }
      final cancellation = local.cancellation;
      final SessionLocalToolResult? result;
      try {
        final running = Future<SessionLocalToolResult>.sync(
          () => execute((
            sessionId: request.sessionId,
            assistantMessageId: request.assistantMessageId,
            call: call,
            cancellation: cancellation,
            progress: (metadata) {
              if (!local.finished && !cancellation._forceRequested) {
                writer.progress(call.id, metadata);
              }
            },
          )),
        );
        result = await Future.any<SessionLocalToolResult?>([
          running,
          cancellation._quiescent.future.then((_) => null),
        ]);
      } on SessionToolDeclined {
        _toolDeclined = true;
        local.terminalError = const {
          'type': 'aborted',
          'message': 'The user declined this tool call',
        };
        if (_joiningTools) _stopTools(except: local);
        return;
      } on SessionToolPermissionCancelled {
        _interruptTool(local);
        return;
      } on SessionToolPermissionClosed catch (closed) {
        _interruptTool(
          local,
          error: {'type': 'aborted', 'message': closed.message},
        );
        return;
      } on SessionToolWorkspaceReloaded catch (reload) {
        _workspaceReloaded = true;
        local.terminalError = {'type': 'aborted', 'message': reload.message};
        if (_joiningTools) _stopTools(except: local);
        return;
      } on SessionToolAdapterDefect {
        _adapterDefect = true;
        if (_joiningTools) _stopTools(except: local);
        return;
      } on _LocalToolCancelled {
        _interruptTool(local);
        return;
      } on SessionRunInterrupted {
        _interruptTool(local);
        return;
      } catch (_) {
        if (cancellation._forceRequested) {
          _interruptTool(local);
        } else {
          // Ordinary tool errors settle as tool results, not failed fibers.
          writer.failTool(call.id, _unexpectedTool);
        }
        return;
      }
      if (result == null || cancellation._forceRequested) {
        _interruptTool(local);
      } else {
        writer.completeLocal(call.id, result);
      }
    } catch (error, stack) {
      // A projector write failure is not a successful/failed tool result.
      // Wait owned peers out, then report the actual publication failure.
      local.publicationFailure = (error: error, stack: stack);
      _localPublicationFailed = true;
      _stopTools(except: local);
    } finally {
      local.finished = true;
      local.cancellation._finish();
    }
  }
}
