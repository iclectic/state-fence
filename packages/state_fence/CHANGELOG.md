# Changelog

All notable changes to `state_fence` are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## Unreleased

### Changed

- `GuardedOperation.dispose` resolves every in-flight invocation straight away with the disposed `OperationFailure`, under every policy. Previously only `restartable` and queued `sequential` runs did so, and other runs waited for their action to settle.
- A `latestWins` invocation that is superseded while it waits to retry resolves as `OperationIgnoredAsStale` straight away. Previously it kept waiting and could still time out.

### Fixed

- A `latestWins` invocation no longer keeps retrying after a newer run has superseded it.
- An invocation whose action never settles no longer leaves its `run` future unresolved after `dispose`, even when a `timeout` is configured.
- Timeout and retry timers are cancelled as soon as their invocation completes or the operation is disposed.

## 0.1.0

### Added

- `StateFence<S>` with typed transition contracts and `allow<F, T>()` rule syntax.
- `TransitionResult<S>` sealed hierarchy: `TransitionAccepted<S>` and `TransitionRejected<S>`.
- `StateFenceViolation` sealed hierarchy: `TransitionViolation`, `OperationTimeoutViolation`, `StuckStateViolation` and `UseAfterDisposeViolation`, each with source, timestamp, operation, safe metadata, stack trace and reason.
- `StateFenceReporter` interface and `DevNullReporter` default. Throwing reporters enable strict mode at synchronous call sites; timeline events are always recorded before the reporter is invoked.
- `GuardedOperation<T>` with `OperationPolicy.latestWins`, `OperationPolicy.firstWins`, `OperationPolicy.restartable`, `OperationPolicy.sequential` and `OperationPolicy.parallel`. `latestWins` and `firstWins` keep their existing behaviour.
- Optional `RetryPolicy` on `GuardedOperation`. It reruns the action after a thrown failure, with scheduler-driven backoff. It does not retry timeouts, stale results or duplicates, and it is not a data client.
- `OperationOutcome<T>` sealed hierarchy: `OperationSuccess`, `OperationFailure`, `OperationIgnoredAsStale`, `OperationIgnoredAsDuplicate` and `OperationTimedOut`.
- Timeouts resolve the `run` future with `OperationTimedOut` as soon as they fire, so callers are never left waiting on a stuck operation. Late results are discarded. Under `firstWins`, a timed-out invocation no longer blocks a retry.
- Stuck-state detection on `StateFence` via `stuckStateTimeouts`, reporting `StuckStateViolation` and recording `StateStuckEvent` when a transitional state exceeds its declared maximum duration.
- `StateFence.wouldAllow` and `StateFence.canTransitionTo` for querying rules without transitioning.
- `Disposable` interface implemented by `StateFence` and `GuardedOperation` for uniform lifecycle ownership.
- `OperationToken` and `OperationTokenGenerator` for injectable invocation identity.
- `FenceClock`, `RealFenceClock` and `FenceSchedulerClock` for deterministic time. Both `StateFence` and `GuardedOperation` accept a `clock`, defaulting to the supplied `scheduler` when one is given.
- `FenceScheduler`, `RealFenceScheduler` and `FakeFenceScheduler` for deterministic timeouts. `FakeFenceScheduler.elapse` fires timers in chronological order even when a callback schedules or cancels further timers, and never moves its clock backwards.
- `FenceEvent` sealed hierarchy with ten event types for transition, operation and stuck-state diagnostics.
- `Timeline` bounded ring buffer with configurable capacity, dropped count and filtering by source or event type.
- `MetadataRedactor` with default sensitive key redaction, custom callback support and recursive redaction. A sensitive key redacts its entire subtree, including nested maps and lists. Redaction is total: maps with non-`String` keys are stringified, non-`List` iterables are converted to lists, and recursion is bounded by `maxDepth` so cyclic or pathologically nested metadata is truncated rather than crashing or hanging.
- `exportTimelineJson` producing an envelope with `droppedCount` and redacted `events`. Metadata values that JSON cannot represent natively, such as `DateTime`, are encoded with `toString` so a diagnostic export never throws.
- `ErrorDescriber` on `GuardedOperation`. The default, `describeErrorRuntimeType`, records only the error's runtime type. `describeErrorMessage` opts in to the full message. `exportTimelineJson` writes that description and does not call `toString` on the thrown error, so a secret in an exception message cannot leak by default. The `OperationFailure` returned to the caller still carries the error object.
- `StateFence.dispose()` and `GuardedOperation.dispose()` with `UseAfterDisposeViolation` reporting.
- Unit tests covering transitions, race conditions, timeouts, retry-after-timeout, disposal, stuck states, ring-buffer overflow, subtree redaction and throwing reporters.
- Console example that applies guarded outcomes through `StateFence.transition`, prints a rejected transition, and prints a stuck-state event. Stale and duplicate outcomes leave the UI variable unchanged.
