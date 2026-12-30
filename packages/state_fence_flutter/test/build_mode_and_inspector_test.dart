// Older supported Flutter versions do not export Brightness from widgets.
// ignore: unnecessary_import
import 'dart:ui' show Brightness;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:state_fence/state_fence.dart';
import 'package:state_fence_flutter/state_fence_flutter.dart';

void main() {
  group('stateFenceReporterForBuildMode', () {
    test('uses FlutterErrorReporter when release is false', () {
      expect(
        stateFenceReporterForBuildMode(release: false),
        isA<FlutterErrorReporter>(),
      );
    });

    test('uses DevNullReporter when release is true', () {
      expect(
        stateFenceReporterForBuildMode(release: true),
        isA<DevNullReporter>(),
      );
    });

    test('follows kReleaseMode when release is omitted', () {
      final StateFenceReporter reporter = stateFenceReporterForBuildMode();
      expect(
        reporter,
        kReleaseMode ? isA<DevNullReporter>() : isA<FlutterErrorReporter>(),
      );
    });

    test('honours caller supplied reporters', () {
      const StateFenceReporter debug = DevNullReporter();
      const StateFenceReporter release = FlutterErrorReporter();

      expect(
        stateFenceReporterForBuildMode(release: false, debugReporter: debug),
        same(debug),
      );
      expect(
        stateFenceReporterForBuildMode(
          release: true,
          releaseReporter: release,
        ),
        same(release),
      );
    });
  });

  testWidgets('StateFenceInspector lists a violation and a timeline event', (
    WidgetTester tester,
  ) async {
    final Timeline timeline = Timeline();
    timeline.add(
      OperationStartedEvent(
        source: 'pay',
        timestamp: DateTime(2026, 1, 1),
        token: const OperationToken(1),
      ),
    );
    final TransitionViolation violation = TransitionViolation(
      source: 'pay',
      timestamp: DateTime(2026, 1, 1),
      previousState: Idle,
      attemptedState: Paid,
      reason: 'Idle cannot become Paid.',
    );

    await tester.pumpWidget(
      _host(
        StateFenceInspector(
          timeline: timeline,
          violations: <StateFenceViolation>[violation],
        ),
      ),
    );

    expect(find.text('StateFence inspector'), findsOneWidget);
    expect(find.text('Idle cannot become Paid.'), findsOneWidget);
    expect(find.textContaining('operationStarted'), findsOneWidget);
    expect(find.textContaining('Nothing is sent'), findsOneWidget);
  });

  group('StateFenceInspector colours', () {
    testWidgets('follow the platform brightness by default', (
      WidgetTester tester,
    ) async {
      final Widget inspector = StateFenceInspector(timeline: Timeline());

      await tester.pumpWidget(_host(inspector));
      expect(_background(tester), StateFenceInspectorColors.light.background);
      expect(
        _titleStyle(tester).color,
        StateFenceInspectorColors.light.foreground,
      );

      await tester.pumpWidget(_host(inspector, brightness: Brightness.dark));
      expect(_background(tester), StateFenceInspectorColors.dark.background);
      expect(
        _titleStyle(tester).color,
        StateFenceInspectorColors.dark.foreground,
      );
    });

    testWidgets('can be supplied by the application', (
      WidgetTester tester,
    ) async {
      const StateFenceInspectorColors custom = StateFenceInspectorColors(
        background: Color(0xFF102030),
        border: Color(0xFF203040),
        foreground: Color(0xFFF0F0F0),
        mutedForeground: Color(0xFFA0A0A0),
      );

      await tester.pumpWidget(
        _host(
          StateFenceInspector(timeline: Timeline(), colors: custom),
          brightness: Brightness.dark,
        ),
      );

      expect(_background(tester), custom.background);
      expect(_titleStyle(tester).color, custom.foreground);
    });

    testWidgets('work without a MediaQuery and with a fallback text style', (
      WidgetTester tester,
    ) async {
      // MaterialApp and WidgetsApp supply a loud style like this one to text
      // that has no Material or DefaultTextStyle above it.
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: DefaultTextStyle(
            style: const TextStyle(
              color: Color(0xD0FF0000),
              fontSize: 48,
              fontWeight: FontWeight.w900,
              decoration: TextDecoration.underline,
            ),
            child: SingleChildScrollView(
              child: StateFenceInspector(timeline: Timeline()),
            ),
          ),
        ),
      );

      final TextStyle style = _styleOf(tester, 'No events recorded.');
      expect(style.color, StateFenceInspectorColors.light.mutedForeground);
      expect(style.fontSize, 14);
      expect(style.fontWeight, FontWeight.w400);
      expect(style.decoration, TextDecoration.none);
    });

    test('compare by value', () {
      StateFenceInspectorColors build(Color border) =>
          StateFenceInspectorColors(
            background: const Color(0xFF000001),
            border: border,
            foreground: const Color(0xFF000003),
            mutedForeground: const Color(0xFF000004),
          );

      expect(build(const Color(0xFF000002)), build(const Color(0xFF000002)));
      expect(
        build(const Color(0xFF000002)).hashCode,
        build(const Color(0xFF000002)).hashCode,
      );
      expect(
        build(const Color(0xFF000002)),
        isNot(build(const Color(0xFF000009))),
      );
    });
  });
}

Widget _host(Widget child, {Brightness brightness = Brightness.light}) =>
    MediaQuery(
      data: MediaQueryData(platformBrightness: brightness),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: SingleChildScrollView(child: child),
      ),
    );

Color? _background(WidgetTester tester) {
  final Container panel = tester.widget<Container>(
    find
        .descendant(
          of: find.byType(StateFenceInspector),
          matching: find.byType(Container),
        )
        .first,
  );
  return (panel.decoration! as BoxDecoration).color;
}

TextStyle _titleStyle(WidgetTester tester) =>
    _styleOf(tester, 'StateFence inspector');

/// The style [text] is painted with, after inheritance.
TextStyle _styleOf(WidgetTester tester, String text) => tester
    .widget<RichText>(
      find.descendant(of: find.text(text), matching: find.byType(RichText)),
    )
    .text
    .style!;

/// Placeholder types so the violation can name real runtime types.
final class Idle {}

/// Placeholder paid state for the inspector fixture.
final class Paid {}
