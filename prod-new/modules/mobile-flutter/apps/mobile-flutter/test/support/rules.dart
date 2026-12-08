/// The rules behind test/guard_test.dart: plain functions over the TEXT of the app's files, so each one can be tried on a bad fixture and a
/// good one. Trust model: a guard against MISTAKES by people and generators writing this app, not against a deliberate adversary (a string
/// built from pieces gets past any text recogniser). The analyzer (strict mode, zero issues) is the other layer; these rules cover what it
/// does not know about this app: its layering, its design tokens, its configuration exposure, its storage, log and transport policy.
library;

typedef Files = Map<String, String>;
typedef Rule = List<String> Function(Files files);

/// The `--dart-define` names the app may read (config.dart's `allowedDefineNames`; test/config_test.dart keeps the two equal).
const List<String> defineNames = <String>['API_BASE_URL'];

bool _lib(String path) => path.startsWith('lib/') && path.endsWith('.dart');
bool _libNotTokens(String path) =>
    _lib(path) && path != 'lib/tokens/tokens.dart';

/// Test files the skip and suppression rules read: all of them except the guard itself, whose fixtures and patterns quote what the rules refuse.
bool _tests(String path) =>
    (path.startsWith('test/') || path.startsWith('integration_test/')) &&
    path.endsWith('.dart') &&
    path != 'test/guard_test.dart' &&
    path != 'test/support/rules.dart';

/// Text without comments: block comments and line comments (a `//` right after a colon or a quote is kept: it is a URL inside a string).
String stripComments(String text) => text
    .replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '')
    .replaceAllMapped(
      RegExp(r"(^|[^:'\x22\\])//[^\n]*"),
      (Match m) => m.group(1)!,
    );

String _hit(String path, int line, String why) => '$path:$line: $why';

List<String> _scan(
  Files files,
  RegExp pattern,
  String why,
  bool Function(String) only, {
  bool raw = false,
}) {
  final out = <String>[];
  for (final e in files.entries) {
    if (!only(e.key)) {
      continue;
    }
    final lines = (raw ? e.value : stripComments(e.value)).split('\n');
    for (var i = 0; i < lines.length; i++) {
      if (pattern.hasMatch(lines[i])) {
        out.add(_hit(e.key, i + 1, why));
      }
    }
  }
  return out;
}

const Map<String, Set<String>> _allowed = <String, Set<String>>{
  'tokens': <String>{},
  'format': <String>{'data'},
  'data': <String>{},
  'ui': <String>{'tokens'},
  'shared': <String>{'ui', 'data', 'tokens', 'format'},
  'features': <String>{'ui', 'data', 'shared', 'tokens', 'format'},
};

/// The layer of a path under lib/ ('top' for a file directly in lib/), and for a feature its name.
({String layer, String? feature}) _layerOf(String libPath) {
  final parts = libPath.split('/');
  if (parts.length == 1) {
    return (layer: 'top', feature: null);
  }
  return (
    layer: parts[0],
    feature: parts[0] == 'features' && parts.length > 2 ? parts[1] : null,
  );
}

String? _resolve(String from, String target) {
  if (target.startsWith('package:mobile_flutter/')) {
    return target.substring('package:mobile_flutter/'.length);
  }
  if (target.startsWith('package:') || target.startsWith('dart:')) {
    return null;
  }
  final segs = from.split('/')..removeLast();
  for (final part in target.split('/')) {
    if (part == '..') {
      if (segs.isEmpty) {
        return null;
      }
      segs.removeLast();
    } else if (part != '.') {
      segs.add(part);
    }
  }
  return segs.join('/');
}

/// The manifest of the MAIN source set (or one outside any source set, as in a fixture): the one that must set the policy itself. The debug,
/// profile and release manifests only add to it, and may never loosen it.
bool _mainManifest(String path) =>
    !path.contains('/src/debug/') &&
    !path.contains('/src/profile/') &&
    !path.contains('/src/release/');

/// Adjacent string literals are one string in Dart: `'http' '://x'` is `'http://x'`. Joined before the URL rules read them.
String joinLiterals(String text) =>
    text.replaceAllMapped(RegExp(r'''(['"])\s+(['"])'''), (Match m) => '');

final RegExp _directive = RegExp(
  r'^\s*(?:import|export)\s+[^;]*;',
  multiLine: true,
);
final RegExp _quoted = RegExp(r'''['"]([^'"]+)['"]''');

/// Every URI of every import and export directive, the conditional ones (`if (dart.library.io) '...'`) included, with the offset of its directive.
List<({String uri, int start})> _uris(String text) =>
    <({String uri, int start})>[
      for (final d in _directive.allMatches(text))
        for (final q in _quoted.allMatches(d.group(0)!))
          (uri: q.group(1)!, start: d.start),
    ];

