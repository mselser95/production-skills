<?php

declare(strict_types=1);

// assert-junit.php <junit.xml>: a test run is green only when the RUNNER's own report says so. The exit code alone can be
// forced (a shutdown function, a skipped suite); this reads what the runner wrote before any such code ran.

if (($argv[1] ?? '') === '--clear') {
    // a stale report from an earlier run must never be read as this run's
    $stale = $argv[2] ?? '';
    if (is_file($stale)) {
        unlink($stale);
    }
    exit(0);
}
$file = $argv[1] ?? '';
$xml = is_file($file) ? simplexml_load_file($file) : false;
if ($xml === false) {
    fwrite(STDERR, "assert-junit: no readable report at {$file}\n");
    exit(1);
}
$sum = ['tests' => 0, 'assertions' => 0, 'errors' => 0, 'failures' => 0, 'skipped' => 0];
$suites = [];
if ($xml->getName() === 'testsuite') {
    $suites[] = $xml;
} else {
    $kids = $xml->xpath('./testsuite');
    foreach (is_array($kids) ? $kids : [] as $child) {
        $suites[] = $child;
    }
}
foreach ($suites as $suite) {
    foreach (array_keys($sum) as $k) {
        $sum[$k] += (int) $suite[$k];
    }
}
$bad = [];
if ($sum['tests'] < 1) {
    $bad[] = 'no tests ran';
}
if ($sum['assertions'] < 1) {
    $bad[] = 'no assertions ran';
}
foreach (['errors', 'failures', 'skipped'] as $k) {
    if ($sum[$k] > 0) {
        $bad[] = "{$sum[$k]} {$k}";
    }
}
if ($bad !== []) {
    fwrite(STDERR, 'assert-junit: FAIL ' . implode(', ', $bad) . "\n");
    exit(1);
}
echo "assert-junit: ok ({$sum['tests']} tests, {$sum['assertions']} assertions)\n";
