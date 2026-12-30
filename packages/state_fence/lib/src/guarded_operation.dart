import 'dart:async';

import 'disposable.dart';
import 'error_describer.dart';
import 'fence_clock.dart';
import 'fence_event.dart';
import 'fence_scheduler.dart';
import 'operation_outcome.dart';
import 'operation_policy.dart';
import 'operation_token.dart';
import 'reporter.dart';
import 'retry_policy.dart';
import 'timeline.dart';
import 'violation.dart';

/// Guards an asynchronous operation against stale results, duplicate
/// invocations and timeouts.
///
/// Supports [OperationPolicy.latestWins], [OperationPolicy.firstWins],
/// [OperationPolicy.restartable], [OperationPolicy.sequential] and
/// [OperationPolicy.parallel]. Each call to [run] returns an
/// [OperationOutcome] describing whether its result was accepted, ignored
/// or timed out.
///
/// When a [timeout] is configured, the [run] future resolves with an
/// [OperationTimedOut] outcome as soon as the timeout fires. Callers are
/// never left waiting on a stuck operation. If the underlying action
/// completes after the timeout, its result is discarded. [dispose] resolves
/// pending invocations in the same way.
///
/// [retry], when set, reruns the action after a failure. It does not retry
/// timeouts, stale results or duplicates, and it does not turn the operation
/// into a data client. An invocation that is superseded, timed out or disposed
/// makes no further attempts.
///
/// A failure recorded on the timeline uses [errorDescriber]. The default,
/// [describeErrorRuntimeType], stores only the error's runtime type. The
/// [OperationFailure] returned to the caller still carries the error object.
/// [exportTimelineJson] writes the describer's text and does not call
/// [Object.toString] on the thrown error.
class GuardedOperation<T> implements Disposable {
  /// The name of this operation, used in violations and diagnostics.
  final String name;

  /// The concurrency policy governing overlapping invocations.
  final OperationPolicy policy;

  /// An optional timeout applied to each invocation. Null disables timeouts.
  final Duration? timeout;

  /// Optional reruns after a thrown failure. Null disables retries.
  final RetryPolicy? retry;

  final OperationTokenGenerator _tokenGenerator;
  final StateFenceReporter _reporter;
  final FenceScheduler _scheduler;
  final FenceClock _clock;
  final Timeline? _timeline;
  final ErrorDescriber _describeError;

  /// The newest run under `latestWins` and `restartable`, while it is pending.
  _Invocation<T>? _latest;

  /// The newest `latestWins` token. It outlives [_latest] so that an older run
  /// settling later is still recognised as stale.
  OperationToken? _latestToken;
  OperationToken? _inFlight;

  /// Started invocations whose outcome is still pending.
  final Set<_Invocation<T>> _active = {};
  final List<_Invocation<T>> _queue = [];
  OperationToken? _sequentialActive;
  bool _disposed = false;

  /// Creates a guarded operation.
  ///
  /// [tokenGenerator] controls invocation identity and is injectable for tests.
  /// [reporter] receives timeout and post-dispose violations. [scheduler]
  /// drives timeouts and retry delays, and is injectable for tests. [clock]
  /// controls timestamps;
  /// when omitted it follows [scheduler] if one was supplied, so a fake
  /// scheduler yields consistent timestamps without extra wiring. [timeline],
  /// when supplied, records bounded diagnostic events. [errorDescriber]
  /// turns a thrown error into the text stored on the timeline. It defaults
  /// to [describeErrorRuntimeType], which omits the exception message. Pass
  /// [describeErrorMessage] to opt in to the full message.
  GuardedOperation({
    required this.name,
    required this.policy,
    this.timeout,
    this.retry,
    OperationTokenGenerator? tokenGenerator,
    StateFenceReporter? reporter,
    FenceScheduler? scheduler,
    FenceClock? clock,
    Timeline? timeline,
    ErrorDescriber? errorDescriber,
  })  : _tokenGenerator = tokenGenerator ?? MonotonicTokenGenerator(),
        _reporter = reporter ?? const DevNullReporter(),
        _scheduler = scheduler ?? const RealFenceScheduler(),
        _clock = clock ??
            (scheduler != null
                ? FenceSchedulerClock(scheduler)
                : const RealFenceClock()),
        _timeline = timeline,
        _describeError = errorDescriber ?? describeErrorRuntimeType;

