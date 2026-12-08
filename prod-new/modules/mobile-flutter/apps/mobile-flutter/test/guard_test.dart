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
  'dart-io': (
    bad: <String, String>{'lib/ui/a.dart': "import 'dart:io' as io;"},
    good: <String, String>{
      'lib/wiring.dart': "import 'dart:io';",
      'lib/data/a.dart': "import 'dart:io' as io;",
    },
  ),
  'obfuscation': (
    bad: <String, String>{
      'lib/a.dart': 'final s = String.fromCharCodes(<int>[104]);',
    },
    good: <String, String>{'lib/a.dart': "final s = 'plain';"},
  ),
  'theme-resolver': (
    bad: <String, String>{
      'lib/boundary.dart': 'const c = DsLightColors.textPrimary;',
    },
    good: <String, String>{
      'lib/boundary.dart': 'final c = Palette.forContext(context).textPrimary;',
      'lib/ui/palette.dart': 'const c = DsLightColors.textPrimary;',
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

/// More bad fixtures per rule: the ways round a rule that a reviewer found, each of which must still be refused.
final List<({String rule, String label, Files bad})> _bypasses =
    <({String rule, String label, Files bad})>[
      (
        rule: 'raw-colour',
        label: 'a decimal colour',
        bad: <String, String>{'lib/ui/a.dart': 'const c = Color(4279312947);'},
      ),
      (
        rule: 'raw-colour',
        label: 'Color.from',
        bad: <String, String>{
          'lib/ui/a.dart':
              'final c = Color.from(alpha: 1, red: 0, green: 0, blue: 0);',
        },
      ),
      (
        rule: 'raw-colour',
        label: 'Color.fromARGB',
        bad: <String, String>{
          'lib/ui/a.dart': 'final c = Color.fromARGB(255, 1, 2, 3);',
        },
      ),
      (
        rule: 'cleartext',
        label: 'Uri.http',
        bad: <String, String>{
          'lib/data/a.dart': "final u = Uri.http('api.example.test', '/x');",
        },
      ),
      (
        rule: 'cleartext',
        label: 'an upper-case scheme',
        bad: <String, String>{
          'lib/data/a.dart': "const u = 'HTTP://api.example.test';",
        },
      ),
      (
        rule: 'cleartext',
        label: 'a scheme argument',
        bad: <String, String>{
          'lib/data/a.dart': "final u = Uri(scheme: 'http', host: 'x');",
        },
      ),
      (
        rule: 'cleartext',
        label: 'cleartext in the main source set',
        bad: <String, String>{
          'android/app/src/main/res/xml/n.xml': '<network-security-config><domain-config cleartextTrafficPermitted="true"><domain>10.0.2.2</domain></domain-config></network-security-config>',
        },
      ),
      (
        rule: 'cleartext',
        label: 'cleartext in debug for a real host',
        bad: <String, String>{
          'android/app/src/debug/res/xml/n.xml': '<network-security-config><domain-config cleartextTrafficPermitted="true"><domain>api.example.test</domain></domain-config></network-security-config>',
        },
      ),
      (
        rule: 'cleartext',
        label: 'a cleartext base config in debug',
        bad: <String, String>{
          'android/app/src/debug/res/xml/n.xml': '<network-security-config><base-config cleartextTrafficPermitted="true"/></network-security-config>',
        },
      ),
      (
        rule: 'cleartext',
        label: 'a security config in the main manifest',
        bad: <String, String>{
          'android/app/src/main/AndroidManifest.xml': '<manifest><application android:usesCleartextTraffic="false" android:networkSecurityConfig="@xml/n"/></manifest>',
        },
      ),
      (
        rule: 'raw-colour',
        label: 'HSLColor to a colour',
        bad: <String, String>{
          'lib/ui/a.dart': 'final c = HSLColor.fromAHSL(1, 0, 0, 0).toColor();',
        },
      ),
      (
        rule: 'raw-colour',
        label: 'a MaterialColor',
        bad: <String, String>{
          'lib/ui/a.dart': 'final Object c = MaterialColor(1, <int, Color>{});',
        },
      ),
      (
        rule: 'cleartext',
        label: 'an interpolation into ://',
        bad: <String, String>{
          'lib/data/a.dart':
              "const s = 'http';\nfinal u = Uri.parse('\$s://x.test');",
        },
      ),
      (
        rule: 'raw-colour',
        label: 'a Color.fromARGB tear-off',
        bad: <String, String>{'lib/ui/a.dart': 'final f = Color.fromARGB;'},
      ),
      (
        rule: 'raw-colour',
        label: 'Color.new',
        bad: <String, String>{'lib/ui/a.dart': 'final f = Color.new;'},
      ),
      (
        rule: 'raw-colour',
        label: 'a constant passed to Color(',
        bad: <String, String>{
          'lib/ui/a.dart': 'const v = 0xFF112233;\nfinal c = Color(v);',
        },
      ),
      (
        rule: 'cleartext',
        label: 'adjacent string literals',
        bad: <String, String>{
          'lib/data/a.dart': "final u = Uri.parse('http' '://x.test');",
        },
      ),
      (
        rule: 'cleartext',
        label: 'cleartext in a profile source set',
        bad: <String, String>{
          'android/app/src/profile/AndroidManifest.xml': '<manifest><application android:usesCleartextTraffic="true"/></manifest>',
        },
      ),
      (
        rule: 'cleartext',
        label: 'a release network security config',
        bad: <String, String>{
          'android/app/src/release/res/xml/network_security_config.xml': '<network-security-config><domain-config cleartextTrafficPermitted="true"><domain>10.0.2.2</domain></domain-config></network-security-config>',
        },
      ),
      (
        rule: 'cleartext',
        label: 'a security config in a profile manifest',
        bad: <String, String>{
          'android/app/src/profile/AndroidManifest.xml': '<manifest><application android:networkSecurityConfig="@xml/n"/></manifest>',
        },
      ),
      (
        rule: 'permissions',
        label: 'a permission added in the release manifest',
        bad: <String, String>{
          'android/app/src/release/AndroidManifest.xml': '<manifest><uses-permission android:name="android.permission.CAMERA"/></manifest>',
        },
      ),
      (
        rule: 'print',
        label: 'a debugPrint tear-off',
        bad: <String, String>{'lib/a.dart': 'final d = debugPrint;'},
      ),
      (
        rule: 'print',
        label: 'a print tear-off',
        bad: <String, String>{'lib/a.dart': 'final d = print;'},
      ),
      (
        rule: 'http-boundary',
        label: 'a prefixed HttpClient',
        bad: <String, String>{'lib/ui/a.dart': 'final c = io.HttpClient();'},
      ),
      (
        rule: 'http-boundary',
        label: 'HttpClient.new',
        bad: <String, String>{'lib/ui/a.dart': 'final c = HttpClient.new();'},
      ),
      (
        rule: 'dart-io',
        label: 'dart:io without a prefix',
        bad: <String, String>{'lib/shared/a.dart': "import 'dart:io';"},
      ),
      (
        rule: 'print',
        label: 'stdout',
        bad: <String, String>{
          'lib/a.dart': "void f() { stdout.writeln('x'); }",
        },
      ),
      (
        rule: 'print',
        label: 'stderr',
        bad: <String, String>{'lib/a.dart': "void f() { stderr.write('x'); }"},
      ),
      (
        rule: 'define-names',
        label: 'a baked default',
        bad: <String, String>{
          'lib/main.dart': "const a = String.fromEnvironment('API_BASE_URL', defaultValue: 'https://prod.example.test');",
        },
      ),
      (
        rule: 'import-boundary',
        label: 'a conditional import into data from ui',
        bad: <String, String>{
          'lib/ui/a.dart':
              "import 'stub.dart' if (dart.library.io) '../data/account.dart';",
        },
      ),
      (
        rule: 'obfuscation',
        label: 'base64Decode',
        bad: <String, String>{'lib/a.dart': "final b = base64Decode('eA==');"},
      ),
      (
        rule: 'obfuscation',
        label: 'base64.decode',
        bad: <String, String>{'lib/a.dart': "final b = base64.decode('eA==');"},
      ),
      (
        rule: 'theme-resolver',
        label: 'the dark class in a screen',
        bad: <String, String>{
          'lib/features/a/x.dart': 'const c = DsDarkColors.textPrimary;',
        },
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

  for (final b in _bypasses) {
    test('${b.rule} refuses: ${b.label}', () {
      expect(rules[b.rule]!(b.bad), isNotEmpty);
    });
  }

  test('the debug-only loopback config is accepted, and only that', () {
    final good = <String, String>{
      'android/app/src/debug/AndroidManifest.xml': '<manifest><application android:networkSecurityConfig="@xml/n"/></manifest>',
      'android/app/src/debug/res/xml/n.xml': '<network-security-config><domain-config cleartextTrafficPermitted="true"><domain includeSubdomains="false">10.0.2.2</domain></domain-config></network-security-config>',
      'android/app/src/main/AndroidManifest.xml': _manifestGood,
    };
    expect(rules['cleartext']!(good), isEmpty);
    expect(rules['permissions']!(good), isEmpty);
  });

  test('the stock profile and debug manifests of a generated project pass', () {
    final good = <String, String>{
      'android/app/src/profile/AndroidManifest.xml': '<manifest xmlns:android="x"><uses-permission android:name="android.permission.INTERNET"/></manifest>',
      'android/app/src/main/AndroidManifest.xml': _manifestGood,
    };
    expect(rules['cleartext']!(good), isEmpty);
    expect(rules['permissions']!(good), isEmpty);
  });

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
