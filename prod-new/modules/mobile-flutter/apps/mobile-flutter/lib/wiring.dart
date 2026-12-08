import 'package:http/http.dart' as http;

import 'data/account.dart';
import 'data/api_client.dart';
import 'data/api_error.dart';
import 'data/cancel_token.dart';
import 'features/account/account_source.dart';
import 'shared/config.dart';

/// The adapter between the account feature's port and the API client.
final class ApiAccountSource implements AccountSource {
  ApiAccountSource(this._client);

  final ApiClient _client;

  @override
  Future<Result<Account>> getAccount(int id, CancelToken cancel) =>
      _client.getAccount(id, cancel: cancel);
}

/// The real source for a validated configuration. The HTTP client is the platform's; no header is set (the slice sends no credential).
AccountSource createSource(AppConfig config, {http.Client? client}) =>
    ApiAccountSource(
      ApiClient(baseUrl: config.apiBaseUrl, client: client ?? http.Client()),
    );
