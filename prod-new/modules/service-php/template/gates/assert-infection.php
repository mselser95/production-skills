<?php

declare(strict_types=1);

// assert-infection.php <summary.log>: a mutation run counts only when no mutant errored, timed out or failed to compile.
// A timeout or an error is an unknown, not a kill; it must not hide behind the MSI.

if (($argv[1] ?? '') === '--clear') {
    // a stale report from an earlier run must never be read as this run's
    $stale = $argv[2] ?? '';
    if (is_file($stale)) {
        unlink($stale);
    }
    exit(0);
}
$file = $argv[1] ?? '';
$text = is_file($file) ? (string) file_get_contents($file) : '';
$n = [];
foreach (['Total', 'Errored', 'Syntax Errors', 'Timed Out'] as $key) {
    if (1 !== preg_match('/^' . preg_quote($key, '/') . ': (\d+)$/m', $text, $m)) {
        fwrite(STDERR, "assert-infection: no '{$key}' line in {$file}\n");
        exit(1);
    }
    $n[$key] = (int) $m[1];
}
$bad = [];
if ($n['Total'] < 1) {
    $bad[] = 'no mutants were generated';
}
foreach (['Errored', 'Syntax Errors', 'Timed Out'] as $key) {
    if ($n[$key] > 0) {
        $bad[] = "{$n[$key]} {$key}";
    }
}
if ($bad !== []) {
    fwrite(STDERR, 'assert-infection: FAIL ' . implode(', ', $bad) . "\n");
    exit(1);
}
echo "assert-infection: ok ({$n['Total']} mutants, 0 errored, 0 timed out)\n";