  /// Whether this operation has been disposed.
  @override
  bool get isDisposed => _disposed;

  /// Runs [action] under this operation's policy.
  ///
  /// The returned future resolves once the invocation has completed, been
  /// ignored or timed out. The outcome's [OperationOutcome.token] identifies
  /// the invocation regardless of which branch was taken.
  Future<OperationOutcome<T>> run(Future<T> Function() action) {
    if (_disposed) {
      return Future.value(_disposedOutcome());
    }

    final token = _tokenGenerator.next();
    switch (policy) {
      case OperationPolicy.sequential:
        return _enqueueSequential(token, action);
      case OperationPolicy.latestWins:
        _recordStarted(token);
        return _runLatestWins(token, action);
      case OperationPolicy.firstWins:
        return _runFirstWins(token, action);
      case OperationPolicy.restartable:
        _recordStarted(token);
        return _runRestartable(token, action);
      case OperationPolicy.parallel:
        _recordStarted(token);
        return _runParallel(token, action);
    }
  }

  Future<OperationOutcome<T>> _runLatestWins(
    OperationToken token,
    Future<T> Function() action,
  ) {
    final previous = _latest;
    final invocation = _Invocation<T>(token, action);
    _latest = invocation;
    _latestToken = token;
    // A superseded run that is waiting to retry has no attempt in flight, so
    // it settles as stale now instead of holding its timer until the delay.
    previous?.endBackoff();
    _start(invocation);
    return invocation.completer.future;
  }

  Future<OperationOutcome<T>> _runRestartable(
    OperationToken token,
    Future<T> Function() action,
  ) {
    final previous = _latest;
    if (previous != null) {
      _recordStale(previous.token, token);
      _complete(previous, OperationIgnoredAsStale<T>(previous.token, token));
    }
    final invocation = _Invocation<T>(token, action);
    _latest = invocation;
    _start(invocation);
    return invocation.completer.future;
  }

  Future<OperationOutcome<T>> _enqueueSequential(
    OperationToken token,
    Future<T> Function() action,
  ) {
    final invocation = _Invocation<T>(token, action);
    _queue.add(invocation);
    _drainSequential();
    return invocation.completer.future;
  }

  void _drainSequential() {
    if (_disposed || _sequentialActive != null || _queue.isEmpty) return;
    final invocation = _queue.removeAt(0);
    _sequentialActive = invocation.token;
    _recordStarted(invocation.token);
    _start(invocation);
  }

  Future<OperationOutcome<T>> _runParallel(
    OperationToken token,
    Future<T> Function() action,
  ) {
    final invocation = _Invocation<T>(token, action);
    _start(invocation);
    return invocation.completer.future;
  }

  Future<OperationOutcome<T>> _runFirstWins(
    OperationToken token,
    Future<T> Function() action,
  ) {
    final existing = _inFlight;
    if (existing != null) {
      _timeline?.add(
        OperationIgnoredAsDuplicateEvent(
          source: name,
          timestamp: _clock.now(),
          token: token,
          blockedBy: existing,
        ),
      );
      return Future.value(OperationIgnoredAsDuplicate<T>(token, existing));
    }
    _inFlight = token;
    _recordStarted(token);
    final invocation = _Invocation<T>(token, action);
    _start(invocation);
    return invocation.completer.future;
  }

  /// Starts [invocation] and completes it when its action settles, unless a
  /// timeout, a newer run or [dispose] completed it first.
  void _start(_Invocation<T> invocation) {
    _active.add(invocation);
    invocation.timeoutTimer = _startTimeout(invocation);
    // A scheduler may fire the timeout synchronously.
    if (invocation.isCompleted) return;
    _invokeWithRetry(invocation).then((result) {
      if (invocation.isCompleted) return;
      if (_isSuperseded(invocation)) {
        final latest = _latestToken!;
        _recordStale(invocation.token, latest);
        _complete(
          invocation,
          OperationIgnoredAsStale<T>(invocation.token, latest),
        );
        return;
      }
      _complete(invocation, _settle(invocation.token, result));
    });
  }

