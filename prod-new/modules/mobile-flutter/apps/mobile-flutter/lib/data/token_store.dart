/// Where a credential lives: a PORT. The slice sends no credential of its own; the day it does, the adapter behind this port must be the
/// platform's secure storage (Keychain, Keystore). A token is never written to shared preferences, a file, a log or the bundle (the
/// module check denies the `shared_preferences` package and the guard refuses its API).
abstract interface class SecureTokenStore {
  Future<String?> read();

  Future<void> write(String token);

  Future<void> clear();
}

/// For tests and development: it keeps the token in memory only, for the life of the process.
final class InMemoryTokenStore implements SecureTokenStore {
  String? _token;

  @override
  Future<String?> read() async => _token;

  @override
  Future<void> write(String token) async => _token = token;

  @override
  Future<void> clear() async => _token = null;
}
