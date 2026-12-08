// bundle_check.dart DIR BUDGET_JSON | --self-check
// Two checks over a built bundle (the release web build of the gate): (1) its size in gzip bytes per class against the budget file, and
// (2) nothing secret-looking is compiled in (a private key, a cloud or source-host token, a JWT). The web bundle is NOT the mobile artefact
// (the README says so); it proves the release compiler accepts the code and the tree-shaking result stays small. Exit 0 within budget and
// clean, 1 over budget or a finding, 2 cannot run.
import 'dart:convert';
import 'dart:io';

final List<RegExp> secretPatterns = <RegExp>[
  RegExp('-----BEGIN [A-Z ]*PRIVATE KEY'),
  RegExp(r'\bAKIA[0-9A-Z]{16}\b'),
  RegExp(r'\bgh[pousr]_[A-Za-z0-9]{20,}'),
  RegExp(r'\bxox[abprs]-[A-Za-z0-9-]{10,}'),
  RegExp(r'\beyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}\.'),
];

/// The class of a file: the Dart bundle, the rendering engine (CanvasKit and its glue, which is the engine, not the app), or the rest.
String classOf(String relative) {
  if (relative == 'main.dart.js') {
    return 'mainJsGzip';
  }
  if (relative.startsWith('canvaskit/')) {
    return 'engineGzip';
  }
  return 'restGzip';
}

Map<String, int> measure(Directory dir) {
  final sizes = <String, int>{'mainJsGzip': 0, 'engineGzip': 0, 'restGzip': 0};
  for (final f in dir.listSync(recursive: true).whereType<File>()) {
    final relative = f.path
        .substring(dir.path.length + 1)
        .replaceAll(r'\', '/');
    final key = classOf(relative);
    sizes[key] = sizes[key]! + gzip.encode(f.readAsBytesSync()).length;
  }
  return sizes;
}

List<String> secrets(Directory dir) {
  final out = <String>[];
  for (final f in dir.listSync(recursive: true).whereType<File>()) {
    final text = latin1.decode(f.readAsBytesSync());
    for (final p in secretPatterns) {
      if (p.hasMatch(text)) {
        out.add(
          '${f.path.substring(dir.path.length + 1)}: matches ${p.pattern}',
        );
      }
    }
  }
  return out;
}

int run(Directory dir, Map<String, Object?> budget) {
  if (!dir.existsSync()) {
    stderr.writeln('bundle-check: ${dir.path} does not exist');
    return 2;
  }
  final sizes = measure(dir);
  var red = false;
  for (final e in sizes.entries) {
    final limit = budget[e.key];
    stdout.writeln('bundle-check: ${e.key} ${e.value} bytes (budget $limit)');
    if (limit is! int || e.value > limit) {
      stderr.writeln('bundle-check: ${e.key} over its budget (or no budget)');
      red = true;
    }
  }
  final found = secrets(dir);
  for (final s in found) {
    stderr.writeln('bundle-check: SECRET-LOOKING VALUE $s');
    red = true;
  }
  return red ? 1 : 0;
}

int selfCheck() {
  final tmp = Directory.systemTemp.createTempSync('bundle-check-');
  try {
    File('${tmp.path}/main.dart.js').writeAsStringSync('var a=1;' * 100);
    final good = <String, Object?>{
      'mainJsGzip': 1000,
      'engineGzip': 1000,
      'restGzip': 1000,
    };
    var ok = true;
    if (run(tmp, good) != 0) {
      stderr.writeln(
        'bundle-check self-check: a small clean bundle was judged red',
      );
      ok = false;
    }
    if (run(tmp, <String, Object?>{
          'mainJsGzip': 1,
          'engineGzip': 1000,
          'restGzip': 1000,
        }) !=
        1) {
      stderr.writeln(
        'bundle-check self-check: an over-budget bundle was judged green',
      );
      ok = false;
    }
    File('${tmp.path}/assets.txt')
        .writeAsStringSync('key=${'AKIA'}${'ABCDEFGHIJKLMNOP'}');
    if (run(tmp, good) != 1) {
      stderr.writeln(
        'bundle-check self-check: a planted access key was not found',
      );
      ok = false;
    }
    return ok ? 0 : 1;
  } finally {
    tmp.deleteSync(recursive: true);
  }
}

void main(List<String> args) {
  if (args.length == 1 && args[0] == '--self-check') {
    final rc = selfCheck();
    stdout.writeln('bundle-check self-check: ${rc == 0 ? 'ok' : 'FAILED'}');
    exit(rc);
  }
  if (args.length != 2) {
    stderr.writeln('usage: bundle_check.dart DIR BUDGET_JSON | --self-check');
    exit(2);
  }
  final decoded = jsonDecode(File(args[1]).readAsStringSync());
  if (decoded is! Map<String, Object?>) {
    stderr.writeln('bundle-check: the budget is not a JSON object');
    exit(2);
  }
  exit(run(Directory(args[0]), decoded));
}