final Map<String, Rule> rules = <String, Rule>{
  // The design tokens are the only place a colour is written.
  'raw-colour': (Files f) => _scan(
    f,
    RegExp(
      r'\bColor\s*\(|\bColor\.(from\w*|new)\b|\bColors\.|\bCupertinoColors\.|\b(HSLColor|HSVColor|ColorSwatch|MaterialColor)\b',
    ),
    'a raw colour: read it from the tokens (lib/tokens/tokens.dart)',
    _libNotTokens,
  ),
  // No number written where a token exists: a spacing, a radius, a font size, a border width or a size is a token.
  'magic-number': (Files f) => _scan(
    f,
    RegExp(
      r'\b(fontSize|width|height|dimension|horizontal|vertical|top|bottom|left|right|minWidth|minHeight|maxWidth|maxHeight|strokeWidth|letterSpacing)\s*[:=]\s*-?\d|\b(EdgeInsets\.(all|only)|BorderRadius\.circular|Radius\.circular|SizedBox\.square|Size\.square|Size)\s*\(\s*-?\d|\bSizedBox\s*\([^)]*\b(width|height)\s*:\s*-?\d',
    ),
    'a number where a token exists (spacing, radius, size, border width, font size)',
    // The ONE exception: lib/ui/platform_metrics.dart names the platform's minimum tap target, with its reason. Nothing else is exempt.
    (String p) => _libNotTokens(p) && p != 'lib/ui/platform_metrics.dart',
  ),
  // Nothing evaluates code it did not ship with.
  'no-dynamic-code': (Files f) => _scan(
    f,
    RegExp(
      r'dart:mirrors|dart:ffi|\bDynamicLibrary\b|Isolate\.spawnUri|\bloadLibrary\s*\(|\bFunction\.apply\s*\(',
    ),
    'dynamic code: mirrors, ffi, spawnUri, deferred loading',
    _lib,
  ),
  'no-webview': (Files f) => _scan(
    f,
    RegExp(
      r'webview|inappwebview|\bWebView\b|dart:html|dart:js_interop',
      caseSensitive: false,
    ),
    'a web view or a browser API',
    (String p) => _lib(p) || p == 'pubspec.yaml',
  ),
  // A credential never goes to a plain key-value store.
  'plain-storage': (Files f) => _scan(
    f,
    RegExp(
      r'shared_preferences|SharedPreferences|\bhive\b|sqflite|get_storage|\bisar\b|path_provider',
      caseSensitive: false,
    ),
    'a plain on-device store: a credential goes through the SecureTokenStore port',
    (String p) => _lib(p) || p == 'pubspec.yaml',
  ),
  // Logs carry an event name, never data.
  'print': (Files f) => _scan(
    f,
    RegExp(
      r'\b(print|debugPrint|debugPrintStack|dumpErrorToConsole)\b|\bdeveloper\.log\b|dart:developer|\b(stdout|stderr)\b',
    ),
    'printing outside lib/log.dart',
    (String p) => _lib(p) && p != 'lib/log.dart',
  ),
  'log-argument': (Files f) => _scan(
    f,
    RegExp(r'\blogEvent\s*\((?!\s*LogEvent\.\w+\s*\))'),
    'logEvent takes a LogEvent member and nothing else',
    (String p) => _lib(p) && p != 'lib/log.dart',
  ),
  'error-in-text': (Files f) => _scan(
    f,
    RegExp(
      r'''['"][^'"\n]*\$\{?\s*(error|err|e|ex|exception|stack|stackTrace|details|response|body)\b''',
    ),
    'an error or a response put into a string',
    _lib,
  ),
  // Configuration: only allowlisted defines, read in main.dart, and no environment.
  'define-names': (Files f) {
    final out = <String>[];
    final read = RegExp(
      r'''\b(String|bool|int)\.fromEnvironment\(\s*(['"]([^'"]*)['"])?''',
    );
    for (final e in f.entries.where(
      (MapEntry<String, String> e) => _lib(e.key),
    )) {
      final text = stripComments(e.value);
      for (final m in read.allMatches(text)) {
        final line = text.substring(0, m.start).split('\n').length;
        if (e.key != 'lib/main.dart') {
          out.add(_hit(e.key, line, 'a define is read only in lib/main.dart'));
        } else if (m.group(3) == null || !defineNames.contains(m.group(3))) {
          out.add(
            _hit(e.key, line, 'a define name that is not on the allowlist'),
          );
        }
      }
    }
    return out +
        _scan(
          f,
          RegExp(r'Platform\.environment|\bPlatform\.executableArguments'),
          'the process environment is not configuration',
          _lib,
        ) +
        _scan(
          f,
          RegExp(r'\bdefaultValue\s*:'),
          'a define with a baked default: configuration comes from the allowlisted --dart-define names only',
          _lib,
        );
  },
  'secret-name': (Files f) => _scan(
    f,
    RegExp(
      r'''(fromEnvironment\(\s*['"][^'"]*|--dart-define=)[A-Za-z_]*(KEY|SECRET|TOKEN|PASSWORD|PASSWD|PRIVATE|CREDENTIAL)[A-Za-z_]*''',
      caseSensitive: false,
    ),
    'a define whose name says it is a secret: a define is compiled into the app and readable by anyone',
    (String p) =>
        _lib(p) ||
        p == 'Makefile' ||
        p.startsWith('gates/') ||
        p == '.env.example',
    raw: true,
  ),
  'hardcoded-secret': (Files f) => _scan(
    f,
    RegExp(
      r'''-----BEGIN [A-Z ]*PRIVATE KEY|\bAKIA[0-9A-Z]{16}\b|\bxox[abprs]-[A-Za-z0-9-]{10,}|\bgh[pousr]_[A-Za-z0-9]{20,}|\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.|(api[_-]?key|secret|passw(or)?d|token|bearer)\w*\s*[:=]\s*['"][^'"\s]{8,}['"]''',
      caseSensitive: false,
    ),
    'something that looks like a secret compiled into the app',
    _libNotTokens,
    raw: true,
  ),
  // Transport: https only; one place builds the HTTP client; no native bridge.
  'cleartext': (Files f) {
    final out = _scan(
      <String, String>{for (final e in f.entries) e.key: joinLiterals(e.value)},
      RegExp(
        r'''['"]http://|\bUri\.http\s*\(|scheme\s*:\s*['"]http['"]|\$(\{[^}]*\}|\w+)://''',
        caseSensitive: false,
      ),
      'a plain http:// address in the app source',
      _lib,
    );
    for (final e in f.entries) {
      final debug = e.key.contains('/src/debug/');
      if (e.key.endsWith('AndroidManifest.xml')) {
        if (RegExp(r'usesCleartextTraffic\s*=\s*"true"').hasMatch(e.value) ||
            (!debug && e.value.contains('networkSecurityConfig'))) {
          out.add(_hit(e.key, 1, 'cleartext traffic is allowed on Android'));
        }
        if (_mainManifest(e.key) &&
            !RegExp(r'usesCleartextTraffic\s*=\s*"false"').hasMatch(e.value)) {
          out.add(
            _hit(e.key, 1, 'android:usesCleartextTraffic="false" is not set'),
          );
        }
      }
      // A network security config may allow cleartext only in a DEBUG source set, only for the emulator's host loopback and the
      // loopback names, and never as a base config: a release build has none.
      if (e.key.startsWith('android/') &&
          e.key.endsWith('.xml') &&
          e.value.contains('cleartextTrafficPermitted="true"')) {
        final domains = RegExp(r'<domain[^>]*>([^<]+)</domain>')
            .allMatches(e.value)
            .map((Match m) => m.group(1)!.trim())
            .toList();
        if (!debug ||
            e.value.contains('<base-config') ||
            domains.isEmpty ||
            domains.any(
              (String d) =>
                  !<String>{'10.0.2.2', 'localhost', '127.0.0.1'}.contains(d),
            )) {
          out.add(
            _hit(
              e.key,
              1,
              'cleartext allowed outside a debug-only loopback config',
            ),
          );
        }
      }
      if (e.key.endsWith('Info.plist') &&
          RegExp(
            r'NSAllowsArbitraryLoads|NSExceptionAllowsInsecureHTTPLoads|NSAllowsLocalNetworking',
          ).hasMatch(e.value)) {
        out.add(
          _hit(
            e.key,
            1,
            'App Transport Security is relaxed on iOS (the default is https only)',
          ),
        );
      }
    }
    return out;
  },
  'http-boundary': (Files f) => _scan(
    f,
    RegExp(r'package:http/|\bHttpClient\b'),
    'the HTTP client is built in lib/wiring.dart and used only in lib/data/api_client.dart',
    (String p) =>
        _lib(p) && p != 'lib/wiring.dart' && p != 'lib/data/api_client.dart',
  ),
  // dart:io (files, sockets, processes, the environment) is for the data layer and the wiring only, with or without an `as` prefix.
  'dart-io': (Files f) => _scan(
    f,
    RegExp(r'''['"]dart:io['"]'''),
    'dart:io outside lib/data and lib/wiring.dart',
    (String p) =>
        _lib(p) && p != 'lib/wiring.dart' && !p.startsWith('lib/data/'),
  ),
  'platform-channel': (Files f) => _scan(
    f,
    RegExp(
      r'\b(MethodChannel|EventChannel|BasicMessageChannel|OptionalMethodChannel)\s*\(|\bProcess\.(run|start)\b|\bplatform_view\b|\bUiKitView\b|\bAndroidView\b',
    ),
    'a platform channel, a process or a native view: a native bridge is a decision, not a default',
    _lib,
  ),
  'permissions': (Files f) {
    final out = <String>[];
    for (final e in f.entries) {
      if (e.key.endsWith('AndroidManifest.xml')) {
        for (final m in RegExp(
          r'uses-permission[^>]*android:name\s*=\s*"([^"]+)"',
        ).allMatches(e.value)) {
          if (m.group(1) != 'android.permission.INTERNET') {
            out.add(
              _hit(e.key, 1, 'a permission beyond INTERNET: ${m.group(1)}'),
            );
          }
        }
        if (RegExp(r'android:allowBackup\s*=\s*"true"').hasMatch(e.value) ||
            (_mainManifest(e.key) &&
                !RegExp(r'android:allowBackup\s*=\s*"false"')
                    .hasMatch(e.value))) {
          out.add(_hit(e.key, 1, 'android:allowBackup="false" is not set'));
        }
      }
    }
    return out;
  },
  // Layers: tokens and data import no layer; ui imports tokens only; shared never a feature; a feature never another feature.
  'import-boundary': (Files f) {
    final out = <String>[];
    for (final e in f.entries.where(
      (MapEntry<String, String> e) => _lib(e.key),
    )) {
      final from = e.key.substring('lib/'.length);
      final here = _layerOf(from);
      if (here.layer == 'top') {
        continue;
      }
      final text = stripComments(e.value);
      for (final m in _uris(text)) {
        final target = _resolve(e.key, m.uri);
        if (target == null) {
          continue;
        }
        final rel = target.startsWith('lib/')
            ? target.substring('lib/'.length)
            : target;
        final there = _layerOf(rel);
        final line = text.substring(0, m.start).split('\n').length;
        if (there.layer == 'top') {
          out.add(
            _hit(e.key, line, '${here.layer} imports the app root (${m.uri})'),
          );
        } else if (there.layer == here.layer) {
          if (here.layer == 'features' && there.feature != here.feature) {
            out.add(
              _hit(
                e.key,
                line,
                'feature ${here.feature} imports feature ${there.feature}',
              ),
            );
          }
        } else if (!(_allowed[here.layer] ?? const <String>{}).contains(
          there.layer,
        )) {
          out.add(
            _hit(
              e.key,
              line,
              '${here.layer} imports ${there.layer} (${m.uri})',
            ),
          );
        }
      }
    }
    return out;
  },
  // No obfuscated literal: a string rebuilt from parts at run time is out of this guard's reach (the README says so); the cheap ways are refused.
  'obfuscation': (Files f) => _scan(
    f,
    RegExp(
      r'\bString\.fromCharCodes?\s*\(|\bbase64(Url)?Decode\b|\bbase64(Url)?\.decode\b|\bBase64Decoder\b',
    ),
    'a string rebuilt from character codes or base64: no obfuscated literal',
    _lib,
  ),
  // One resolver reads the light and dark colour classes: lib/ui/palette.dart. Everything else asks it.
  'theme-resolver': (Files f) => _scan(
    f,
    RegExp(r'\bDs(Light|Dark)Colors\b'),
    'the light or dark colour class read outside the palette resolver (lib/ui/palette.dart)',
    (String p) =>
        _lib(p) && p != 'lib/tokens/tokens.dart' && p != 'lib/ui/palette.dart',
  ),
  // Tests: nothing skipped, nothing focused, no analyzer suppression anywhere.
  'no-skip': (Files f) => _scan(
    f,
    RegExp(r'\bskip\s*:|@Skip\b|\bsolo\s*:|\bmarkTestSkipped\b|\bskip\s*\('),
    'a skipped or soloed test',
    _tests,
  ),
  'suppression': (Files f) => _scan(
    f,
    RegExp(r'//\s*ignore(_for_file)?\s*:|//\s*ignore\s*$'),
    'an analyzer suppression comment',
    (String p) => (_lib(p) && p != 'lib/tokens/tokens.dart') || _tests(p),
    raw: true,
  ),
};
