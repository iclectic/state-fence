import 'dart:async';

/// A timer abstraction used by [GuardedOperation] to enforce timeouts.
///
/// The default [RealFenceScheduler] uses [Timer] and [DateTime.now]. Tests
/// provide a fake implementation that can advance time deterministically.
abstract interface class FenceScheduler {
  /// The current time according to this scheduler.
  DateTime now();

  /// Starts a timer that calls [callback] after [duration].
  ///
  /// Returns a [FenceTimerHandle] that can be used to cancel the timer.
  FenceTimerHandle timer(Duration duration, void Function() callback);
}

/// A handle to a scheduled timer that can be cancelled.
abstract interface class FenceTimerHandle {
  /// Cancels the timer. Safe to call multiple times.
  void cancel();
}

/// A [FenceScheduler] backed by real wall-clock time and [Timer].
final class RealFenceScheduler implements FenceScheduler {
  /// Creates a real scheduler.
  const RealFenceScheduler();

  @override
  DateTime now() => DateTime.now();

  @override
  FenceTimerHandle timer(Duration duration, void Function() callback) =>
      _RealTimerHandle(Timer(duration, callback));
}

final class _RealTimerHandle implements FenceTimerHandle {
  final Timer _timer;
  bool _cancelled = false;

  _RealTimerHandle(this._timer);

  @override
  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _timer.cancel();
  }
}

/// A deterministic [FenceScheduler] for tests.
///
/// Time does not advance automatically. Call [elapse] to move the clock
/// forward and fire any timers whose duration has elapsed, in chronological
/// order.
class FakeFenceScheduler implements FenceScheduler {
  DateTime _now;
  final List<_PendingTimer> _timers = [];
  int _nextSequence = 0;

  /// Creates a fake scheduler starting at [initialTime].
  FakeFenceScheduler({DateTime? initialTime})
      : _now = initialTime ?? DateTime(2026, 1, 1);

  @override
  DateTime now() => _now;

  @override
  FenceTimerHandle timer(Duration duration, void Function() callback) {
    final pending =
        _PendingTimer(_now.add(duration), _nextSequence++, callback);
    _timers.add(pending);
    return pending;
  }

  /// Advances the clock by [duration] and fires any timers that have elapsed.
  ///
  /// Timers fire in chronological order, and timers due at the same instant
  /// fire in the order they were created. A callback may schedule further
  /// timers or cancel pending ones, and any new timer that falls within the
  /// same window fires in its correct position rather than last.
  void elapse(Duration duration) {
    final target = _now.add(duration);
    // Re-sort on every iteration because a callback may have scheduled a new
    // timer that should fire before timers already in the queue.
    while (true) {
      _timers.removeWhere((timer) => timer.isCancelled);
      _timers.sort(_byDueTime);
      if (_timers.isEmpty || _timers.first.fireAt.isAfter(target)) break;
      final next = _timers.removeAt(0);
      // A timer scheduled in the past by a re-entrant callback must not move
      // the clock backwards.
      if (next.fireAt.isAfter(_now)) _now = next.fireAt;
      next.callback();
    }
    if (target.isAfter(_now)) _now = target;
  }

  /// [List.sort] is not stable, so ties need an explicit order.
  static int _byDueTime(_PendingTimer a, _PendingTimer b) {
    final byTime = a.fireAt.compareTo(b.fireAt);
    return byTime != 0 ? byTime : a.sequence.compareTo(b.sequence);
  }

  /// Whether any timers are currently pending and not cancelled.
  bool get hasPendingTimers => _timers.any((timer) => !timer.isCancelled);
}

final class _PendingTimer implements FenceTimerHandle {
  final DateTime fireAt;
  final int sequence;
  final void Function() callback;
  bool _cancelled = false;

  _PendingTimer(this.fireAt, this.sequence, this.callback);

  bool get isCancelled => _cancelled;

  @override
  void cancel() => _cancelled = true;
}
