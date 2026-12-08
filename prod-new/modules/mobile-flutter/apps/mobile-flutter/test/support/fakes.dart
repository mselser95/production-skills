import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:mobile_flutter/data/account.dart';
import 'package:mobile_flutter/data/api_error.dart';
import 'package:mobile_flutter/data/cancel_token.dart';
import 'package:mobile_flutter/features/account/account_source.dart';

/// A recorded contract fixture (test/fixtures/*.json, the same files as the shared api-client's): status, headers and body.
final class Fixture {
  Fixture(this.status, this.headers, this.body);

  factory Fixture.load(String name) {
    final raw = jsonDecode(
      File('test/fixtures/$name.json').readAsStringSync(),
    ) as Map<String, Object?>;
    final headers = (raw['headers']! as Map<String, Object?>).map(
      (String k, Object? v) => MapEntry<String, String>(k, v! as String),
    );
    final text = raw['bodyText'];
    return Fixture(
      raw['status']! as int,
      headers,
      text is String ? text : jsonEncode(raw['body']),
    );
  }

  final int status;
  final Map<String, String> headers;
  final String body;
}

/// An HTTP client that answers from a handler and records every request it saw.
final class FakeClient extends http.BaseClient {
  FakeClient(this._handler);

  /// Always answers with [fixture].
  factory FakeClient.fixture(Fixture fixture) => FakeClient(
    (http.BaseRequest _) async =>
        respond(fixture.status, fixture.body, headers: fixture.headers),
  );

  /// Never answers: a server that accepted the connection and went silent.
  factory FakeClient.hang() => FakeClient(
    (http.BaseRequest _) => Completer<http.StreamedResponse>().future,
  );

  final Future<http.StreamedResponse> Function(http.BaseRequest request)
  _handler;
  final List<http.BaseRequest> requests = <http.BaseRequest>[];

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    requests.add(request);
    return _handler(request);
  }
}

http.StreamedResponse respond(
  int status,
  String body, {
  Map<String, String> headers = const <String, String>{
    'content-type': 'application/json',
  },
}) => http.StreamedResponse(
  Stream<List<int>>.value(utf8.encode(body)),
  status,
  headers: headers,
);

/// The one account of the contract fixtures, as the API model.
const Account sampleAccount = Account(
  id: 4821,
  displayName: 'Operating account',
  balance: Money('1234567.8900', 'EUR'),
  updatedAt: '2026-11-24T09:14:06.512Z',
);

/// An [AccountSource] whose answers a test controls one call at a time.
final class FakeSource implements AccountSource {
  final List<Completer<Result<Account>>> calls = <Completer<Result<Account>>>[];
  final List<CancelToken> tokens = <CancelToken>[];

  @override
  Future<Result<Account>> getAccount(int id, CancelToken cancel) {
    final c = Completer<Result<Account>>();
    calls.add(c);
    tokens.add(cancel);
    return c.future;
  }

  /// Answers call number [index] (0-based).
  void answer(int index, Result<Account> result) =>
      calls[index].complete(result);
}
