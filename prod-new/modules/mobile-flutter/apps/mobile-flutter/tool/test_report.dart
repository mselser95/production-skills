// Reads the JSON events of `flutter test --machine` on stdin and decides: exit 0 only when at least one test ran, every test passed, and none
// was skipped. Prints one summary line. A run with zero tests, a skipped test, a failed test or an error is RED: the protocol alone cannot say
// "nothing ran", this can. `--self-check` runs the decision over built-in event streams (a good one and four bad ones) and exits 0 only when
// each is judged as it should be; the gate's red control uses it.
import 'dart:convert';
import 'dart:io';

final class Tally {
  int passed = 0;
  int failed = 0;
  int skipped = 0;
  int errors = 0;
  bool finished = false;
  bool success = false;

  void feed(Object? event) {
    if (event is! Map<String, Object?>) {
      return;
    }
    switch (event['type']) {
      case 'testDone':
        if (event['hidden'] == true) {
          return;
        }
        if (event['skipped'] == true) {
          skipped++;
        } else if (event['result'] == 'success') {
          passed++;
        } else {
          failed++;
        }
      case 'error':
        errors++;
      case 'done':
        finished = true;
        success = event['success'] == true;
    }
  }

  bool get green =>
      passed > 0 &&
      failed == 0 &&
      skipped == 0 &&
      errors == 0 &&
      finished &&
      success;

  String get summary =>
      'test-report: $passed passed, $failed failed, $skipped skipped, $errors errors';
}

Tally tallyLines(Iterable<String> lines) {
  final t = Tally();
  for (final line in lines) {
    try {
      final decoded = jsonDecode(line);
      if (decoded is List<Object?>) {
        decoded.forEach(t.feed);
      } else {
        t.feed(decoded);
      }
    } on FormatException {
      continue;
    }
  }
  return t;
}

const String _pass =
    '{"type":"testDone","testID":1,"result":"success","skipped":false,"hidden":false}';
const String _hiddenOnly =
    '{"type":"testDone","testID":0,"result":"success","skipped":false,"hidden":true}';
const String _done = '{"type":"done","success":true}';

bool selfCheck() {
  final cases = <String, ({List<String> lines, bool green})>{
    'one passing test': (lines: <String>[_pass, _done], green: true),
    'zero tests': (lines: <String>[_hiddenOnly, _done], green: false),
    'a skipped test': (
      lines: <String>[
        _pass,
        '{"type":"testDone","testID":2,"result":"success","skipped":true,"hidden":false}',
        _done,
      ],
      green: false,
    ),
    'a failed test': (
      lines: <String>[
        _pass,
        '{"type":"testDone","testID":2,"result":"failure","skipped":false,"hidden":false}',
        '{"type":"done","success":false}',
      ],
      green: false,
    ),
    'no final result': (lines: <String>[_pass], green: false),
    'an error event': (
      lines: <String>[_pass, '{"type":"error","testID":1}', _done],
      green: false,
    ),
  };
  var ok = true;
  for (final e in cases.entries) {
    final verdict = tallyLines(e.value.lines).green;
    if (verdict != e.value.green) {
      stderr.writeln(
        'test-report self-check: "${e.key}" judged ${verdict ? 'green' : 'red'}',
      );
      ok = false;
    }
  }
  return ok;
}

Future<void> main(List<String> args) async {
  if (args.contains('--self-check')) {
    final ok = selfCheck();
    stdout.writeln('test-report self-check: ${ok ? 'ok' : 'FAILED'}');
    exit(ok ? 0 : 1);
  }
  final lines = await stdin
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .toList();
  final t = tallyLines(lines);
  stdout.writeln(t.summary);
  if (!t.green) {
    stderr.writeln(
      'test-report: RED (zero tests, a failure, a skip, an error, or no final result)',
    );
    exit(1);
  }
}
