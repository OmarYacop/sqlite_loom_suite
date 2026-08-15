/// Stable error categories returned by suite operations.
enum SuiteFailureCode {
  invalidConfiguration,
  unsupportedPlatform,
  hostUnavailable,
  unauthorized,
  incompatible,
  storageUnavailable,
  busy,
  payloadTooLarge,
  leaseConflict,
  closed,
  conflict,
}

/// A typed, payload-redacted failure from the suite runtime.
class SuiteException implements Exception {
  const SuiteException(this.code, this.message, {this.cause});

  final SuiteFailureCode code;
  final String message;

  /// The underlying non-sensitive cause, when one is safe to retain.
  final Object? cause;

  @override
  String toString() => 'SuiteException(${code.name}): $message';
}
