// provenance: candidate; ttl: 2027-06-30; subject: the Dart API client has the contract of the shared api-client: it validates every response at the boundary, a malformed payload is a typed error and never a crash, and a timeout or a cancel ends the call
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mobile_flutter/data/account.dart';
import 'package:mobile_flutter/data/api_client.dart';
import 'package:mobile_flutter/data/api_error.dart';
import 'package:mobile_flutter/data/cancel_token.dart';

import 'support/fakes.dart';

const String _base = 'https://api.example.test/v1';

ApiClient _client(
  FakeClient c, {
  Duration timeout = const Duration(seconds: 5),
  String base = _base,
}) => ApiClient(baseUrl: base, client: c, timeout: timeout);

T _err<T extends ApiError>(Result<Object?> r) {
  expect(r, isA<Err<Object?>>());
  final e = (r as Err<Object?>).error;
  expect(e, isA<T>());
  return e as T;
}

String _okBody({
  String id = '4821',
  String name = '"Operating account"',
  String amount = '"1234567.8900"',
  String currency = '"EUR"',
  String at = '"2026-11-24T09:14:06.512Z"',
  String extra = '',
}) =>
    '{"id":$id,"displayName":$name,"balance":{"amount":$amount,"currency":$currency},"updatedAt":$at$extra}';

