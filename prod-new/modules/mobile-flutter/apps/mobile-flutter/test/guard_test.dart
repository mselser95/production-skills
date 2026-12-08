// provenance: candidate; ttl: 2027-06-30; subject: the app's own source obeys every rule of test/support/rules.dart, and every rule is proven on a bad fixture and a good one, so a rule that stopped matching cannot pass unnoticed
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'support/rules.dart';

Map<String, String> _real() {
  final out = <String, String>{};
  for (final dir in <String>[
    'lib',
    'test',
    'integration_test',
    'tool',
    'gates',
    'android',
    'ios',
  ]) {
    final d = Directory(dir);
    if (!d.existsSync()) {
      continue;
    }
    for (final e in d.listSync(recursive: true).whereType<File>()) {
      final path = e.path.replaceAll(r'\', '/');
      if (path.contains('/fixtures/') ||
          path.endsWith('.sh') && !path.startsWith('gates/')) {
        continue;
      }
      out[path] = e.readAsStringSync();
    }
  }
  for (final name in <String>[
    'pubspec.yaml',
    'analysis_options.yaml',
    'Makefile',
  ]) {
    final f = File(name);
    if (f.existsSync()) {
      out[name] = f.readAsStringSync();
    }
  }
  return out;
}

const String _manifestGood =
    '<manifest xmlns:android="x"><uses-permission android:name="android.permission.INTERNET"/><application android:allowBackup="false" android:usesCleartextTraffic="false"/></manifest>';

/// For each rule: a bad fixture (files that must produce a finding) and a good one (the corrected files, which must produce none).
final Map<String, ({Files bad, Files good})>
_fixtures = <String, ({Files bad, Files good})>{
  'raw-colour': (
    bad: <String, String>{'lib/ui/a.dart': 'const c = Color(0xFF112233);'},
    good: <String, String>{
      'lib/ui/a.dart': 'final c = p.textPrimary;',
      'lib/tokens/tokens.dart': 'const c = Color(0xFF112233);',
    },
  ),
  'magic-number': (
    bad: <String, String>{'lib/ui/a.dart': 'const x = EdgeInsets.all(12);'},
    good: <String, String>{
      'lib/ui/a.dart': 'const x = EdgeInsets.all(DsSpace.insetMd);',
    },
  ),
  'no-dynamic-code': (
    bad: <String, String>{'lib/a.dart': "import 'dart:mirrors';"},
    good: <String, String>{'lib/a.dart': "import 'dart:async';"},
  ),
  'no-webview': (
    bad: <String, String>{
      'pubspec.yaml': 'dependencies:\n  webview_flutter: 4.0.0\n',
    },
    good: <String, String>{'pubspec.yaml': 'dependencies:\n  http: 1.6.0\n'},
  ),
  'plain-storage': (
    bad: <String, String>{
      'lib/data/a.dart':
          "import 'package:shared_preferences/shared_preferences.dart';",
    },
    good: <String, String>{'lib/data/a.dart': "import 'token_store.dart';"},
  ),
  'print': (
    bad: <String, String>{'lib/a.dart': "void f() { print('x'); }"},
    good: <String, String>{'lib/log.dart': "void f() { debugPrint('x'); }"},
  ),
  'log-argument': (
    bad: <String, String>{
      'lib/a.dart': "void f(Object e) { logEvent('failed \$e'); }",
    },
    good: <String, String>{
      'lib/a.dart': 'void f() { logEvent(LogEvent.uncaughtFlutterError); }',
    },
  ),
  'error-in-text': (
    bad: <String, String>{
      'lib/features/a.dart': "final t = 'failed: \$error';",
    },
    good: <String, String>{
      'lib/features/a.dart': "final t = 'Something went wrong';",
    },
  ),
  'define-names': (
    bad: <String, String>{
      'lib/main.dart': "const a = String.fromEnvironment('OTHER');",
    },
    good: <String, String>{
      'lib/main.dart': "const a = String.fromEnvironment('API_BASE_URL');",
    },
  ),
  'secret-name': (
    bad: <String, String>{
      'lib/main.dart': "const a = String.fromEnvironment('API_TOKEN');",
    },
    good: <String, String>{
      'lib/main.dart': "const a = String.fromEnvironment('API_BASE_URL');",
    },
  ),
  'hardcoded-secret': (
    bad: <String, String>{'lib/data/a.dart': "const apiKey = '${'ab' * 8}';"},
    good: <String, String>{'lib/data/a.dart': "const header = 'accept';"},
  ),
  'cleartext': (
    bad: <String, String>{
      'lib/data/a.dart': "const u = 'http://api.example.test';",
      'android/AndroidManifest.xml': _manifestGood,
    },
    good: <String, String>{
      'lib/data/a.dart': "const u = 'https://api.example.test';",
      'android/AndroidManifest.xml': _manifestGood,
    },
  ),
  'http-boundary': (
    bad: <String, String>{
      'lib/features/a.dart': "import 'package:http/http.dart' as http;",
    },
    good: <String, String>{
      'lib/wiring.dart': "import 'package:http/http.dart' as http;",
    },
  ),
  'platform-channel': (
    bad: <String, String>{'lib/a.dart': "const c = MethodChannel('x');"},
    good: <String, String>{'lib/a.dart': 'const c = 1;'},
  ),
  'permissions': (
    bad: <String, String>{
      'android/AndroidManifest.xml': '<manifest><uses-permission android:name="android.permission.CAMERA"/><application android:allowBackup="false"/></manifest>',
    },
    good: <String, String>{'android/AndroidManifest.xml': _manifestGood},
  ),
  'import-boundary': (
    bad: <String, String>{
      'lib/features/a/x.dart': "import '../b/y.dart';",
      'lib/features/b/y.dart': '',
    },
    good: <String, String>{
      'lib/features/a/x.dart':
          "import '../../ui/button.dart';\nimport 'z.dart';",
      'lib/features/a/z.dart': '',
      'lib/ui/button.dart': '',
    },
  ),
  'no-skip': (
    bad: <String, String>{'test/a_test.dart': "test('a', () {}, skip: true);"},
    good: <String, String>{'test/a_test.dart': "test('a', () {});"},
  ),
  'suppression': (
    bad: <String, String>{'lib/a.dart': '// ignore: avoid_print\nvoid f() {}'},
    good: <String, String>{'lib/a.dart': 'void f() {}'},
  ),
};

/// A second proof per layering direction: the rule must catch each forbidden edge, not only one of them.
final List<({String label, Files bad})> _edges = <({String label, Files bad})>[
  (
    label: 'ui imports data',
    bad: <String, String>{'lib/ui/a.dart': "import '../data/account.dart';"},
  ),
  (
    label: 'ui imports a feature',
    bad: <String, String>{'lib/ui/a.dart': "import '../features/a/x.dart';"},
  ),
  (
    label: 'ui imports shared',
    bad: <String, String>{'lib/ui/a.dart': "import '../shared/remote.dart';"},
  ),
  (
    label: 'data imports ui',
    bad: <String, String>{
      'lib/data/a.dart': "import 'package:mobile_flutter/ui/button.dart';",
    },
  ),
  (
    label: 'shared imports a feature',
    bad: <String, String>{
      'lib/shared/a.dart': "import '../features/a/x.dart';",
    },
  ),
  (
    label: 'a feature imports the app root',
    bad: <String, String>{
      'lib/features/a/x.dart': "import '../../config.dart';",
    },
  ),
  (
    label: 'tokens import ui',
    bad: <String, String>{'lib/tokens/a.dart': "import '../ui/button.dart';"},
  ),
];

void main() {
  test('every rule has a fixture and every fixture a rule', () {
    expect(_fixtures.keys.toSet(), rules.keys.toSet());
  });

  for (final name in rules.keys) {
    final rule = rules[name]!;
    final fixture = _fixtures[name]!;
    test('$name: the bad fixture is refused', () {
      expect(rule(fixture.bad), isNotEmpty);
    });
    test('$name: the good fixture passes', () {
      expect(rule(fixture.good), isEmpty);
    });
  }

  for (final edge in _edges) {
    test('import-boundary refuses: ${edge.label}', () {
      expect(rules['import-boundary']!(edge.bad), isNotEmpty);
    });
  }

  test('the real source obeys every rule', () {
    final files = _real();
    expect(
      files.keys.where((String p) => p.startsWith('lib/')),
      isNotEmpty,
      reason: 'the guard must read the app',
    );
    final findings = <String>[];
    for (final e in rules.entries) {
      for (final hit in e.value(files)) {
        findings.add('${e.key} $hit');
      }
    }
    expect(findings, isEmpty);
  });

  test('the allowlist of defines equals the one the app declares', () {
    final cfg = File('lib/shared/config.dart').readAsStringSync();
    expect(
      RegExp(r'allowedDefineNames = <String>\[([^\]]*)\]')
          .firstMatch(cfg)!
          .group(1),
      defineNames.map((String n) => "'$n'").join(', '),
    );
  });
}
