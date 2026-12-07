<?php

declare(strict_types=1);

// verifies: gates_exist, provenance_headers

namespace App\Tests\Unit;

use App\Tests\Support\ZoneScanner;
use PHPUnit\Framework\TestCase;
use Symfony\Component\Yaml\Yaml;

final class ProvenanceTest extends TestCase
{
    /** @return array<string, mixed> */
    private static function contract(): array
    {
        $d = Yaml::parseFile(__DIR__ . '/../../production.yaml');
        self::assertIsArray($d);

        /** @var array<string, mixed> $d */
        return $d;
    }

    /** @return array<string, string> clause => test id (verified and implemented) */
    private static function ids(): array
    {
        $c = self::contract();
        $caps = $c['capabilities'] ?? null;
        self::assertIsArray($caps);
        $first = $caps[0] ?? null;
        self::assertIsArray($first);
        $verified = $first['verified'] ?? null;
        $implemented = $c['implemented'] ?? null;
        self::assertIsArray($verified);
        self::assertIsArray($implemented);
        $out = [];
        foreach ([...array_keys($verified), ...array_keys($implemented)] as $k) {
            $v = $verified[$k] ?? $implemented[$k];
            self::assertIsString($v);
            $out[(string) $k] = $v;
        }

        return $out;
    }

    public function testEveryTestIdNamesARealFileAndMethod(): void
    {
        $ids = self::ids();
        self::assertGreaterThanOrEqual(15, \count($ids));
        foreach ($ids as $clause => $id) {
            self::assertSame(1, preg_match('/\A(tests\/[A-Za-z\/]+\.php)::(test[A-Za-z0-9]+)\z/', $id, $m), $clause);
            $file = __DIR__ . '/../../' . $m[1];
            self::assertFileExists($file, $clause);
            self::assertStringContainsString('function ' . $m[2] . '(', (string) file_get_contents($file), $clause);
            self::assertMatchesRegularExpression('/^\/\/ verifies: .*\b' . preg_quote($clause, '/') . '\b/m', (string) file_get_contents($file), $clause . ' is not cited by its test file');
        }
    }

    public function testEveryTestFileOpensWithAVerifiesHeaderOfDeclaredClauses(): void
    {
        $declared = array_keys(self::ids());
        $root = \dirname(__DIR__, 2);
        $files = array_map(static fn(string $rel): string => $root . '/' . $rel, array_keys(ZoneScanner::classify($root)));
        $count = 0;
        foreach ($files as $file) {
            if (!str_ends_with($file, 'Test.php')) {
                continue;
            }
            ++$count;
            self::assertSame(1, preg_match('/\A<\?php\n\ndeclare\(strict_types=1\);\n\n\/\/ verifies: ([a-z_, ]+)\n/', (string) file_get_contents($file), $m), $file);
            foreach (explode(', ', $m[1]) as $clause) {
                self::assertContains($clause, $declared, $file . ' cites an undeclared clause');
            }
        }
        self::assertGreaterThanOrEqual(7, $count);
    }

    public function testEveryGateProductionYamlNamesIsARealMakeTargetWithARecipe(): void
    {
        $gates = self::contract()['gates'] ?? null;
        self::assertIsArray($gates);
        $make = (string) file_get_contents(__DIR__ . '/../../Makefile') . "\n" . (string) file_get_contents(__DIR__ . '/../../unit.mk');
        foreach ($gates as $cmd) {
            self::assertIsString($cmd);
            self::assertSame(1, preg_match('/\Amake ([a-z-]+)\z/', $cmd, $m));
            self::assertSame(1, preg_match('/^' . preg_quote($m[1], '/') . ':.*\n\t\S/m', $make), $cmd . ' has no recipe');
        }
    }
}
