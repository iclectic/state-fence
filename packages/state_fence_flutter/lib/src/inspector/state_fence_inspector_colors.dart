import 'package:flutter/widgets.dart';

import 'state_fence_inspector.dart';

/// The colours a [StateFenceInspector] draws with.
///
/// Use [light] or [dark], or build one from the application's own theme.
@immutable
final class StateFenceInspectorColors {
  /// Creates a set of inspector colours.
  const StateFenceInspectorColors({
    required this.background,
    required this.border,
    required this.foreground,
    required this.mutedForeground,
  });

  /// The default colours on a light platform.
  static const StateFenceInspectorColors light = StateFenceInspectorColors(
    background: Color(0xFFFFFFFF),
    border: Color(0xFFCAC4D0),
    foreground: Color(0xFF1C1B1F),
    mutedForeground: Color(0xFF49454F),
  );

  /// The default colours on a dark platform.
  static const StateFenceInspectorColors dark = StateFenceInspectorColors(
    background: Color(0xFF1C1B1F),
    border: Color(0xFF49454F),
    foreground: Color(0xFFE6E1E5),
    mutedForeground: Color(0xFFCAC4D0),
  );

  /// The panel fill.
  final Color background;

  /// The outline of the panel.
  final Color border;

  /// Headings, violations and events.
  final Color foreground;

  /// Secondary text, such as notes and empty states.
  final Color mutedForeground;

  @override
  bool operator ==(Object other) =>
      other is StateFenceInspectorColors &&
      other.background == background &&
      other.border == border &&
      other.foreground == foreground &&
      other.mutedForeground == mutedForeground;

  @override
  int get hashCode =>
      Object.hash(background, border, foreground, mutedForeground);
}
