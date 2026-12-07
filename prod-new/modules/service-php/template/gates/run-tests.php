<?php

declare(strict_types=1);

// run-tests.php: PHPUnit runs as a CHILD of this process; this parent decides, from evidence the judged process cannot all forge.
//  0. FROZEN JUDGE: Verdict, Discovery and the parser they need are loaded, the test files are discovered, and the pinned gate
//     files are hashed against the PINS table, all BEFORE any child starts; the hashes are checked again before judging.
//  1. READ-ONLY TREE: the child runs in a private copy of the unit with every write bit removed (`chmod -R a-w`), its caches and
//     its report in a private work directory outside the tree. A test that writes into the tree fails; the parent's own files are
//     a different tree. (A root user ignores write bits: the gate refuses to run as root.)
//  2. the exit status, the console and the JUnit report (Verdict::judge); 3. DISCOVERY: every test method the parent parsed is in
//     the report, passed; 4. THE CANARY: a second private copy gets ONE fixed behaviour-changing edit to the core and the same
//     suite must then FAIL. Which layer carries the weight: the allowlist of tests/Support/ZoneScanner.php; the rest is a backstop.
require __DIR__ . '/../vendor/autoload.php';

use App\Tests\Support\Discovery;
use App\Tests\Support\Verdict;

/**
 * @param list<string> $extra
 *
 * @return array{int, string, string} status, stdout, stderr
 */
function run_phpunit(string $dir, string $work, array $extra): array
{
    $cmd = array_values([PHP_BINARY, $dir . '/vendor/bin/phpunit', '--configuration', $dir . '/phpunit.xml.dist', '--cache-directory', $work . '/cache', ...$extra]);
    $proc = proc_open($cmd, [0 => ['file', '/dev/null', 'r'], 1 => ['pipe', 'w'], 2 => ['pipe', 'w']], $pipes, $dir, ['PATH' => (string) getenv('PATH'), 'HOME' => $work, 'TMPDIR' => $work . '/tmp', 'PROP_RUNS' => (string) getenv('PROP_RUNS')]);
    if (!is_resource($proc)) {
        fwrite(STDERR, "run-tests: cannot start PHPUnit\n");
        exit(1);
    }
    $out = (string) stream_get_contents($pipes[1]);
    $err = (string) stream_get_contents($pipes[2]);

    return [proc_close($proc), $out, $err];
}

/** @param list<string> $cmd */
function run_cmd(array $cmd): int
{
    $proc = proc_open($cmd, [0 => ['file', '/dev/null', 'r'], 1 => ['file', '/dev/null', 'w'], 2 => ['file', '/dev/null', 'w']], $pipes);

    return is_resource($proc) ? proc_close($proc) : 1;
}

function remove_tree(string $path): void
{
    run_cmd(['sh', '-c', 'chmod -R u+w "$1" 2>/dev/null; rm -rf "$1"', 'sh', $path]);
}

/** A private, read-only copy of the unit (vendor included; build and .git left out), with a writable work directory beside it. */
function private_copy(string $root, string $base, string $name): ?string
{
    $copy = $base . '/' . $name;
    if (!mkdir($copy, 0700) || 0 !== run_cmd(['sh', '-c', 'cd "$1" && tar --exclude=./build --exclude=./.git -cf - . | (cd "$2" && tar xf -)', 'sh', $root, $copy])) {
        return null;
    }

    return $copy;
}

function seal(string $copy): void
{
    run_cmd(['chmod', '-R', 'a-w', $copy]);
}

/** @return array<string, string> pinned path => sha256, from the PINS table of the unit's own check */
function pin_table(string $root): array
{
    $text = is_file($root . '/gates/unit-check.py') ? (string) file_get_contents($root . '/gates/unit-check.py') : '';
    if (1 !== preg_match('/^# PINS-BEGIN\n(.*?)^# PINS-END$/ms', $text, $block)) {
        return [];
    }
    preg_match_all('/^    "([^"]+)": "([0-9a-f]{64})",$/m', $block[1], $rows, PREG_SET_ORDER);
    $out = [];
    foreach ($rows as $row) {
        $out[$row[1]] = $row[2];
    }

    return $out;
}