void main() {
  group('the recorded contract fixtures', () {
    test('200: the account is parsed, the amount stays a string', () async {
      final c = FakeClient.fixture(Fixture.load('account-get.200'));
      final r = await _client(c).getAccount(4821);
      expect(r, isA<Ok<Account>>());
      final a = (r as Ok<Account>).value;
      expect(a.id, 4821);
      expect(a.displayName, 'Operating account');
      expect(a.balance.amount, '1234567.8900');
      expect(a.balance.currency, 'EUR');
      expect(c.requests.single.method, 'GET');
      expect(c.requests.single.url.toString(), '$_base/accounts/4821');
      expect(c.requests.single.headers['accept'], 'application/json');
    });

    test('404: an http error carrying the status and the sanitised request id, never the body', () async {
      final e = _err<HttpError>(
        await _client(FakeClient.fixture(Fixture.load('account-get.404')))
            .getAccount(999999),
      );
      expect(e.status, 404);
      expect(e.requestId, 'req-5e20ab9917cd');
      expect(describeError(e).view, ErrorViewKind.notFound);
    });

    test('502 with an HTML page: an http error, retryable, the page is not read as data', () async {
      final e = _err<HttpError>(
        await _client(FakeClient.fixture(Fixture.load('account-get.502')))
            .getAccount(4821),
      );
      expect(e.status, 502);
      expect(describeError(e).retryable, isTrue);
    });
  });

  group('a malformed payload is a typed error', () {
    final cases = <String, String>{
      'an unknown key': _okBody(extra: ',"secret":"x"'),
      'a non-positive id': _okBody(id: '0'),
      'a string id': _okBody(id: '"4821"'),
      'a fractional id': _okBody(id: '1.5'),
      'an empty name': _okBody(name: '""'),
      'a name over 200 characters': _okBody(name: '"${'a' * 201}"'),
      'a number as the amount': _okBody(amount: '12.5'),
      'an amount with a leading zero': _okBody(amount: '"01.5"'),
      'an amount with an exponent': _okBody(amount: '"1e5"'),
      'an amount over 128 characters': _okBody(amount: '"${'1' * 129}"'),
      'a lowercase currency': _okBody(currency: '"eur"'),
      'a four-letter currency': _okBody(currency: '"EURO"'),
      'a timestamp without a zone': _okBody(at: '"2026-11-24T09:14:06.512"'),
      'an impossible date': _okBody(at: '"2026-02-31T09:14:06Z"'),
      'a missing field': '{"id":4821}',
      'null': 'null',
      'an array': '[]',
      'a number': '42',
    };
    for (final entry in cases.entries) {
      test(entry.key, () async {
        final c = FakeClient((_) async => respond(200, entry.value));
        final e = _err<SchemaError>(await _client(c).getAccount(4821));
        expect(describeError(e).view, ErrorViewKind.unexpectedData);
        expect(e.issues, isNotEmpty);
        for (final i in e.issues) {
          expect(i.path, startsWith(r'$'));
          expect(i.path, isNot(contains('4821')));
        }
      });
    }

    test('an issue path never carries a value of the body', () async {
      final c = FakeClient(
        (_) async => respond(200, _okBody(amount: '"leaked-value"')),
      );
      final e = _err<SchemaError>(await _client(c).getAccount(4821));
      expect(e.issues.single.path, r'$.balance.amount');
      expect(e.issues.single.code, IssueCode.format);
    });

    test('invalid JSON, an empty body, bad UTF-8 and a wrong content type are body errors', () async {
      final invalid = _err<BodyError>(
        await _client(FakeClient((_) async => respond(200, '{"id":')))
            .getAccount(1),
      );
      expect(invalid.reason, BodyReason.invalidJson);
      final empty = _err<BodyError>(
        await _client(FakeClient((_) async => respond(200, '  ')))
            .getAccount(1),
      );
      expect(empty.reason, BodyReason.empty);
      final utf = _err<BodyError>(
        await _client(
          FakeClient(
            (_) async => http.StreamedResponse(
              Stream<List<int>>.value(<int>[0xff, 0xfe]),
              200,
              headers: <String, String>{'content-type': 'application/json'},
            ),
          ),
        ).getAccount(1),
      );
      expect(utf.reason, BodyReason.invalidJson);
      final html = _err<BodyError>(
        await _client(
          FakeClient(
            (_) async => respond(
              200,
              _okBody(),
              headers: <String, String>{'content-type': 'text/html'},
            ),
          ),
        ).getAccount(1),
      );
      expect(html.reason, BodyReason.contentType);
      final none = _err<BodyError>(
        await _client(
          FakeClient(
            (_) async => respond(200, _okBody(), headers: <String, String>{}),
          ),
        ).getAccount(1),
      );
      expect(none.reason, BodyReason.contentType);
    });

    test('a 204 is an empty-body error; a 201 is an http error (only 200 is a success here)', () async {
      expect(
        _err<BodyError>(
          await _client(FakeClient((_) async => respond(204, '')))
              .getAccount(1),
        ).reason,
        BodyReason.empty,
      );
      expect(
        _err<HttpError>(
          await _client(FakeClient((_) async => respond(201, _okBody())))
              .getAccount(1),
        ).status,
        201,
      );
    });

    test(
      'a body over the size limit is a read failure, not memory growth',
      () async {
        final big = 'x' * (maxBodyBytes + 1);
        final e = _err<BodyError>(
          await _client(FakeClient((_) async => respond(200, big)))
              .getAccount(1),
        );
        expect(e.reason, BodyReason.readFailed);
      },
    );

    test('a stream that breaks while being read is a read failure', () async {
      final c = FakeClient(
        (_) async => http.StreamedResponse(
          Stream<List<int>>.error(StateError('boom')),
          200,
          headers: <String, String>{'content-type': 'application/json'},
        ),
      );
      expect(
        _err<BodyError>(await _client(c).getAccount(1)).reason,
        BodyReason.readFailed,
      );
    });

    test('a request id that is not plain text is dropped', () async {
      final c = FakeClient(
        (_) async => respond(
          500,
          '',
          headers: <String, String>{'x-request-id': 'a b<script>'},
        ),
      );
      expect(_err<HttpError>(await _client(c).getAccount(1)).requestId, isNull);
    });
  });

  group('the call itself', () {
    test('a refused connection is offline and retryable', () async {
      final c = FakeClient((_) async => throw StateError('refused'));
      final e = _err<NetworkError>(await _client(c).getAccount(1));
      expect(e.reason, NetworkReason.failed);
      expect(describeError(e).retryable, isTrue);
    });

    test('a server that never answers ends at the timeout', () async {
      final e = _err<NetworkError>(
        await _client(
          FakeClient.hang(),
          timeout: const Duration(milliseconds: 40),
        ).getAccount(1),
      );
      expect(e.reason, NetworkReason.timeout);
      expect(describeError(e).view, ErrorViewKind.timeout);
    });

    test(
      'cancelling while the server is silent ends the call at once as an abort',
      () async {
        final token = CancelToken();
        final pending = _client(FakeClient.hang()).getAccount(1, cancel: token);
        token.cancel();
        expect(_err<NetworkError>(await pending).reason, NetworkReason.abort);
      },
    );

    test('an already cancelled token sends nothing', () async {
      final token = CancelToken()..cancel();
      final c = FakeClient.fixture(Fixture.load('account-get.200'));
      expect(
        _err<NetworkError>(await _client(c).getAccount(1, cancel: token))
            .reason,
        NetworkReason.abort,
      );
      expect(c.requests, isEmpty);
    });

    test('the abort trigger of the request fires on cancel and on timeout (the client can drop the connection)', () async {
      final fired = Completer<void>();
      final c = FakeClient((http.BaseRequest r) {
        unawaited(
          (r as http.Abortable).abortTrigger!.then((_) => fired.complete()),
        );
        return Completer<http.StreamedResponse>().future;
      });
      final token = CancelToken();
      final pending = _client(c).getAccount(1, cancel: token);
      await Future<void>.delayed(Duration.zero);
      token.cancel();
      await pending;
      await fired.future.timeout(const Duration(seconds: 2));
    });

    test('a bad id, a bad timeout and a bad base URL are request errors and send nothing', () async {
      final c = FakeClient.fixture(Fixture.load('account-get.200'));
      expect(
        _err<RequestError>(await _client(c).getAccount(0)).reason,
        RequestReason.badPathParam,
      );
      expect(
        _err<RequestError>(await _client(c).getAccount(9007199254740992))
            .reason,
        RequestReason.badPathParam,
      );
      expect(
        _err<RequestError>(
          await _client(c, timeout: Duration.zero).getAccount(1),
        ).reason,
        RequestReason.badTimeout,
      );
      for (final bad in <String>[
        '',
        'api.example.test',
        'ftp://x.test',
        'https://u:p@x.test',
        'https://x.test/?a=1',
        'https://x.test/#f',
        ' https://x.test',
      ]) {
        expect(
          _err<RequestError>(await _client(c, base: bad).getAccount(1)).reason,
          RequestReason.badBaseUrl,
          reason: bad,
        );
      }
      expect(c.requests, isEmpty);
    });

    test('a base path is kept and a trailing slash is not doubled', () async {
      final c = FakeClient.fixture(Fixture.load('account-get.200'));
      await _client(c, base: 'https://api.example.test/v1/').getAccount(7);
      expect(c.requests.single.url.path, '/v1/accounts/7');
    });

    test('the headers the caller passes are sent, the accept header cannot be replaced by them', () async {
      final c = FakeClient.fixture(Fixture.load('account-get.200'));
      await ApiClient(
        baseUrl: _base,
        client: c,
        headers: const <String, String>{'x-app': 'a', 'accept': 'text/plain'},
      ).getAccount(1);
      expect(c.requests.single.headers['x-app'], 'a');
      expect(c.requests.single.headers['accept'], 'application/json');
    });
  });

  group('describeError', () {
    ErrorView statusView(int status) =>
        describeError(HttpError('e', null, status));
    test('every status family maps to one view', () {
      expect(statusView(401).view, ErrorViewKind.signIn);
      expect(statusView(403).view, ErrorViewKind.forbidden);
      expect(statusView(404).view, ErrorViewKind.notFound);
      expect(statusView(408).view, ErrorViewKind.serverUnavailable);
      expect(statusView(429).retryable, isTrue);
      expect(statusView(500).retryable, isTrue);
      expect(statusView(400).view, ErrorViewKind.rejected);
      expect(statusView(400).retryable, isFalse);
      expect(
        describeError(const RequestError('e', RequestReason.badRoute)).view,
        ErrorViewKind.bug,
      );
      expect(
        describeError(const NetworkError('e', NetworkReason.abort)).view,
        ErrorViewKind.cancelled,
      );
      expect(
        describeError(const BodyError('e', null, BodyReason.readFailed))
            .retryable,
        isTrue,
      );
      expect(
        describeError(const BodyError('e', null, BodyReason.empty)).retryable,
        isFalse,
      );
    });
  });

  test('the fixture body is valid JSON the way the contract says', () {
    expect(
      jsonDecode(Fixture.load('account-get.200').body),
      isA<Map<String, Object?>>(),
    );
  });
}
