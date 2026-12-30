import 'dart:async';

import 'package:state_fence/state_fence.dart';
import 'package:test/test.dart';

Future<void> _flush() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

void main() {
  late FakeFenceScheduler scheduler;
  late Timeline timeline;
  late _CollectingReporter reporter;

  setUp(() {
    scheduler = FakeFenceScheduler();
    timeline = Timeline();
    reporter = _CollectingReporter();
  });

  GuardedOperation<int> build(
    OperationPolicy policy, {
    Duration? timeout,
    RetryPolicy? retry,
  }) =>
      GuardedOperation<int>(
        name: 'op',
        policy: policy,
        timeout: timeout,
        retry: retry,
        scheduler: scheduler,
        timeline: timeline,
        reporter: reporter,
      );

  Future<void> elapseRetries() async {
    for (var i = 0; i < 6; i++) {
      scheduler.elapse(const Duration(seconds: 30));
      await _flush();
    }
  }

  group('superseded retries', () {
    test('latestWins stops retrying during backoff', () async {
      final op = build(
        OperationPolicy.latestWins,
        retry: const RetryPolicy(maxAttempts: 5),
      );
      var attempts = 0;
      final older = op.run(() async {
        attempts++;
        throw StateError('offline');
      });
      await _flush();
      expect(scheduler.hasPendingTimers, isTrue);

      final newer = op.run(() async => 2);

      // The older run resolves without the retry delay having to elapse.
      final stale = await older as OperationIgnoredAsStale<int>;
      final accepted = await newer as OperationSuccess<int>;
      expect(stale.supersededBy, accepted.token);
      expect(scheduler.hasPendingTimers, isFalse);
      await elapseRetries();
      expect(attempts, 1);
    });

    test('latestWins does not retry an attempt that fails once superseded',
        () async {
      final op = build(
        OperationPolicy.latestWins,
        retry: const RetryPolicy(maxAttempts: 5),
      );
      final gate = Completer<int>();
      var attempts = 0;
      final older = op.run(() {
        attempts++;
        return gate.future;
      });
      final newer = op.run(() async => 2);
      expect(await newer, isA<OperationSuccess<int>>());

      gate.completeError(StateError('offline'));

      expect(await older, isA<OperationIgnoredAsStale<int>>());
      await elapseRetries();
      expect(attempts, 1);
    });

    test('restartable cancels the pending retry timer', () async {
      final op = build(
        OperationPolicy.restartable,
        retry: const RetryPolicy(),
      );
      final older = op.run(() async => throw StateError('offline'));
      await _flush();

      final newer = op.run(() async => 2);

      expect(await older, isA<OperationIgnoredAsStale<int>>());
      expect(await newer, isA<OperationSuccess<int>>());
      expect(scheduler.hasPendingTimers, isFalse);
    });
  });

  for (final policy in OperationPolicy.values) {
    group('$policy', () {
      test('a timeout during backoff ends the retries', () async {
        final op = build(
          policy,
          timeout: const Duration(seconds: 1),
          retry: const RetryPolicy(initialDelay: Duration(seconds: 10)),
        );
        var attempts = 0;
        final future = op.run(() async {
          attempts++;
          throw StateError('offline');
        });
        await _flush();

        scheduler.elapse(const Duration(seconds: 1));

        expect(await future, isA<OperationTimedOut<int>>());
        expect(scheduler.hasPendingTimers, isFalse);
        await elapseRetries();
        expect(attempts, 1);
      });

      test('dispose resolves a hung action and cancels its timer', () async {
        final op = build(policy, timeout: const Duration(seconds: 1));
        final hung = Completer<int>();
        final future = op.run(() => hung.future);

        op.dispose();

        expect(scheduler.hasPendingTimers, isFalse);
        expect(await future, isA<OperationFailure<int>>());
        expect(
          reporter.violations.single,
          isA<UseAfterDisposeViolation>(),
        );

        // A late result changes nothing.
        final recorded = timeline.length;
        hung.complete(1);
        await _flush();
        expect(timeline.length, recorded);
        expect(reporter.violations, hasLength(1));
      });

      test('dispose during backoff ends the retries', () async {
        final op = build(policy, retry: const RetryPolicy());
        var attempts = 0;
        final future = op.run(() async {
          attempts++;
          throw StateError('offline');
        });
        await _flush();

        op.dispose();

        expect(await future, isA<OperationFailure<int>>());
        expect(scheduler.hasPendingTimers, isFalse);
        await elapseRetries();
        expect(attempts, 1);
      });

      for (final retry in [null, const RetryPolicy()]) {
        test('an error describer may dispose, retry: ${retry != null}',
            () async {
          late final GuardedOperation<int> op;
          op = GuardedOperation<int>(
            name: 'op',
            policy: policy,
            retry: retry,
            scheduler: scheduler,
            timeline: timeline,
            errorDescriber: (error, stackTrace) {
              op.dispose();
              return 'described';
            },
          );

          final future = op.run(() async => throw StateError('offline'));

          expect(await future, isA<OperationFailure<int>>());
          await _flush();
          expect(scheduler.hasPendingTimers, isFalse);
        });
      }

      test('a reporter may advance the scheduler during dispose', () async {
        final op = GuardedOperation<int>(
          name: 'op',
          policy: policy,
          timeout: const Duration(seconds: 1),
          scheduler: scheduler,
          reporter: _ElapsingReporter(scheduler),
        );
        final first = op.run(() => Completer<int>().future);
        final second = op.run(() => Completer<int>().future);

        op.dispose();

        expect(await first, isNot(isA<OperationTimedOut<int>>()));
        expect(await second, isNot(isA<OperationTimedOut<int>>()));
      });

      test('an action may dispose the operation synchronously', () async {
        final op = build(policy, timeout: const Duration(seconds: 1));

        final outcome = await op.run(() async {
          op.dispose();
          return 1;
        });

        expect(outcome, isA<OperationFailure<int>>());
        expect(scheduler.hasPendingTimers, isFalse);
      });
    });
  }

  test('sequential dispose resolves the active and queued runs', () async {
    final op = build(OperationPolicy.sequential);
    var queuedRan = false;
    final active = op.run(() => Completer<int>().future);
    final queued = op.run(() async {
      queuedRan = true;
      return 2;
    });

    op.dispose();

    expect(await active, isA<OperationFailure<int>>());
    expect(await queued, isA<OperationFailure<int>>());
    expect(queuedRan, isFalse);
  });

  test('a queued action may dispose the operation from a timeout', () async {
    final op = build(
      OperationPolicy.sequential,
      timeout: const Duration(seconds: 1),
    );
    final hung = op.run(() => Completer<int>().future);
    final queued = op.run(() async {
      op.dispose();
      return 2;
    });

    scheduler.elapse(const Duration(seconds: 1));

    expect(await hung, isA<OperationTimedOut<int>>());
    expect(await queued, isA<OperationFailure<int>>());
  });

  test('a latestWins run is stale after the newest run has completed',
      () async {
    final op = build(OperationPolicy.latestWins);
    final gate = Completer<int>();
    final older = op.run(() => gate.future);
    final newer = await op.run(() async => 2);

    gate.complete(1);

    final stale = await older as OperationIgnoredAsStale<int>;
    expect(stale.supersededBy, newer.token);
  });
}

class _CollectingReporter implements StateFenceReporter {
  final List<StateFenceViolation> violations = [];

  @override
  void report(StateFenceViolation violation) => violations.add(violation);
}

class _ElapsingReporter implements StateFenceReporter {
  _ElapsingReporter(this.scheduler);

  final FakeFenceScheduler scheduler;

  @override
  void report(StateFenceViolation violation) =>
      scheduler.elapse(const Duration(seconds: 5));
}