  /// Whether a newer `latestWins` run has replaced [invocation].
  ///
  /// `restartable` completes the previous run directly, so it never reaches
  /// this state.
  bool _isSuperseded(_Invocation<T> invocation) =>
      policy == OperationPolicy.latestWins && _latestToken != invocation.token;

  /// Resolves [invocation] with [outcome] and releases everything it holds:
  /// its timers and its claim on the policy.
  ///
  /// Does nothing when [invocation] is already complete. Building [outcome]
  /// can call an [ErrorDescriber], which may itself call [dispose].
  void _complete(_Invocation<T> invocation, OperationOutcome<T> outcome) {
    if (invocation.isCompleted) return;
    _active.remove(invocation);
    if (identical(_latest, invocation)) _latest = null;
    invocation.timeoutTimer?.cancel();
    // Complete before waking the retry loop or starting queued work, both of
    // which check whether this invocation is finished.
    invocation.completer.complete(outcome);
    invocation.endBackoff();
    if (_inFlight == invocation.token) _inFlight = null;
    if (_sequentialActive == invocation.token) {
      _sequentialActive = null;
      _drainSequential();
    }
  }

  Future<_ActionResult<T>> _invokeWithRetry(_Invocation<T> invocation) async {
    final policy = retry;
    var attempts = 0;
    while (true) {
      attempts++;
      final result = await _invoke(invocation.action);
      if (result.isSuccess || _isAbandoned(invocation)) return result;
      final canRetry = policy != null && attempts < policy.maxAttempts;
      if (!canRetry) return result;
      _timeline?.add(
        OperationFailedEvent(
          source: name,
          timestamp: _clock.now(),
          token: invocation.token,
          errorDescription: _descriptionOf(result),
        ),
      );
      if (_isAbandoned(invocation)) return result;
      await _backOff(invocation, policy.delayAfter(attempts));
      if (_isAbandoned(invocation)) return result;
    }
  }

  /// Whether another attempt of [invocation] could no longer be accepted.
  bool _isAbandoned(_Invocation<T> invocation) =>
      invocation.isCompleted || _isSuperseded(invocation);

  /// Waits for [duration], or until [_Invocation.endBackoff] is called.
  Future<void> _backOff(_Invocation<T> invocation, Duration duration) {
    final completer = Completer<void>();
    invocation.backoff = completer;
    invocation.backoffTimer = _scheduler.timer(duration, invocation.endBackoff);
    return completer.future;
  }

  void _recordStarted(OperationToken token) {
    _timeline?.add(
      OperationStartedEvent(
        source: name,
        timestamp: _clock.now(),
        token: token,
      ),
    );
  }

  /// Runs [action], capturing synchronous and asynchronous errors uniformly.
  Future<_ActionResult<T>> _invoke(Future<T> Function() action) async {
    try {
      final value = await action();
      return _ActionResult<T>.success(value);
    } catch (error, stackTrace) {
      return _ActionResult<T>.failure(error, stackTrace);
    }
  }

  /// Converts a settled action result into an accepted outcome, recording
  /// the corresponding timeline event.
  OperationOutcome<T> _settle(OperationToken token, _ActionResult<T> result) {
    if (result.isSuccess) {
      _timeline?.add(
        OperationSucceededEvent(
          source: name,
          timestamp: _clock.now(),
          token: token,
        ),
      );
      return OperationSuccess<T>(token, result.value as T);
    }
    _timeline?.add(
      OperationFailedEvent(
        source: name,
        timestamp: _clock.now(),
        token: token,
        errorDescription: _descriptionOf(result),
      ),
    );
    return OperationFailure<T>(token, result.error!, result.stackTrace!);
  }

