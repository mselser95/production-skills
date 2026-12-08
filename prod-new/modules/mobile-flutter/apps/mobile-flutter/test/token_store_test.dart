// provenance: candidate; ttl: 2027-06-30; subject: the credential storage is a port, the in-memory adapter keeps a token for the life of the process only, and the app depends on no key-value store
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_flutter/data/token_store.dart';

void main() {
  test('write, read and clear', () async {
    final SecureTokenStore store = InMemoryTokenStore();
    expect(await store.read(), isNull);
    await store.write('t');
    expect(await store.read(), 't');
    await store.clear();
    expect(await store.read(), isNull);
  });

  test('the manifest has no shared-preferences or other plain key-value dependency', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    expect(pubspec, isNot(contains('shared_preferences')));
    expect(pubspec, isNot(contains('hive')));
  });
}
