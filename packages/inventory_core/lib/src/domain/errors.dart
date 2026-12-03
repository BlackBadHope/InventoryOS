/// Domain and application invariant error with stable machine-readable [code].
final class DomainError implements Exception {
  final String code;
  final String message;

  const DomainError(this.code, this.message);

  @override
  String toString() => 'DomainError($code): $message';
}

void assertDomain(bool condition, String code, String message) {
  if (!condition) {
    throw DomainError(code, message);
  }
}
