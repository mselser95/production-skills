import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'account.dart';
import 'api_error.dart';
import 'base_url.dart';
import 'cancel_token.dart';

/// One request, from the first byte to the last, gives up after this long.
const Duration defaultRequestTimeout = Duration(seconds: 10);

/// The largest response body read (bytes): a larger one is a `readFailed` body error, never a memory problem.
const int maxBodyBytes = 1048576;

/// The longest timeout a caller may ask for.
const Duration maxRequestTimeout = Duration(minutes: 10);

final RegExp _requestId = RegExp(r'^[A-Za-z0-9._:-]{1,128}$');
final RegExp _jsonType = RegExp(
  r'^application/(?:[a-z0-9.+-]+\+)?json\s*(?:;.*)?$',
);

/// The typed API client: the same contract as the shared `api-client` of web-react, for the one endpoint of the slice. The HTTP client is
/// INJECTED (tests pass a fake; the app passes `http.Client()`); headers are passed explicitly, so this class never looks a token up.
/// It never throws for anything a server or the network can do, and it never returns a value that did not pass validation.
final class ApiClient {
  ApiClient({
    required this.baseUrl,
    required this._client,
    this.timeout = defaultRequestTimeout,
    this.headers = const <String, String>{},
  });

  final String baseUrl;
  final Duration timeout;
  final Map<String, String> headers;
  final http.Client _client;

  static const String _accountRoute = 'GET /accounts/{accountId}';

  /// `GET /accounts/{accountId}`.
  Future<Result<Account>> getAccount(int id, {CancelToken? cancel}) async {
    if (id < 1 || id > maxSafeInt) {
      return const Err(RequestError(_accountRoute, RequestReason.badPathParam));
    }
    if (timeout < const Duration(milliseconds: 1) ||
        timeout > maxRequestTimeout) {
      return const Err(RequestError(_accountRoute, RequestReason.badTimeout));
    }
    final base = parseBase(baseUrl);
    if (base == null) {
      return const Err(RequestError(_accountRoute, RequestReason.badBaseUrl));
    }
    final prefix = base.path.endsWith('/')
        ? base.path.substring(0, base.path.length - 1)
        : base.path;
    final url = base.replace(path: '$prefix/accounts/$id');
    return _send(url, cancel);
  }

  Future<Result<Account>> _send(Uri url, CancelToken? cancel) async {
    final abort = Completer<void>();
    var timedOut = false;
    void stop() {
      if (!abort.isCompleted) {
        abort.complete();
      }
    }

    final timer = Timer(timeout, () {
      timedOut = true;
      stop();
    });
    try {
      if (cancel != null) {
        if (cancel.isCancelled) {
          return const Err(NetworkError(_accountRoute, NetworkReason.abort));
        }
        unawaited(cancel.whenCancelled.then((_) => stop()));
      }
      // The exchange never throws and is RACED against the deadline and the caller's cancel: the result is `timeout` or `abort` at that
      // moment whatever the injected client does with the abort trigger.
      final deadline = abort.future.then<Result<Account>>(
        (_) => Err(
          NetworkError(
            _accountRoute,
            timedOut ? NetworkReason.timeout : NetworkReason.abort,
          ),
        ),
      );
      return await Future.any(<Future<Result<Account>>>[
        _exchange(url, abort.future),
        deadline,
      ]);
    } finally {
      timer.cancel();
    }
  }

  Future<Result<Account>> _exchange(Uri url, Future<void> abortTrigger) async {
    try {
      final request =
          http.AbortableRequest('GET', url, abortTrigger: abortTrigger)
            ..headers.addAll(<String, String>{
              ...headers,
              'accept': 'application/json',
            });
      final http.StreamedResponse response;
      try {
        response = await _client.send(request);
      } on Object {
        return const Err(NetworkError(_accountRoute, NetworkReason.failed));
      }
      final requestId = _requestIdOf(response.headers);
      final status = response.statusCode;
      if (status < 200 || status >= 300) {
        await _discard(response);
        return Err(HttpError(_accountRoute, requestId, status));
      }
      if (status == 204 || status == 205) {
        await _discard(response);
        return Err(BodyError(_accountRoute, requestId, BodyReason.empty));
      }
      if (status != 200) {
        await _discard(response);
        return Err(HttpError(_accountRoute, requestId, status));
      }
      final contentType = response.headers['content-type'];
      if (contentType == null ||
          !_jsonType.hasMatch(contentType.trim().toLowerCase())) {
        await _discard(response);
        return Err(BodyError(_accountRoute, requestId, BodyReason.contentType));
      }
      final Uint8List bytes;
      try {
        bytes = await _readLimited(response);
      } on Object {
        return Err(BodyError(_accountRoute, requestId, BodyReason.readFailed));
      }
      final String text;
      try {
        text = utf8.decode(bytes);
      } on FormatException {
        return Err(BodyError(_accountRoute, requestId, BodyReason.invalidJson));
      }
      if (text.trim().isEmpty) {
        return Err(BodyError(_accountRoute, requestId, BodyReason.empty));
      }
      final Object? decoded;
      try {
        decoded = jsonDecode(text);
      } on FormatException {
        return Err(BodyError(_accountRoute, requestId, BodyReason.invalidJson));
      }
      final checked = validateAccount(decoded);
      final account = checked.account;
      if (account == null) {
        return Err(SchemaError(_accountRoute, requestId, checked.issues));
      }
      return Ok(account);
    } on Object {
      // A hostile response object: still a typed error, never an exception.
      return const Err(
        RequestError(_accountRoute, RequestReason.unusableInput),
      );
    }
  }

  static String? _requestIdOf(Map<String, String> responseHeaders) {
    final v = responseHeaders['x-request-id'];
    return v != null && _requestId.hasMatch(v) ? v : null;
  }

  static Future<void> _discard(http.StreamedResponse response) async {
    try {
      await response.stream.drain<void>();
    } on Object {
      // The body of an error answer is not used; a stream that breaks while being dropped changes nothing.
    }
  }

  static Future<Uint8List> _readLimited(http.StreamedResponse response) async {
    final out = BytesBuilder(copy: false);
    await for (final chunk in response.stream) {
      out.add(chunk);
      if (out.length > maxBodyBytes) {
        throw const FormatException('body too large');
      }
    }
    return out.takeBytes();
  }
}
