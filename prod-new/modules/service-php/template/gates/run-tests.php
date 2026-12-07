<?php

declare(strict_types=1);

// run-tests.php: PHPUnit runs as a CHILD of this process; this parent decides. It captures the exit status and the console
// output from pipes, has the child write its JUnit report to a private directory created here (outside the tree, the path
// is not put in the environment), and passes only when tests/Support/Verdict.php finds all three channels in agreement.
require __DIR__ . '/../vendor/autoload.php';

$root = dirname(__DIR__);
$dir = sys_get_temp_dir() . '/run-tests-' . bin2hex(random_bytes(16));
if (!mkdir($dir, 0700)) {
    fwrite(STDERR, "run-tests: cannot create a private report directory\n");
    exit(1);
}
$report = $dir . '/junit.xml';
$cmd = [PHP_BINARY, $root . '/vendor/bin/phpunit', '--configuration', $root . '/phpunit.xml.dist', '--log-junit', $report];
$proc = proc_open($cmd, [0 => ['file', '/dev/null', 'r'], 1 => ['pipe', 'w'], 2 => ['pipe', 'w']], $pipes, $root, ['PATH' => (string) getenv('PATH'), 'HOME' => (string) getenv('HOME'), 'TMPDIR' => sys_get_temp_dir(), 'PROP_RUNS' => (string) getenv('PROP_RUNS')]);
if (!is_resource($proc)) {
    fwrite(STDERR, "run-tests: cannot start PHPUnit\n");
    exit(1);
}
$console = (string) stream_get_contents($pipes[1]);
$err = (string) stream_get_contents($pipes[2]);
$status = proc_close($proc);
echo $console, $err;
$junit = is_file($report) ? (string) file_get_contents($report) : '';
if (is_file($report)) {
    unlink($report);
}
rmdir($dir);
$bad = \App\Tests\Support\Verdict::judge($status, $console, $junit);
if ($bad !== []) {
    fwrite(STDERR, 'run-tests: FAIL ' . implode('; ', $bad) . "\n");
    exit(1);
}
echo "run-tests: ok (verdict agreed by exit status, console and report)\n";
