<?php

declare(strict_types=1);

// policy.php: the source policy over the real tree, with php-parser (tests/Support/ZoneScanner.php). Run by
// `composer boundaries` after Deptrac; the hermetic check only verifies that this script is pinned and wired.
require __DIR__ . '/../vendor/autoload.php';

$root = dirname(__DIR__);
$map = \App\Tests\Support\ZoneScanner::classify($root);
if (count($map) < 30) {
    fwrite(STDERR, 'policy: only ' . count($map) . " PHP files found; an empty tree proves nothing\n");
    exit(1);
}
$bad = \App\Tests\Support\ZoneScanner::scanTree($root);
foreach ($bad as $file => $messages) {
    foreach ($messages as $m) {
        fwrite(STDERR, "policy: {$file}: {$m}\n");
    }
}
if ($bad !== []) {
    exit(1);
}
echo 'policy: ok (' . count($map) . " files)\n";
