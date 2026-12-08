import '../../data/account.dart';
import '../../data/api_error.dart';
import '../../data/cancel_token.dart';

/// What the account screen needs from the outside: a PORT declared by its consumer. The app wires an adapter over the API client
/// (`wiring.dart`); tests pass a fake. The feature never sees a transport.
abstract interface class AccountSource {
  Future<Result<Account>> getAccount(int id, CancelToken cancel);
}
