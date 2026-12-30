// Older supported Flutter versions do not export Brightness from widgets.
// ignore: unnecessary_import
import 'dart:ui' show Brightness;

import 'package:flutter/widgets.dart';
import 'package:state_fence/state_fence.dart';

import 'state_fence_inspector_colors.dart';

/// An opt-in, on-device view of a [Timeline] and caller-supplied violations.
///
/// Nothing is registered globally, stored, or sent. Pass the timeline the
/// fence already records into, and rebuild this widget when that timeline or
/// the violation list changes.
///
/// The inspector uses only the basic widgets library, so it works in Material,
/// Cupertino and custom applications. It does not read an application theme.
/// Pass [colors] to match one.
class StateFenceInspector extends StatelessWidget {
  /// Creates an inspector for [timeline].
  ///
  /// [violations] are shown as supplied. [maxEvents] limits how many of the
  /// newest timeline events are listed. [colors] overrides the default light
  /// and dark colours.
  const StateFenceInspector({
    super.key,
    required this.timeline,
    this.violations = const <StateFenceViolation>[],
    this.maxEvents = 8,
    this.colors,
  }) : assert(maxEvents > 0, 'maxEvents must be greater than zero');

  /// The timeline to display. Read during [build].
  final Timeline timeline;

  /// Violations the caller has collected. This widget does not subscribe to a
  /// reporter.
  final List<StateFenceViolation> violations;

  /// How many of the newest timeline events to list.
  final int maxEvents;

  /// The colours to draw with.
  ///
  /// When null, [StateFenceInspectorColors.light] or
  /// [StateFenceInspectorColors.dark] is chosen from the platform brightness
  /// in [MediaQuery]. An application that forces its own theme mode should
  /// pass this, because the platform brightness may differ.
  final StateFenceInspectorColors? colors;

  @override
  Widget build(BuildContext context) {
    final StateFenceInspectorColors palette = colors ??
        (MediaQuery.maybePlatformBrightnessOf(context) == Brightness.dark
            ? StateFenceInspectorColors.dark
            : StateFenceInspectorColors.light);
    final TextStyle muted = TextStyle(color: palette.mutedForeground);
    final TextStyle mutedSmall = muted.copyWith(fontSize: 12);
    const TextStyle sectionTitle = TextStyle(fontWeight: FontWeight.w700);
    final List<FenceEvent> events = timeline.events;
    final int hidden =
        events.length > maxEvents ? events.length - maxEvents : 0;
    final List<FenceEvent> visible =
        hidden == 0 ? events : events.sublist(hidden);

    return Container(
      margin: const EdgeInsets.all(4),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: palette.background,
        border: Border.all(color: palette.border),
        borderRadius: const BorderRadius.all(Radius.circular(12)),
      ),
      // Set every property the text relies on. Without a Material ancestor the
      // inherited style can be the red, underlined fallback. The font family
      // still comes from the application.
      child: DefaultTextStyle.merge(
        style: TextStyle(
          color: palette.foreground,
          fontSize: 14,
          fontWeight: FontWeight.w400,
          height: 1.43,
          decoration: TextDecoration.none,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            // Fill the available width, as a card does.
            const SizedBox(
              width: double.infinity,
              child: Text(
                'StateFence inspector',
                style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
            ),
            const SizedBox(height: 4),
            Text(
              'On-device view of this timeline. Nothing is sent.',
              style: mutedSmall,
            ),
            if (timeline.droppedCount > 0) ...<Widget>[
              const SizedBox(height: 8),
              Text(
                'Dropped ${timeline.droppedCount} older events.',
                style: mutedSmall,
              ),
            ],
            const SizedBox(height: 12),
            const Text('Violations', style: sectionTitle),
            const SizedBox(height: 6),
            if (violations.isEmpty)
              Text('No violations recorded.', style: muted)
            else
              for (final StateFenceViolation violation in violations)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(violation.reason),
                ),
            const SizedBox(height: 8),
            const Text('Timeline', style: sectionTitle),
            const SizedBox(height: 6),
            if (visible.isEmpty)
              Text('No events recorded.', style: muted)
            else ...<Widget>[
              if (hidden > 0)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    '$hidden earlier events are hidden.',
                    style: mutedSmall,
                  ),
                ),
              for (final FenceEvent event in visible)
                Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Text(
                    '${event.kind} · ${event.source} · ${_detail(event)}',
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }
}

String _detail(FenceEvent event) {
  return switch (event) {
    TransitionAcceptedEvent(:final Type fromState, :final Type toState) =>
      '$fromState to $toState',
    TransitionRejectedEvent(:final StateFenceViolation violation) =>
      violation.reason,
    OperationStartedEvent(:final OperationToken token) =>
      'token ${token.value}',
    OperationSucceededEvent(:final OperationToken token) =>
      'token ${token.value}',
    OperationFailedEvent(:final String errorDescription) => errorDescription,
    OperationIgnoredAsStaleEvent(:final OperationToken token) =>
      'token ${token.value} stale',
    OperationIgnoredAsDuplicateEvent(:final OperationToken token) =>
      'token ${token.value} duplicate',
    OperationTimedOutEvent(:final OperationToken token) =>
      'token ${token.value} timed out',
    StateStuckEvent(:final Type stuckState, :final Duration maxDuration) =>
      '$stuckState exceeded $maxDuration',
    OwnerDisposedEvent() => 'disposed',
  };
}