/** @return list<string> gate files whose bytes differ from the pin table */
function pin_drift(string $root): array
{
    $pins = pin_table($root);
    $bad = [];
    foreach (['gates/run-tests.php', 'tests/Support/Verdict.php', 'tests/Support/Discovery.php', 'tests/Support/ZoneScanner.php'] as $rel) {
        if (!isset($pins[$rel])) {
            $bad[] = $rel . ' is not in the pin table';
        } elseif (!is_file($root . '/' . $rel) || hash_file('sha256', $root . '/' . $rel) !== $pins[$rel]) {
            $bad[] = $rel . ' differs from its pin';
        }
    }

    return $bad;
}

$root = dirname(__DIR__);
if (function_exists('posix_geteuid') && posix_geteuid() === 0) {
    fwrite(STDERR, "run-tests: FAIL the gate runs as root: write bits do not bind root, so the read-only tree proves nothing\n");
    exit(1);
}
// 0. frozen judge: everything the verdict needs is loaded and the files are hashed before any test code runs
$expected = Discovery::methods($root);
Verdict::judge(0, '', '');
$drift = pin_drift($root);
if ($drift !== []) {
    fwrite(STDERR, 'run-tests: FAIL a gate file does not match the pin table: ' . implode('; ', $drift) . "\n");
    exit(1);
}
$base = sys_get_temp_dir() . '/run-tests-' . bin2hex(random_bytes(16));
if (!mkdir($base, 0700) || !mkdir($base . '/work', 0700) || !mkdir($base . '/work/tmp', 0700)) {
    fwrite(STDERR, "run-tests: cannot create a private directory\n");
    exit(1);
}
$tree = private_copy($root, $base, 'tree');
if ($tree === null) {
    fwrite(STDERR, "run-tests: FAIL cannot copy the unit for the judged run\n");
    exit(1);
}
seal($tree);
$report = $base . '/work/junit.xml';
[$status, $console, $err] = run_phpunit($tree, $base . '/work', ['--log-junit', $report]);
echo $console, $err;
$junit = is_file($report) ? (string) file_get_contents($report) : '';
$bad = [...pin_drift($root), ...Verdict::judge($status, $console, $junit), ...Verdict::discovery($expected, $junit)];
remove_tree($base);
if ($bad !== []) {
    fwrite(STDERR, 'run-tests: FAIL ' . implode('; ', $bad) . "\n");
    exit(1);
}

// CANARY-BEGIN
$t0 = hrtime(true);
$base = sys_get_temp_dir() . '/run-tests-canary-' . bin2hex(random_bytes(16));
if (!mkdir($base, 0700) || !mkdir($base . '/work', 0700) || !mkdir($base . '/work/tmp', 0700)) {
    fwrite(STDERR, "run-tests: FAIL cannot create a private directory for the canary\n");
    exit(1);
}
$copy = private_copy($root, $base, 'tree');
$target = $copy . '/src/Core/Ledger.php';
$src = $copy !== null && is_file($target) ? (string) file_get_contents($target) : '';
$edited = str_replace('Kind::Deposit => $this->balance + $event->amount->minor,', 'Kind::Deposit => $this->balance - $event->amount->minor,', $src, $applied);
if ($copy === null || $applied !== 1) {
    fwrite(STDERR, "run-tests: FAIL the canary edit did not apply exactly once (the pinned line moved)\n");
    remove_tree($base);
    exit(1);
}
file_put_contents($target, $edited);
seal($copy);
// the canary run gets the same command-line shape as the real one (a report path), so a test cannot tell them apart by argv
[$cstatus, $cout] = run_phpunit($copy, $base . '/work', ['--log-junit', $base . '/work/junit.xml']);
remove_tree($base);
$ms = (int) ((hrtime(true) - $t0) / 1_000_000);
if ($cstatus === 0 || 1 !== preg_match('/^(FAILURES!|ERRORS!)/m', $cout) || 1 !== preg_match('/(Failures|Errors): [1-9]\d*/', $cout)) {
    fwrite(STDERR, "run-tests: FAIL the test run cannot fail: the suite stayed green on a deliberately broken core (a test forges the verdict or asserts nothing)\n");
    exit(1);
}
// CANARY-END
echo "run-tests: ok (verdict agreed by exit status, console and report; every discovered test passed; the canary made the suite fail; canary {$ms} ms)\n";
