// provenance: candidate; ttl: 2027-06-30; subject: the configuration has one validated place, no fallback address, https only in a release build, and a rejected value is never echoed
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_flutter/shared/config.dart';

ConfigProblem _problem(ConfigResult r) {
  expect(r, isA<ConfigFailed>());
  return (r as ConfigFailed).problem;
}

void main() {
  test('a valid https address is accepted as given', () {
    final r = readConfig('https://api.example.test/v1', allowLocalHttp: false);
    expect(r, isA<ConfigOk>());
    expect((r as ConfigOk).value.apiBaseUrl, 'https://api.example.test/v1');
  });

  test('missing, empty and blank values are a problem, never a default', () {
    expect(
      _problem(readConfig(null, allowLocalHttp: true)),
      ConfigProblem.apiBaseUrlMissing,
    );
    expect(
      _problem(readConfig('', allowLocalHttp: true)),
      ConfigProblem.apiBaseUrlMissing,
    );
    expect(
      _problem(readConfig('   ', allowLocalHttp: true)),
      ConfigProblem.apiBaseUrlMissing,
    );
  });

  test('a malformed value, credentials, a query or a fragment are invalid', () {
    for (final bad in <String>[
      'not a url',
      'ftp://x.test',
      'https://u:p@x.test',
      'https://x.test/?token=1',
      'https://x.test/#a',
      '//x.test',
      'https:///v1',
    ]) {
      expect(
        _problem(readConfig(bad, allowLocalHttp: true)),
        ConfigProblem.apiBaseUrlInvalid,
        reason: bad,
      );
    }
  });

  test('plain http is insecure in a release build, even for localhost', () {
    for (final url in <String>[
      'http://api.example.test',
      'http://localhost:8080',
      'http://127.0.0.1',
    ]) {
      expect(
        _problem(readConfig(url, allowLocalHttp: false)),
        ConfigProblem.apiBaseUrlInsecure,
        reason: url,
      );
    }
  });

  test(
    'in a debug build http is accepted for loopback and the emulator host only',
    () {
      for (final url in <String>[
        'http://localhost:8080',
        'http://127.0.0.1:8080/v1',
        'http://10.0.2.2:8080',
      ]) {
        expect(
          readConfig(url, allowLocalHttp: true),
          isA<ConfigOk>(),
          reason: url,
        );
      }
      expect(
        _problem(readConfig('http://api.example.test', allowLocalHttp: true)),
        ConfigProblem.apiBaseUrlInsecure,
      );
    },
  );

  test('the allowlist of defines is exactly the one name the app reads', () {
    expect(allowedDefineNames, <String>['API_BASE_URL']);
  });
}