  String _descriptionOf(_ActionResult<T> result) {
    final Object error = result.error!;
    final StackTrace stackTrace = result.stackTrace!;
    return _describeError(error, stackTrace);
  }

  void _recordStale(OperationToken token, OperationToken supersededBy) {
    _timeline?.add(
      OperationIgnoredAsStaleEvent(
        source: name,
        timestamp: _clock.now(),
        token: token,
        supersededBy: supersededBy,
      ),
    );
  }

  FenceTimerHandle? _startTimeout(_Invocation<T> invocation) {
    final duration = timeout;
    if (duration == null) return null;
    final token = invocation.token;
    return _scheduler.timer(duration, () {
      if (invocation.isCompleted) return;
      _timeline?.add(
        OperationTimedOutEvent(
          source: name,
          timestamp: _clock.now(),
          token: token,
        ),
      );
      // Complete the outcome before reporting so a throwing reporter can
      // never leave the run future unresolved.
      _complete(invocation, OperationTimedOut<T>(token, duration));
      _safeReport(
        OperationTimeoutViolation(
          source: name,
          timestamp: _clock.now(),
          operation: name,
          token: token,
          timeout: duration,
          reason: 'Operation "$name" timed out after $duration.',
        ),
      );
    });
  }

  OperationOutcome<T> _disposedOutcome({OperationToken? token}) {
    final effectiveToken = token ?? const OperationToken(-1);
    final now = _clock.now();
    _safeReport(
      UseAfterDisposeViolation(
        source: name,
        timestamp: now,
        operation: name,
        reason: 'Operation "$name" was used after dispose.',
      ),
    );
    return OperationFailure<T>(
      effectiveToken,
      StateError('GuardedOperation "$name" has been disposed.'),
      StackTrace.current,
    );
  }

  /// Releases resources held by this operation.
  ///
  /// Pending timeout and retry timers are cancelled. Every in-flight or
  /// queued invocation resolves straight away with an [OperationFailure]
  /// describing the disposed state, and reports a [UseAfterDisposeViolation]
  /// through the reporter. The underlying actions are not cancelled; their
  /// late results are discarded.
  ///
  /// Subsequent calls to [run] return the same failure and report the same
  /// violation.
  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final unfinished = [..._active, ..._queue];
    _queue.clear();
    // Cancel every timer before reporting, so a reporter that advances the
    // scheduler cannot time out an invocation that is being disposed.
    for (final invocation in unfinished) {
      invocation.timeoutTimer?.cancel();
      invocation.endBackoff();
    }
    for (final invocation in unfinished) {
      _complete(invocation, _disposedOutcome(token: invocation.token));
    }
    _timeline?.add(OwnerDisposedEvent(source: name, timestamp: _clock.now()));
  }

  void _safeReport(StateFenceViolation violation) {
    try {
      _reporter.report(violation);
    } catch (_) {
      // Reporter failures are isolated so timeline recording is not lost.
    }
  }
}

/// One accepted call to [GuardedOperation.run] and the resources it holds.
class _Invocation<T> {
  _Invocation(this.token, this.action);

  final OperationToken token;
  final Future<T> Function() action;
  final Completer<OperationOutcome<T>> completer = Completer();
  FenceTimerHandle? timeoutTimer;
  FenceTimerHandle? backoffTimer;
  Completer<void>? backoff;

  bool get isCompleted => completer.isCompleted;

  /// Cancels a pending retry delay and lets the retry loop continue.
  void endBackoff() {
    backoffTimer?.cancel();
    backoffTimer = null;
    final waiting = backoff;
    backoff = null;
    waiting?.complete();
  }
}

/// The settled result of an action: either a value or an error.
final class _ActionResult<T> {
  final T? value;
  final Object? error;
  final StackTrace? stackTrace;
  final bool isSuccess;

  _ActionResult.success(this.value)
      : error = null,
        stackTrace = null,
        isSuccess = true;

  _ActionResult.failure(this.error, this.stackTrace)
      : value = null,
        isSuccess = false;
}
