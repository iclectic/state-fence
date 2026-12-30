/// Returns `value.toString()`, or the runtime type's name if that throws.
///
/// Diagnostics describe objects supplied by the caller. A broken
/// [Object.toString] must not turn a diagnostic into a crash.
String safeString(Object? value) {
  try {
    return value.toString();
  } catch (_) {
    return value.runtimeType.toString();
  }
}
