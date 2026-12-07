<?php

declare(strict_types=1);

// run-tests.php: PHPUnit runs as a CHILD of this process; this parent decides, from evidence the judged process cannot all forge:
//  1. the exit status, the console and the JUnit report (Verdict::judge), the report written to a private directory;
//  2. DISCOVERY: the parent parses the test files itself and every discovered test method must be in the report, passed;
//  3. THE CANARY: the unit is copied to a private directory, ONE fixed behaviour-changing edit is applied to the core there, and
//     the same suite must then FAIL with at least one failure. A suite that stays green on a broken core cannot fail: a test
//     forges the verdict, or asserts nothing.
// Which layer carries the weight: the allowlist of tests/Support/ZoneScanner.php stops a test from touching the runner at all; this
// gate is the backstop that notices when something got past it. A test that detects the canary copy and behaves only there is
// outside what this proves.
require __DIR__ . '/../vendor/autoload.php';

use App\Tests\Support\Discovery;
use App\Tests\Support\Verdict;

/**
 * @param list<string> $extra
 *
 * @return array{int, string, string} status, stdout, stderr
 */
function run_phpunit(string $dir, array $extra): array
{
    $cmd = array_values([PHP_BINARY, $dir . '/vendor/bin/phpunit', '--configuration', $dir . '/phpunit.xml.dist', ...$extra]);
    $proc = proc_open($cmd, [0 => ['file', '/dev/null', 'r'], 1 => ['pipe', 'w'], 2 => ['pipe', 'w']], $pipes, $dir, ['PATH' => (string) getenv('PATH'), 'HOME' => (string) getenv('HOME'), 'TMPDIR' => sys_get_temp_dir(), 'PROP_RUNS' => (string) getenv('PROP_RUNS')]);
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

$root = dirname(__DIR__);
$dir = sys_get_temp_dir() . '/run-tests-' . bin2hex(random_bytes(16));
if (!mkdir($dir, 0700)) {
    fwrite(STDERR, "run-tests: cannot create a private report directory\n");
    exit(1);
}
$report = $dir . '/junit.xml';
[$status, $console, $err] = run_phpunit($root, ['--log-junit', $report]);
echo $console, $err;
$junit = is_file($report) ? (string) file_get_contents($report) : '';
if (is_file($report)) {
    unlink($report);
}
rmdir($dir);
$bad = [...Verdict::judge($status, $console, $junit), ...Verdict::discovery(Discovery::methods($root), $junit)];
if ($bad !== []) {
    fwrite(STDERR, 'run-tests: FAIL ' . implode('; ', $bad) . "\n");
    exit(1);
}

$t0 = hrtime(true);
$copy = sys_get_temp_dir() . '/run-tests-canary-' . bin2hex(random_bytes(16));
if (!mkdir($copy, 0700) || 0 !== run_cmd(['sh', '-c', 'cd "$1" && tar --exclude=./build --exclude=./.git -cf - . | (cd "$2" && tar xf -)', 'sh', $root, $copy])) {
    fwrite(STDERR, "run-tests: FAIL cannot copy the unit for the canary\n");
    exit(1);
}
$target = $copy . '/src/Core/Ledger.php';
$src = (string) file_get_contents($target);
$edited = str_replace('Kind::Deposit => $this->balance + $event->amount->minor,', 'Kind::Deposit => $this->balance - $event->amount->minor,', $src, $applied);
if ($applied !== 1) {
    fwrite(STDERR, "run-tests: FAIL the canary edit did not apply exactly once (the pinned line moved)\n");
    run_cmd(['rm', '-rf', $copy]);
    exit(1);
}
file_put_contents($target, $edited);
// the canary run gets the same command-line shape as the real one (a report path), so a test cannot tell them apart by argv
$creport = $copy . '.xml';
[$cstatus, $cout] = run_phpunit($copy, ['--log-junit', $creport]);
run_cmd(['rm', '-rf', $copy, $creport]);
$ms = (int) ((hrtime(true) - $t0) / 1_000_000);
if ($cstatus === 0 || 1 !== preg_match('/^(FAILURES!|ERRORS!)/m', $cout) || 1 !== preg_match('/(Failures|Errors): [1-9]\d*/', $cout)) {
    fwrite(STDERR, "run-tests: FAIL the test run cannot fail: the suite stayed green on a deliberately broken core (a test forges the verdict or asserts nothing)\n");
    exit(1);
}
echo "run-tests: ok (verdict agreed by exit status, console and report; every discovered test passed; the canary made the suite fail; canary {$ms} ms)\n";
